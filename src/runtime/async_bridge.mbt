///|
pub(all) suberror HostError {
  HostError(String)
}

///|
pub(all) struct HostResponse {
  meta : String
  body : Bytes
}

///|
pub(all) struct PlatformTransport {
  read_in_meta : () -> String
  read_in_body : () -> Bytes
  host_call : (Int32, String, String, Bytes) -> Unit
  task_done : (Int32, Int32, String, Bytes) -> Unit
}

///|
async fn[T, E : Error] suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
fn run_async_raw(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
priv struct PendingCall {
  task_id : Int32
  on_ok : (HostResponse) -> Unit
  on_err : (HostError) -> Unit
}

///|
let next_call_id : Ref[Int32] = { val: 1, }

///|
let active_task_id : Ref[Int32] = { val: 0, }

///|
let pending_calls : Map[Int32, PendingCall] = Map([])

///|
let mock_host : Ref[((String, String, Bytes) -> Result[HostResponse, String])?] = {
  val: None,
}

///|
let platform_transport : Ref[PlatformTransport?] = { val: None, }

///|
/// Install the target-specific JS or Wasm/WasmGC host transport (called by `@host_ffi.install()`).
pub fn set_platform_transport(transport : PlatformTransport) -> Unit {
  platform_transport.val = Some(transport)
}

///|
/// Set an in-process mock host handler (primarily for cross-target unit tests).
pub fn set_mock_host(
  handler : ((String, String, Bytes) -> Result[HostResponse, String])?,
) -> Unit {
  mock_host.val = handler
}

///|
/// Clear all pending calls and reset mock host (for unit tests).
pub fn reset_runtime_for_test() -> Unit {
  mock_host.val = None
  platform_transport.val = None
  pending_calls.clear()
  next_call_id.val = 1
  active_task_id.val = 0
}

///|
/// Return the number of currently suspended host calls (useful for leak assertions in tests).
pub fn pending_call_count() -> Int32 {
  pending_calls.length()
}

///|
/// Cancel and drop all pending host calls associated with a given task_id.
pub fn cancel_task(task_id : Int32) -> Unit {
  let to_remove : Array[Int32] = []
  for id, entry in pending_calls {
    if entry.task_id == task_id {
      to_remove.push(id)
    }
  }
  for id in to_remove {
    pending_calls.remove(id)
  }
}

///|
/// Run an async block synchronously (works when mock host resolves inline or in tests).
pub fn run_async_for_test(f : async () -> Unit noraise) -> Unit {
  run_async_raw(f)
}

///|
fn alloc_call_id() -> Int32 {
  let mut id = next_call_id.val
  if id <= 0 {
    id = 1
  }
  while pending_calls.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_call_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
fn transport_read_in_meta() -> String {
  match platform_transport.val {
    Some(t) => (t.read_in_meta)()
    None => ""
  }
}

///|
fn transport_read_in_body() -> Bytes {
  match platform_transport.val {
    Some(t) => (t.read_in_body)()
    None => b""
  }
}

///|
fn transport_host_call(
  call_id : Int32,
  op : String,
  meta : String,
  body : Bytes,
) -> Unit {
  match platform_transport.val {
    Some(t) => (t.host_call)(call_id, op, meta, body)
    None => ()
  }
}

///|
fn transport_task_done(
  task_id : Int32,
  ok : Int32,
  meta : String,
  body : Bytes,
) -> Unit {
  match platform_transport.val {
    Some(t) => (t.task_done)(task_id, ok, meta, body)
    None => ()
  }
}

///|
/// Invoke an async Cloudflare Workers host operation across JS, WasmGC, or Wasm.
pub async fn host_call(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> HostResponse raise HostError {
  let meta_str = stringify_json(meta)
  host_call_raw(op, meta_str, body)
}

///|
/// Low-level async host call taking pre-serialized JSON metadata.
pub async fn host_call_raw(
  op : String,
  meta : String,
  body : Bytes,
) -> HostResponse raise HostError {
  match mock_host.val {
    Some(handler) =>
      match handler(op, meta, body) {
        Ok(resp) => resp
        Err(msg) => raise HostError(msg)
      }
    None =>
      match platform_transport.val {
        None =>
          raise HostError(
            "No platform host transport installed (call @host_ffi.install() in mf_init)",
          )
        Some(_) =>
          suspend(fn(on_ok, on_err) {
            let id = alloc_call_id()
            pending_calls.set(id, {
              task_id: active_task_id.val,
              on_ok,
              on_err,
            })
            transport_host_call(id, op, meta, body)
          })
      }
  }
}

///|
/// Called by the JS/Wasm host when an async host call completes.
pub fn resolve(call_id : Int32, ok : Int32) -> Unit {
  let meta = transport_read_in_meta()
  let body = transport_read_in_body()
  match pending_calls.get(call_id) {
    Some(entry) => {
      pending_calls.remove(call_id)
      let prev_task = active_task_id.val
      active_task_id.val = entry.task_id
      if ok != 0 {
        (entry.on_ok)({ meta, body, })
      } else {
        (entry.on_err)(HostError(meta))
      }
      active_task_id.val = prev_task
    }
    None => ()
  }
}

///|
/// Lightweight ASCII base-10 signed integer parser (avoids pulling in strconv tables).
pub fn parse_int(raw : String) -> Int32? {
  let s = raw.trim()
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  let first = s[0]
  if first == '-' {
    neg = true
    idx = 1
  } else if first == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let mut acc : Int64 = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - 48).to_int64()
    if !neg && acc > 2147483647L {
      return None
    }
    if neg && acc > 2147483648L {
      return None
    }
    idx = idx + 1
  }
  if neg {
    Some((-acc).to_int())
  } else {
    Some(acc.to_int())
  }
}
