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
/// Background tasks get task IDs from an independent space (starting at
/// 0x40000000) so they never collide with host-assigned JS `task_id`s.
let next_background_task_id : Ref[Int32] = { val: 0x40000000, }

///|
fn alloc_background_task_id() -> Int32 {
  let id = next_background_task_id.val
  next_background_task_id.val = if id >= 2147483647 {
    0x40000000
  } else {
    id + 1
  }
  id
}

///|
let pending_calls : Map[Int32, PendingCall] = Map([])

///|
let sync_callbacks : Map[Int32, () -> Int32] = Map([])

///|
let next_sync_cb_id : Ref[Int32] = { val: 1, }

///|
let mock_host : Ref[((String, String, Bytes) -> Result[HostResponse, String])?] = {
  val: None,
}

///|
let platform_transport : Ref[PlatformTransport?] = { val: None, }

///|
/// Install the target-specific Wasm/WasmGC host transport (called by `@host_ffi.install()`).
pub fn set_platform_transport(transport : PlatformTransport) -> Unit {
  platform_transport.val = Some(transport)
}

///|
/// Whether a real Wasm/WasmGC host transport has been installed (false under pure `moon test`).
pub fn has_platform_transport() -> Bool {
  platform_transport.val is Some(_)
}

///|
/// Set an in-process mock host handler (primarily for unit tests).
pub fn set_mock_host(
  handler : ((String, String, Bytes) -> Result[HostResponse, String])?,
) -> Unit {
  mock_host.val = handler
}

///|
/// Install a new mock host handler and return the previously installed one, so
/// `testing` (and other callers) can preserve an externally installed mock
/// host across their own setup/teardown.
pub fn exchange_mock_host(
  handler : ((String, String, Bytes) -> Result[HostResponse, String])?,
) -> ((String, String, Bytes) -> Result[HostResponse, String])? {
  let old = mock_host.val
  mock_host.val = handler
  old
}

///|
/// Clear all pending calls and reset mock host (for unit tests).
pub fn reset_runtime_for_test() -> Unit {
  mock_host.val = None
  platform_transport.val = None
  pending_calls.clear()
  sync_callbacks.clear()
  next_sync_cb_id.val = 1
  next_call_id.val = 1
  active_task_id.val = 0
  next_background_task_id.val = 0x40000000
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
/// Run `f` as a detached background task under its own independent task ID.
///
/// Because the task runs with a fresh task ID (never equal to a host-assigned
/// `task_id`), its suspended host calls are NOT cancelled when the originating
/// `fetch` finishes and calls `cancel_task`. When `f` completes or raises, the
/// background task's own pending host calls are cleaned up.
pub fn spawn_background(f : async () -> Unit raise Error) -> Unit {
  spawn_background_with_id(async fn(_bg_id : Int32) { f() })
}

///|
/// Run `f` as a detached background task under its own independent task ID,
/// passing that background task ID to `f`. Because the task runs with a fresh
/// task ID (never equal to a host-assigned `task_id`), its suspended host calls
/// are NOT cancelled when the originating `fetch` finishes and calls
/// `cancel_task`. When `f` completes or raises, the background task's own
/// pending host calls are cleaned up.
fn spawn_background_with_id(
  f : async (Int32) -> Unit raise Error,
) -> Unit {
  let bg_id = alloc_background_task_id()
  let prev = active_task_id.val
  active_task_id.val = bg_id
  run_async_raw(async fn() noraise {
    let _ = try {
      f(bg_id)
    } catch {
      _ => ()
    }
    cancel_task(bg_id)
  })
  active_task_id.val = prev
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
/// Invoke an async Cloudflare Workers host operation on WasmGC or Wasm.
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
/// Invoke a synchronous Cloudflare Workers host operation on WasmGC
/// (e.g. Durable Object `storage.sql.exec`, `storage.kv.*`, `storage.transactionSync`).
pub fn host_call_sync(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> HostResponse raise HostError {
  let meta_str = stringify_json(meta)
  host_call_sync_raw(op, meta_str, body)
}

///|
/// Low-level synchronous host call taking pre-serialized JSON metadata.
pub fn host_call_sync_raw(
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
        Some(t) =>
          match (t.host_call_sync)(op, meta, body) {
            Ok(resp) => resp
            Err(msg) => raise HostError(msg)
          }
      }
  }
}

///|
/// Register a temporary synchronous callback (used by `transaction_sync` on WasmGC),
/// run `driver(cb_id)`, and always clean up the callback entry afterwards.
pub fn with_sync_callback(
  cb : () -> Int32,
  driver : (Int32) -> Unit raise HostError,
) -> Unit raise HostError {
  let mut id = next_sync_cb_id.val
  if id <= 0 {
    id = 1
  }
  while sync_callbacks.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_sync_cb_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  sync_callbacks.set(id, cb)
  let err : Ref[HostError?] = { val: None, }
  driver(id) catch {
    e => err.val = Some(e)
  }
  sync_callbacks.remove(id)
  match err.val {
    Some(e) => raise e
    None => ()
  }
}

///|
/// Re-entrant synchronous callback entrypoint exported as `mf_run_sync_callback`.
pub fn run_sync_callback(cb_id : Int32) -> Int32 {
  match sync_callbacks.get(cb_id) {
    Some(cb) => cb()
    None => 0
  }
}

///|
/// Internal resolution helper used by the Wasm/WasmGC host transport.
fn resolve_pending(call_id : Int32, ok : Int32) -> Unit {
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
