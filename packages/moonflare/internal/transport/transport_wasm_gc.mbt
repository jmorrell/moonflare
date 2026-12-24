///|
#derive(Debug)
pub(all) suberror TransportError {
  TransportError(String)
}

///|
/// Return the underlying error message.
pub fn TransportError::message(self : TransportError) -> String {
  match self {
    TransportError(msg) => msg
  }
}

///|
/// Return the error message as a `String`.
pub fn TransportError::to_string(self : TransportError) -> String {
  self.message()
}

///|
pub impl Show for TransportError with output(self, logger) {
  logger.write_string(self.message())
}

///|
pub(all) struct TransportResponse {
  meta : String
  body : Bytes
}

///|
pub(all) struct RawPayload {
  meta : String
  body : Bytes
}

///|
pub(all) struct RawResult {
  meta : String
  body : Bytes
}

///|
pub(all) struct PlatformTransport {
  read_in_meta : () -> String
  read_in_body : () -> Bytes
  host_call : (Int32, String, String, Bytes) -> Unit
  host_call_sync : (String, String, Bytes) -> Result[TransportResponse, String]
  task_done : (Int32, Int32, String, Bytes) -> Unit
}

///|
async fn[T, E : Error] suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
priv struct PendingCall {
  task_id : Int
  on_ok : (TransportResponse) -> Unit
  on_err : (TransportError) -> Unit
}

///|
let next_call_id : Ref[Int] = { val: 1 }

///|
let active_task_id_ref : Ref[Int] = { val: 0 }

///|
/// Background tasks get task IDs from an independent space (starting at
/// 0x40000000) so they never collide with host-assigned JS `task_id`s.
let next_background_task_id : Ref[Int] = { val: 0x40000000 }

///|
fn alloc_background_task_id() -> Int {
  let id = next_background_task_id.val
  next_background_task_id.val = if id >= 2147483647 {
    0x40000000
  } else {
    id + 1
  }
  id
}

///|
let pending_calls : Map[Int, PendingCall] = Map([])

///|
let sync_callbacks : Map[Int, () -> Int] = Map([])

///|
let next_sync_cb_id : Ref[Int] = { val: 1 }

///|
let mock_host : Ref[((String, String, Bytes) -> Result[TransportResponse, String])?] = {
  val: None,
}

///|
let platform_transport : Ref[PlatformTransport?] = { val: None }

///|
/// Return the currently executing task ID.
pub fn active_task_id() -> Int {
  active_task_id_ref.val
}

///|
/// Install the target-specific WasmGC host transport (called by `@host_ffi.install()`).
pub fn set_platform_transport(transport : PlatformTransport) -> Unit {
  platform_transport.val = Some(transport)
}

///|
/// Whether a real WasmGC host transport has been installed (false under pure `moon test`).
pub fn has_platform_transport() -> Bool {
  platform_transport.val is Some(_)
}

///|
/// Whether a mock host handler is currently installed.
pub fn has_mock_host() -> Bool {
  mock_host.val is Some(_)
}

///|
/// Set an in-process mock host handler (primarily for unit tests).
pub fn set_mock_host(
  handler : ((String, String, Bytes) -> Result[TransportResponse, String])?,
) -> Unit {
  mock_host.val = handler
}

///|
/// Install a new mock host handler and return the previously installed one.
pub fn exchange_mock_host(
  handler : ((String, String, Bytes) -> Result[TransportResponse, String])?,
) -> ((String, String, Bytes) -> Result[TransportResponse, String])? {
  let old = mock_host.val
  mock_host.val = handler
  old
}

///|
/// Clear all pending calls and reset mock host (for unit tests).
pub fn reset_for_test() -> Unit {
  mock_host.val = None
  platform_transport.val = None
  pending_calls.clear()
  sync_callbacks.clear()
  next_sync_cb_id.val = 1
  next_call_id.val = 1
  active_task_id_ref.val = 0
  next_background_task_id.val = 0x40000000
}

///|
/// Return the number of currently suspended host calls.
pub fn pending_call_count() -> Int {
  pending_calls.length()
}

///|
/// Cancel and drop all pending host calls associated with a given task_id.
pub fn cancel_task(task_id : Int) -> Unit {
  let to_remove : Array[Int] = []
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
pub fn spawn_background_with_id(
  f : async (Int) -> Unit raise Error,
) -> Unit {
  let bg_id = alloc_background_task_id()
  let prev = active_task_id_ref.val
  active_task_id_ref.val = bg_id
  run_async(async fn() noraise {
    let _ = try {
      f(bg_id)
    } catch {
      _ => ()
    }
    cancel_task(bg_id)
  })
  active_task_id_ref.val = prev
}

///|
fn alloc_call_id() -> Int {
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
  call_id : Int,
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
  task_id : Int,
  ok : Int,
  meta : String,
  body : Bytes,
) -> Unit {
  match platform_transport.val {
    Some(t) => (t.task_done)(task_id, ok, meta, body)
    None => ()
  }
}

///|
/// Invoke an async host operation with a JSON metadata object.
pub async fn host_call(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> TransportResponse raise TransportError {
  host_call_raw(op, meta.stringify(), body)
}

///|
/// Low-level async host call taking pre-serialized JSON metadata.
pub async fn host_call_raw(
  op : String,
  meta : String,
  body : Bytes,
) -> TransportResponse raise TransportError {
  match mock_host.val {
    Some(handler) =>
      match handler(op, meta, body) {
        Ok(resp) => resp
        Err(msg) => raise TransportError(msg)
      }
    None =>
      match platform_transport.val {
        None =>
          raise TransportError(
            "No platform host transport installed (call @host_ffi.install() in mf_init)",
          )
        Some(_) =>
          suspend(fn(on_ok, on_err) {
            let id = alloc_call_id()
            pending_calls.set(id, {
              task_id: active_task_id_ref.val,
              on_ok,
              on_err,
            })
            transport_host_call(id, op, meta, body)
          })
      }
  }
}

///|
/// Invoke a synchronous host operation with a JSON metadata object.
pub fn host_call_sync(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> TransportResponse raise TransportError {
  host_call_sync_raw(op, meta.stringify(), body)
}

///|
/// Low-level synchronous host call taking pre-serialized JSON metadata.
pub fn host_call_sync_raw(
  op : String,
  meta : String,
  body : Bytes,
) -> TransportResponse raise TransportError {
  match mock_host.val {
    Some(handler) =>
      match handler(op, meta, body) {
        Ok(resp) => resp
        Err(msg) => raise TransportError(msg)
      }
    None =>
      match platform_transport.val {
        None =>
          raise TransportError(
            "No platform host transport installed (call @host_ffi.install() in mf_init)",
          )
        Some(t) =>
          match (t.host_call_sync)(op, meta, body) {
            Ok(resp) => resp
            Err(msg) => raise TransportError(msg)
          }
      }
  }
}

///|
/// Register a temporary synchronous callback, run `driver(cb_id)`, and clean up.
pub fn[E : Error] with_sync_callback(
  cb : () -> Int,
  driver : (Int) -> Unit raise E,
) -> Unit raise E {
  let mut id = next_sync_cb_id.val
  if id <= 0 {
    id = 1
  }
  while sync_callbacks.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_sync_cb_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  sync_callbacks.set(id, cb)
  let err : Ref[E?] = { val: None }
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
/// Re-entrant synchronous callback entrypoint invoked by the WasmGC host.
pub fn run_sync_callback(cb_id : Int32) -> Int32 {
  match sync_callbacks.get(cb_id) {
    Some(cb) => cb()
    None => 0
  }
}

///|
/// Called by the WasmGC host when an async host call completes.
pub fn resolve(call_id : Int32, ok : Int32) -> Unit {
  let meta = transport_read_in_meta()
  let body = transport_read_in_body()
  match pending_calls.get(call_id) {
    Some(entry) => {
      pending_calls.remove(call_id)
      let prev_task = active_task_id_ref.val
      active_task_id_ref.val = entry.task_id
      if ok != 0 {
        (entry.on_ok)({ meta, body })
      } else {
        (entry.on_err)(TransportError(meta))
      }
      active_task_id_ref.val = prev_task
    }
    None => ()
  }
}

///|
let fetch_handler : Ref[(async (RawPayload, Int, Json) -> RawResult raise Error)?] = {
  val: None,
}

///|
let scheduled_handler : Ref[
  (async (RawPayload, Int, Json) -> RawResult raise Error)?,
] = { val: None }

///|
let queue_handler : Ref[(async (RawPayload, Int, Json) -> RawResult raise Error)?] = {
  val: None,
}

///|
let do_fetch_handlers : Map[String, async (RawPayload) -> RawResult raise Error] = Map(
  [],
)

///|
let do_alarm_handlers : Map[String, async (RawPayload) -> RawResult raise Error] = Map(
  [],
)

///|
let do_rpc_handlers : Map[String, async (RawPayload) -> RawResult raise Error] = Map(
  [],
)

///|
let do_ws_message_handlers : Map[
  String,
  async (RawPayload) -> RawResult raise Error,
] = Map([])

///|
let do_ws_close_handlers : Map[
  String,
  async (RawPayload) -> RawResult raise Error,
] = Map([])

///|
let do_ws_error_handlers : Map[
  String,
  async (RawPayload) -> RawResult raise Error,
] = Map([])

///|
let tail_handler : Ref[(async (RawPayload, Int, Json) -> RawResult raise Error)?] = {
  val: None,
}

///|
let email_handler : Ref[(async (RawPayload, Int, Json) -> RawResult raise Error)?] = {
  val: None,
}

///|
let service_rpc_handlers : Map[
  String,
  async (RawPayload, Int, Json) -> RawResult raise Error,
] = Map([])

///|
let service_fetch_handlers : Map[
  String,
  async (RawPayload, Int, Json) -> RawResult raise Error,
] = Map([])

///|
let workflow_run_handlers : Map[
  String,
  async (RawPayload, Int, Json) -> RawResult raise Error,
] = Map([])

///|
let pipeline_transform_handlers : Map[
  String,
  async (RawPayload, Int, Json) -> RawResult raise Error,
] = Map([])

///|
let workflow_step_callbacks : Map[
  Int,
  async (String, Int, Int) -> RawResult raise Error,
] = Map([])

///|
let next_workflow_step_callback_id : Ref[Int] = { val: 1 }

///|
fn alloc_workflow_step_callback_id() -> Int {
  let mut id = next_workflow_step_callback_id.val
  if id <= 0 {
    id = 1
  }
  while workflow_step_callbacks.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_workflow_step_callback_id.val = if id >= 2147483647 {
    1
  } else {
    id + 1
  }
  id
}

///|
pub fn register_workflow_step_callback(
  callback : async (String, Int, Int) -> RawResult raise Error,
) -> Int {
  let id = alloc_workflow_step_callback_id()
  workflow_step_callbacks.set(id, callback)
  id
}

///|
pub fn unregister_workflow_step_callback(callback_id : Int) -> Unit {
  workflow_step_callbacks.remove(callback_id)
}

///|
pub fn register_raw_fetch(
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  fetch_handler.val = Some(handler)
}

///|
pub fn register_raw_scheduled(
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  scheduled_handler.val = Some(handler)
}

///|
pub fn register_raw_queue(
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  queue_handler.val = Some(handler)
}

///|
pub fn register_raw_do_fetch(
  class_name : String,
  handler : async (RawPayload) -> RawResult raise Error,
) -> Unit {
  do_fetch_handlers.set(class_name, handler)
}

///|
pub fn register_raw_do_alarm(
  class_name : String,
  handler : async (RawPayload) -> RawResult raise Error,
) -> Unit {
  do_alarm_handlers.set(class_name, handler)
}

///|
pub fn register_raw_do_rpc(
  class_name : String,
  handler : async (RawPayload) -> RawResult raise Error,
) -> Unit {
  do_rpc_handlers.set(class_name, handler)
}

///|
pub fn register_raw_do_ws_message(
  class_name : String,
  handler : async (RawPayload) -> RawResult raise Error,
) -> Unit {
  do_ws_message_handlers.set(class_name, handler)
}

///|
pub fn register_raw_do_ws_close(
  class_name : String,
  handler : async (RawPayload) -> RawResult raise Error,
) -> Unit {
  do_ws_close_handlers.set(class_name, handler)
}

///|
pub fn register_raw_do_ws_error(
  class_name : String,
  handler : async (RawPayload) -> RawResult raise Error,
) -> Unit {
  do_ws_error_handlers.set(class_name, handler)
}

///|
pub fn register_raw_tail(
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  tail_handler.val = Some(handler)
}

///|
pub fn register_raw_email(
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  email_handler.val = Some(handler)
}

///|
pub fn register_raw_service_rpc(
  class_name : String,
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  service_rpc_handlers.set(class_name, handler)
}

///|
pub fn register_raw_service_fetch(
  class_name : String,
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  service_fetch_handlers.set(class_name, handler)
}

///|
pub fn register_raw_workflow_run(
  class_name : String,
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  workflow_run_handlers.set(class_name, handler)
}

///|
pub fn register_raw_pipeline_transform(
  class_name : String,
  handler : async (RawPayload, Int, Json) -> RawResult raise Error,
) -> Unit {
  pipeline_transform_handlers.set(class_name, handler)
}

///|
fn parse_meta_object(meta : String) -> Map[String, Json] {
  let parsed = Some(@json.parse(meta)) catch { _ => None }
  match parsed {
    Some(Object(obj)) => obj
    _ => Map([])
  }
}

///|
fn meta_get_int(obj : Map[String, Json], key : String, default : Int) -> Int {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default
  }
}

///|
fn meta_get_string(
  obj : Map[String, Json],
  key : String,
  default : String,
) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default
  }
}

///|
fn extract_class_name(meta : String) -> String {
  let parsed = Some(@json.parse(meta)) catch { _ => None }
  match parsed {
    Some(Object(obj)) =>
      match obj.get("className") {
        Some(String(s)) => s
        _ => ""
      }
    _ => ""
  }
}

///|
fn extract_props(meta : String) -> Json {
  let parsed = Some(@json.parse(meta)) catch { _ => None }
  match parsed {
    Some(Object(obj)) =>
      match obj.get("props") {
        Some(v) => v
        None => Json::null()
      }
    _ => Json::null()
  }
}

///|
/// Universal entrypoint called by the WasmGC host shim for all Cloudflare events.
pub fn dispatch(task_id : Int32, kind : Int32) -> Unit {
  let meta = transport_read_in_meta()
  let body = transport_read_in_body()
  let payload : RawPayload = { meta, body }
  let props = extract_props(meta)
  let prev_task = active_task_id_ref.val
  active_task_id_ref.val = task_id
  run_async(async fn() noraise {
    let result : Result[RawResult, String] = try {
      match kind {
        KIND_FETCH =>
          match fetch_handler.val {
            Some(h) => Ok(h(payload, task_id, props))
            None => Err("No fetch handler registered")
          }
        KIND_SCHEDULED =>
          match scheduled_handler.val {
            Some(h) => Ok(h(payload, task_id, props))
            None => Err("No scheduled handler registered")
          }
        KIND_QUEUE =>
          match queue_handler.val {
            Some(h) => Ok(h(payload, task_id, props))
            None => Err("No queue handler registered")
          }
        KIND_DO_FETCH => {
          let cls = extract_class_name(meta)
          match do_fetch_handlers.get(cls) {
            Some(h) => Ok(h(payload))
            None => Err("No Durable Object fetch handler registered for \{cls}")
          }
        }
        KIND_DO_ALARM => {
          let cls = extract_class_name(meta)
          match do_alarm_handlers.get(cls) {
            Some(h) => Ok(h(payload))
            None => Err("No Durable Object alarm handler registered for \{cls}")
          }
        }
        KIND_DO_RPC => {
          let cls = extract_class_name(meta)
          match do_rpc_handlers.get(cls) {
            Some(h) => Ok(h(payload))
            None => Err("No Durable Object RPC handler registered for \{cls}")
          }
        }
        KIND_DO_WS_MESSAGE => {
          let cls = extract_class_name(meta)
          match do_ws_message_handlers.get(cls) {
            Some(h) => Ok(h(payload))
            None =>
              Err("No Durable Object WS message handler registered for \{cls}")
          }
        }
        KIND_DO_WS_CLOSE => {
          let cls = extract_class_name(meta)
          match do_ws_close_handlers.get(cls) {
            Some(h) => Ok(h(payload))
            None =>
              Err("No Durable Object WS close handler registered for \{cls}")
          }
        }
        KIND_DO_WS_ERROR => {
          let cls = extract_class_name(meta)
          match do_ws_error_handlers.get(cls) {
            Some(h) => Ok(h(payload))
            None =>
              Err("No Durable Object WS error handler registered for \{cls}")
          }
        }
        KIND_TAIL =>
          match tail_handler.val {
            Some(h) => Ok(h(payload, task_id, props))
            None => Err("No tail handler registered")
          }
        KIND_EMAIL =>
          match email_handler.val {
            Some(h) => Ok(h(payload, task_id, props))
            None => Err("No email handler registered")
          }
        KIND_SERVICE_RPC => {
          let cls = extract_class_name(meta)
          match service_rpc_handlers.get(cls) {
            Some(h) => Ok(h(payload, task_id, props))
            None =>
              Err("No WorkerEntrypoint RPC handler registered for \{cls}")
          }
        }
        KIND_SERVICE_FETCH => {
          let cls = extract_class_name(meta)
          match service_fetch_handlers.get(cls) {
            Some(h) => Ok(h(payload, task_id, props))
            None =>
              Err("No WorkerEntrypoint fetch handler registered for \{cls}")
          }
        }
        KIND_WORKFLOW_RUN => {
          let cls = extract_class_name(meta)
          match workflow_run_handlers.get(cls) {
            Some(h) => Ok(h(payload, task_id, props))
            None =>
              Err("No WorkflowEntrypoint run handler registered for \{cls}")
          }
        }
        KIND_WORKFLOW_STEP_CALLBACK => {
          let obj = parse_meta_object(meta)
          let callback_id = meta_get_int(obj, "callbackId", 0)
          let step_name = meta_get_string(obj, "stepName", "")
          let step_count = meta_get_int(obj, "stepCount", 0)
          let attempt = meta_get_int(obj, "attempt", 1)
          match workflow_step_callbacks.get(callback_id) {
            Some(cb) => Ok(cb(step_name, step_count, attempt))
            None =>
              Err("No WorkflowStep callback registered for id \{callback_id}")
          }
        }
        KIND_PIPELINE_TRANSFORM => {
          let cls = extract_class_name(meta)
          match pipeline_transform_handlers.get(cls) {
            Some(h) => Ok(h(payload, task_id, props))
            None =>
              Err(
                "No PipelineTransformationEntrypoint run handler registered for \{cls}",
              )
          }
        }
        _ => Err("Unknown dispatch kind: \{kind}")
      }
    } catch {
      err => Err("\{err}")
    }
    cancel_task(task_id)
    match result {
      Ok(res) => transport_task_done(task_id, 1, res.meta, res.body)
      Err(msg) => transport_task_done(task_id, 0, msg, b"")
    }
  })
  active_task_id_ref.val = prev_task
}
