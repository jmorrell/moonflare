///|
pub(all) struct Env {}

///|
pub fn Env::new() -> Env {
  Env::{ }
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
async fn env_json_string_value(
  m : Map[String, Json],
  s : String,
) -> Json? raise HostError {
  let parsed_s : Json? = Some(parse_json(s)) catch { _ => None }
  match parsed_s {
    Some(v) => Some(v)
    None => {
      let json_res : HostResponse? = Some(host_call("env.json", Json::object(m))) catch {
        _ => None
      }
      match json_res {
        None => Some(Json::string(s))
        Some(jr) => {
          let jp = parse_json(jr.meta) catch { _ => Json::null() }
          match jp {
            Object(jo) =>
              match jo.get("value") {
                None => Some(Json::string(s))
                Some(Null) => Some(Json::string(s))
                Some(v) => Some(v)
              }
            _ => Some(Json::string(s))
          }
        }
      }
    }
  }
}

///|
async fn env_json_host_value(m : Map[String, Json]) -> Json? raise HostError {
  let json_res : HostResponse? = Some(host_call("env.json", Json::object(m))) catch {
    _ => None
  }
  match json_res {
    None => None
    Some(jr) => {
      let jp = parse_json(jr.meta) catch { _ => Json::null() }
      match jp {
        Object(jo) =>
          match jo.get("value") {
            None => None
            Some(Null) => None
            Some(v) => Some(v)
          }
        _ => None
      }
    }
  }
}

///|
/// Read a JSON environment variable / `bindings.json(...)` binding.
pub async fn Env::var_json(self : Env, name : String) -> Json? raise HostError {
  let _ = self
  let m : Map[String, Json] = Map([])
  m.set("name", Json::string(name))
  let var_res : HostResponse? = Some(host_call("env.var", Json::object(m))) catch {
    _ => None
  }
  match var_res {
    None => env_json_host_value(m)
    Some(resp) => {
      let parsed = parse_json(resp.meta) catch { _ => Json::null() }
      match parsed {
        Object(obj) =>
          match obj.get("value") {
            None => env_json_host_value(m)
            Some(Null) => env_json_host_value(m)
            Some(String(s)) => env_json_string_value(m, s)
            Some(v) => Some(v)
          }
        _ => env_json_host_value(m)
      }
    }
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
/// Schedule background work via Cloudflare's `ctx.waitUntil(...)`.
pub fn ExecutionContext::wait_until(
  self : ExecutionContext,
  work : async () -> Unit noraise,
) -> Unit {
  let task_id = self.task_id
  spawn_background_with_id(async fn(bg_id : Int32) {
    let m : Map[String, Json] = Map([])
    m.set("taskId", Json::number(task_id.to_double()))
    m.set("bgId", Json::number(bg_id.to_double()))
    let start_resp = try {
      Some(host_call("ctx.wait_until_start", Json::object(m)))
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
