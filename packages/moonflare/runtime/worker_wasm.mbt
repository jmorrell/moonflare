///|
pub(all) struct Env {}

///|
pub fn Env::new() -> Env {
  Env::{ }
}

///|
fn wasm_cf_sys_env_binding(name : String) -> @cf_sys.JsValue = "cf_sys" "env_binding"

///|
fn wasm_cf_sys_has_error() -> Int32 = "cf_sys" "has_error"

///|
fn wasm_cf_sys_take_error() -> String = "cf_sys" "take_error"

///|
pub impl @cf_sys.EnvLike for Env with get_binding_js(_self, name) {
  let v = wasm_cf_sys_env_binding(name)
  if wasm_cf_sys_has_error() != 0 {
    raise @cf_sys.CfError(wasm_cf_sys_take_error())
  }
  v
}

///|
/// Read a plain text environment variable or secret from `env[name]`.
pub async fn Env::var_opt(self : Env, name : String) -> String? raise HostError {
  let _ = self
  let m : Map[String, Json] = Map([])
  m.set("name", Json::string(name))
  let resp = host_call("env.var", Json::object(m))
  let json = parse_json(resp.meta)
  match json {
    Object(obj) =>
      match obj.get("value") {
        Some(String(s)) => Some(s)
        _ => None
      }
    _ => None
  }
}

///|
/// Read a required environment variable, raising HostError if absent.
pub async fn Env::var_required(
  self : Env,
  name : String,
) -> String raise HostError {
  match self.var_opt(name) {
    Some(v) => v
    None => raise HostError("Missing required env var: \{name}")
  }
}

///|
/// Read a JSON environment variable / `bindings.json(...)` binding.
pub async fn Env::var_json(self : Env, name : String) -> Json? raise HostError {
  let _ = self
  let m : Map[String, Json] = Map([])
  m.set("name", Json::string(name))
  let resp = host_call("env.json", Json::object(m))
  let parsed = parse_json(resp.meta) catch { _ => return None }
  match parsed {
    Object(obj) =>
      match obj.get("value") {
        None | Some(Null) => None
        Some(String(s)) => {
          let parsed_s : Json? = Some(parse_json(s)) catch { _ => None }
          match parsed_s {
            Some(v) => Some(v)
            None => Some(Json::string(s))
          }
        }
        Some(v) => Some(v)
      }
    _ => None
  }
}

///|
pub(all) struct ExecutionContext {
  task_id : Int32
  priv props : Json
}

///|
pub fn ExecutionContext::new(task_id : Int32) -> ExecutionContext {
  { task_id, props: Json::null() }
}

///|
/// Read the `ctx.props` metadata attached to a loopback `WorkerEntrypoint` call.
pub fn ExecutionContext::props(self : ExecutionContext) -> Json {
  self.props
}

///|
fn run_wait_until_op(
  start_op : String,
  task_id : Int32,
  work : async () -> Unit noraise,
) -> Unit {
  spawn_background_with_id(async fn(bg_id : Int32) {
    let m : Map[String, Json] = Map([])
    m.set("taskId", Json::number(task_id.to_double()))
    m.set("bgId", Json::number(bg_id.to_double()))
    let start_resp = try {
      Some(host_call(start_op, Json::object(m)))
    } catch {
      _ => None
    }
    match start_resp {
      None => return
      Some(resp) => {
        let parsed = parse_json(resp.meta) catch { _ => Json::null() }
        match parsed {
          Object(obj) =>
            match obj.get("token") {
              Some(tok) => m.set("token", tok)
              None => ()
            }
          _ => ()
        }
      }
    }
    work()
    let _ = Some(host_call("ctx.wait_until_end", Json::object(m))) catch {
      _ => None
    }
  })
}

///|
/// Schedule background work via top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until(work : async () -> Unit noraise) -> Unit {
  run_wait_until_op("ctx.wait_until_global_start", active_task_id.val, work)
}

///|
/// Schedule background work via Cloudflare's `ctx.waitUntil(...)`.
pub fn ExecutionContext::wait_until(
  self : ExecutionContext,
  work : async () -> Unit noraise,
) -> Unit {
  run_wait_until_op("ctx.wait_until_start", self.task_id, work)
}

///|
/// Fall back to origin on unhandled exceptions (`ctx.passThroughOnException()`).
pub fn ExecutionContext::pass_through_on_exception(
  self : ExecutionContext,
) -> Unit {
  let task_id = self.task_id
  run_async_raw(async fn() noraise {
    let m : Map[String, Json] = Map([])
    m.set("taskId", Json::number(task_id.to_double()))
    let _ = Some(host_call("ctx.pass_through_on_exception", Json::object(m))) catch {
      _ => None
    }
  })
}

///|
let fetch_handler : Ref[
  (async (EventPayload, Env, ExecutionContext) -> EventResult raise Error)?,
] = { val: None, }

///|
let scheduled_handler : Ref[
  (async (EventPayload, Env, ExecutionContext) -> EventResult raise Error)?,
] = { val: None, }

///|
let queue_handler : Ref[
  (async (EventPayload, Env, ExecutionContext) -> EventResult raise Error)?,
] = { val: None, }

///|
let do_fetch_handlers : Map[
  String,
  async (EventPayload, Env) -> EventResult raise Error,
] = Map([])

///|
let do_alarm_handlers : Map[
  String,
  async (EventPayload, Env) -> EventResult raise Error,
] = Map([])

///|
let do_rpc_handlers : Map[
  String,
  async (EventPayload, Env) -> EventResult raise Error,
] = Map([])

///|
let do_ws_message_handlers : Map[
  String,
  async (EventPayload, Env) -> EventResult raise Error,
] = Map([])

///|
let do_ws_close_handlers : Map[
  String,
  async (EventPayload, Env) -> EventResult raise Error,
] = Map([])

///|
let do_ws_error_handlers : Map[
  String,
  async (EventPayload, Env) -> EventResult raise Error,
] = Map([])

///|
let tail_handler : Ref[
  (async (EventPayload, Env, ExecutionContext) -> EventResult raise Error)?,
] = { val: None, }

///|
let email_handler : Ref[
  (async (EventPayload, Env, ExecutionContext) -> EventResult raise Error)?,
] = { val: None, }

///|
let service_rpc_handlers : Map[
  String,
  async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
] = Map([])

///|
let service_fetch_handlers : Map[
  String,
  async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
] = Map([])

///|
let workflow_run_handlers : Map[
  String,
  async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
] = Map([])

///|
let pipeline_transform_handlers : Map[
  String,
  async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
] = Map([])

///|
let workflow_step_callbacks : Map[
  Int32,
  async (String, Int32, Int32) -> EventResult raise Error,
] = Map([])

///|
let next_workflow_step_callback_id : Ref[Int32] = { val: 1, }

///|
fn alloc_workflow_step_callback_id() -> Int32 {
  let mut id = next_workflow_step_callback_id.val
  if id <= 0 {
    id = 1
  }
  while workflow_step_callbacks.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_workflow_step_callback_id.val =
    if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
/// Register a workflow step callback and return its callback ID.
pub fn register_workflow_step_callback(
  callback : async (String, Int32, Int32) -> EventResult raise Error,
) -> Int32 {
  let id = alloc_workflow_step_callback_id()
  workflow_step_callbacks.set(id, callback)
  id
}

///|
/// Release a workflow step callback after its `step.do` host call settles.
pub fn unregister_workflow_step_callback(callback_id : Int32) -> Unit {
  workflow_step_callbacks.remove(callback_id)
}

///|
/// Register the low-level HTTP fetch handler.
pub fn register_raw_fetch(
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  fetch_handler.val = Some(handler)
}

///|
/// Register the low-level Cron scheduled handler.
pub fn register_raw_scheduled(
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  scheduled_handler.val = Some(handler)
}

///|
/// Register the low-level Queue consumer handler.
pub fn register_raw_queue(
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  queue_handler.val = Some(handler)
}

///|
/// Register a Durable Object fetch handler by class name.
pub fn register_raw_do_fetch(
  class_name : String,
  handler : async (EventPayload, Env) -> EventResult raise Error,
) -> Unit {
  do_fetch_handlers.set(class_name, handler)
}

///|
/// Register a Durable Object alarm handler by class name.
pub fn register_raw_do_alarm(
  class_name : String,
  handler : async (EventPayload, Env) -> EventResult raise Error,
) -> Unit {
  do_alarm_handlers.set(class_name, handler)
}

///|
/// Register a Durable Object RPC handler by class name.
pub fn register_raw_do_rpc(
  class_name : String,
  handler : async (EventPayload, Env) -> EventResult raise Error,
) -> Unit {
  do_rpc_handlers.set(class_name, handler)
}

///|
/// Register a Durable Object WebSocket message handler by class name.
pub fn register_raw_do_ws_message(
  class_name : String,
  handler : async (EventPayload, Env) -> EventResult raise Error,
) -> Unit {
  do_ws_message_handlers.set(class_name, handler)
}

///|
/// Register a Durable Object WebSocket close handler by class name.
pub fn register_raw_do_ws_close(
  class_name : String,
  handler : async (EventPayload, Env) -> EventResult raise Error,
) -> Unit {
  do_ws_close_handlers.set(class_name, handler)
}

///|
/// Register a Durable Object WebSocket error handler by class name.
pub fn register_raw_do_ws_error(
  class_name : String,
  handler : async (EventPayload, Env) -> EventResult raise Error,
) -> Unit {
  do_ws_error_handlers.set(class_name, handler)
}

///|
/// Register a Tail Worker handler.
pub fn register_raw_tail(
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  tail_handler.val = Some(handler)
}

///|
/// Register an Email Routing handler.
pub fn register_raw_email(
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  email_handler.val = Some(handler)
}

///|
/// Register a WorkerEntrypoint RPC handler by class name.
pub fn register_raw_service_rpc(
  class_name : String,
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  service_rpc_handlers.set(class_name, handler)
}

///|
/// Register a WorkerEntrypoint fetch handler by class name.
pub fn register_raw_service_fetch(
  class_name : String,
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  service_fetch_handlers.set(class_name, handler)
}

///|
/// Register a WorkflowEntrypoint run handler by class name.
pub fn register_raw_workflow_run(
  class_name : String,
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  workflow_run_handlers.set(class_name, handler)
}

///|
/// Register a PipelineTransformationEntrypoint run handler by class name.
pub fn register_raw_pipeline_transform(
  class_name : String,
  handler : async (EventPayload, Env, ExecutionContext) -> EventResult raise Error,
) -> Unit {
  pipeline_transform_handlers.set(class_name, handler)
}

///|
fn parse_meta_object(meta : String) -> Map[String, Json] {
  let parsed = Some(parse_json(meta)) catch { _ => None }
  match parsed {
    Some(Object(obj)) => obj
    _ => Map([])
  }
}

///|
fn meta_get_i32(obj : Map[String, Json], key : String, default : Int32) -> Int32 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default
  }
}

///|
fn meta_get_string(obj : Map[String, Json], key : String, default : String) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default
  }
}

///|
fn extract_class_name(meta : String) -> String {
  let parsed = Some(parse_json(meta)) catch { _ => None }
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
  let parsed = Some(parse_json(meta)) catch { _ => None }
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
/// Called by the Wasm/WasmGC host when an async host call completes.
pub fn resolve(call_id : Int32, ok : Int32) -> Unit {
  resolve_pending(call_id, ok)
}

///|
/// Universal entrypoint called by the host shim for all Cloudflare events.
pub fn dispatch(task_id : Int32, kind : Int32) -> Unit {
  let meta = transport_read_in_meta()
  let body = transport_read_in_body()
  let payload : EventPayload = { meta, body, }
  let env = Env::new()
  let ctx : ExecutionContext = { task_id, props: extract_props(meta) }
  let prev_task = active_task_id.val
  active_task_id.val = task_id
  run_async_raw(async fn() noraise {
    let result : Result[EventResult, String] = try {
      match kind {
        0 =>
          match fetch_handler.val {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No fetch handler registered")
          }
        1 =>
          match scheduled_handler.val {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No scheduled handler registered")
          }
        2 =>
          match queue_handler.val {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No queue handler registered")
          }
        3 => {
          let cls = extract_class_name(meta)
          match do_fetch_handlers.get(cls) {
            Some(h) => Ok(h(payload, env))
            None => Err("No Durable Object fetch handler registered for \{cls}")
          }
        }
        4 => {
          let cls = extract_class_name(meta)
          match do_alarm_handlers.get(cls) {
            Some(h) => Ok(h(payload, env))
            None => Err("No Durable Object alarm handler registered for \{cls}")
          }
        }
        5 => {
          let cls = extract_class_name(meta)
          match do_rpc_handlers.get(cls) {
            Some(h) => Ok(h(payload, env))
            None => Err("No Durable Object RPC handler registered for \{cls}")
          }
        }
        6 => {
          let cls = extract_class_name(meta)
          match do_ws_message_handlers.get(cls) {
            Some(h) => Ok(h(payload, env))
            None => Err("No Durable Object WS message handler registered for \{cls}")
          }
        }
        7 => {
          let cls = extract_class_name(meta)
          match do_ws_close_handlers.get(cls) {
            Some(h) => Ok(h(payload, env))
            None => Err("No Durable Object WS close handler registered for \{cls}")
          }
        }
        8 => {
          let cls = extract_class_name(meta)
          match do_ws_error_handlers.get(cls) {
            Some(h) => Ok(h(payload, env))
            None => Err("No Durable Object WS error handler registered for \{cls}")
          }
        }
        9 =>
          match tail_handler.val {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No tail handler registered")
          }
        10 =>
          match email_handler.val {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No email handler registered")
          }
        11 => {
          let cls = extract_class_name(meta)
          match service_rpc_handlers.get(cls) {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No WorkerEntrypoint RPC handler registered for \{cls}")
          }
        }
        12 => {
          let cls = extract_class_name(meta)
          match service_fetch_handlers.get(cls) {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No WorkerEntrypoint fetch handler registered for \{cls}")
          }
        }
        13 => {
          let cls = extract_class_name(meta)
          match workflow_run_handlers.get(cls) {
            Some(h) => Ok(h(payload, env, ctx))
            None => Err("No WorkflowEntrypoint run handler registered for \{cls}")
          }
        }
        14 => {
          let obj = parse_meta_object(meta)
          let callback_id = meta_get_i32(obj, "callbackId", 0)
          let step_name = meta_get_string(obj, "stepName", "")
          let step_count = meta_get_i32(obj, "stepCount", 0)
          let attempt = meta_get_i32(obj, "attempt", 1)
          match workflow_step_callbacks.get(callback_id) {
            Some(cb) => Ok(cb(step_name, step_count, attempt))
            None =>
              Err(
                "No WorkflowStep callback registered for id \{callback_id}",
              )
          }
        }
        KIND_PIPELINE_TRANSFORM => {
          let cls = extract_class_name(meta)
          match pipeline_transform_handlers.get(cls) {
            Some(h) => Ok(h(payload, env, ctx))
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
  active_task_id.val = prev_task
}
