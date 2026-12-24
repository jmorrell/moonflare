///|
async fn transport_host_call(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> @transport.TransportResponse raise HostError {
  @transport.host_call(op, meta, body~) catch {
    @transport.TransportError(msg) => raise HostError(msg)
  }
}

///|
pub(all) struct Env {}

///|
pub fn Env::new() -> Env {
  Env::{}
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
  let resp = transport_host_call("env.var", { "name": name })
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
  let resp = transport_host_call("env.json", { "name": name })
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
  task_id : Int
  priv props : Json
}

///|
pub fn ExecutionContext::new(
  task_id : Int,
  props~ : Json = Json::null(),
) -> ExecutionContext {
  { task_id, props }
}

///|
/// Read the `ctx.props` metadata attached to a loopback `WorkerEntrypoint` call.
pub fn ExecutionContext::props(self : ExecutionContext) -> Json {
  self.props
}

///|
/// Run `f` as a detached background task under its own independent task ID.
pub fn spawn_background(f : async () -> Unit raise Error) -> Unit {
  @transport.spawn_background_with_id(async fn(_bg_id : Int) { f() })
}

///|
fn run_wait_until_op(
  start_op : String,
  task_id : Int,
  work : async () -> Unit noraise,
) -> Unit {
  @transport.spawn_background_with_id(async fn(bg_id : Int) {
    let m : Map[String, Json] = {
      "taskId": Json::number(task_id.to_double()),
      "bgId": Json::number(bg_id.to_double()),
    }
    let start_resp = try {
      Some(transport_host_call(start_op, Json::object(m)))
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
    let _ = Some(transport_host_call("ctx.wait_until_end", Json::object(m))) catch {
      _ => None
    }
  })
}

///|
/// Schedule background work via top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until(work : async () -> Unit noraise) -> Unit {
  run_wait_until_op(
    "ctx.wait_until_global_start",
    @transport.active_task_id(),
    work,
  )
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
    let _ = Some(
      transport_host_call("ctx.pass_through_on_exception", { "taskId": task_id }),
    ) catch {
      _ => None
    }
  })
}
