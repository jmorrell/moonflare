///|
pub(all) struct EventPayload {
  meta : String
  body : Bytes
}

///|
pub(all) struct EventResult {
  meta : String
  body : Bytes
}

///|
async fn[T, E : Error] suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
extern "js" fn js_env_var_raw(
  env : @cf_sys.JsValue,
  name : String,
) -> @cf_sys.JsValue =
  #| (env, name) => {
  #|   if (!env || typeof env !== "object") return null;
  #|   const v = env[name];
  #|   if (v === undefined || v === null) return null;
  #|   const t = typeof v;
  #|   if (t === "string") return v;
  #|   if (t === "number" || t === "boolean") return String(v);
  #|   return null;
  #| }

///|
extern "js" fn js_err_msg(e : @cf_sys.JsValue) -> String =
  #| (e) => e && e.message ? String(e.message) : String(e)

///|
extern "js" fn js_new_promise(
  executor : ((@cf_sys.JsValue) -> Unit, (@cf_sys.JsValue) -> Unit) -> Unit,
) -> @cf_sys.JsValue =
  #| (exec) => new Promise((resolve, reject) => exec(
  #|   resolve,
  #|   (e) => reject(e instanceof Error ? e : new Error(String(e))),
  #| ))

///|
extern "js" fn js_ctx_wait_until(
  ctx : @cf_sys.JsValue,
  promise : @cf_sys.JsValue,
) -> Unit =
  #| (ctx, p) => {
  #|   if (ctx && typeof ctx.waitUntil === "function") {
  #|     ctx.waitUntil(p);
  #|   }
  #| }

///|
extern "js" fn js_ctx_pass_through(ctx : @cf_sys.JsValue) -> Unit =
  #| (ctx) => {
  #|   if (ctx && typeof ctx.passThroughOnException === "function") {
  #|     ctx.passThroughOnException();
  #|   }
  #| }

///|
extern "js" fn js_ctx_is_stale(ctx : @cf_sys.JsValue) -> Bool =
  #| (ctx) => Boolean(ctx && typeof ctx.__mf_is_stale === "function" && ctx.__mf_is_stale())

///|
/// Await any JavaScript Promise directly via MoonBit's CPS `%async.suspend`.
pub async fn await_js(p : @cf_sys.JsValue) -> @cf_sys.JsValue raise HostError {
  suspend(fn(on_ok, on_err) {
    @cf_sys.promise_then_raw(p, on_ok, fn(e) {
      on_err(HostError(js_err_msg(e)))
    })
  })
}

///|
fn run_async_raw(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
/// Run a MoonBit async function on the JS microtask loop.
/// Wrapped in a regular function so `%async.run` is never inlined directly
/// into an outer `async` state machine.
pub fn run_async(f : async () -> Unit noraise) -> Unit {
  run_async_raw(f)
}

///|
/// Run a MoonBit async function and expose its completion as a native JS Promise.
pub fn run_js_promise(
  work : async () -> @cf_sys.JsValue raise Error,
) -> @cf_sys.JsValue {
  js_new_promise(fn(resolve, reject) {
    @cf_sys.run_with_reject_scope(reject, fn() {
      run_async(async fn() noraise {
        try {
          let v = work()
          resolve(v)
        } catch {
          err => reject(@cf_sys.js_from_string("\{err}"))
        }
      })
    })
  })
}

///|
/// Run `f` as a detached background task on the native JS target.
pub fn spawn_background(f : async () -> Unit raise Error) -> Unit {
  run_async(async fn() noraise { let _ = f() catch { _ => () } })
}

///|
/// Native Cloudflare Workers `env` handle.
struct Env {
  raw : @cf_sys.JsValue
}

///|
pub fn Env::new() -> Env {
  { raw: @cf_sys.js_object_new(), }
}

///|
pub fn Env::from_js(raw : @cf_sys.JsValue) -> Env {
  { raw, }
}

///|
pub fn Env::raw_js(self : Env) -> @cf_sys.JsValue {
  self.raw
}

///|
/// Look up a Cloudflare binding object on `env[name]`, raising `HostError` if missing.
pub fn Env::js_binding(
  self : Env,
  name : String,
) -> @cf_sys.JsValue raise HostError {
  @cf_sys.EnvLike::get_binding_js(self.raw, name) catch {
    @cf_sys.CfError(msg) => raise HostError(msg)
  }
}

///|
pub impl @cf_sys.EnvLike for Env with fn get_binding_js(self, name) {
  @cf_sys.EnvLike::get_binding_js(self.raw, name)
}

///|
/// Read a plain text environment variable or secret directly from `env[name]`.
#warnings("-67-24")
pub async fn Env::var_opt(self : Env, name : String) -> String? raise HostError {
  let v = js_env_var_raw(self.raw, name)
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    Some(@cf_sys.js_as_string(v))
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
#warnings("-67-24")
pub async fn Env::var_json(self : Env, name : String) -> Json? raise HostError {
  let v = @cf_sys.js_object_get(self.raw, name)
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    let converted = js_val_to_json_checked(v)
    match converted {
      String(s) => {
        let parsed_s : Json? = Some(parse_json(s)) catch { _ => None }
        match parsed_s {
          Some(parsed) => Some(parsed)
          None => Some(converted)
        }
      }
      _ => Some(converted)
    }
  }
}

///|
/// Native Cloudflare Workers `ExecutionContext` handle.
struct ExecutionContext {
  raw : @cf_sys.JsValue
  fallback_props : Json
}

///|
pub fn ExecutionContext::new(
  _task_id : Int32,
  props~ : Json = Json::null(),
) -> ExecutionContext {
  { raw: @cf_sys.js_undefined(), fallback_props: props, }
}

///|
pub fn ExecutionContext::from_js(raw : @cf_sys.JsValue) -> ExecutionContext {
  { raw, fallback_props: Json::null(), }
}

///|
pub fn ExecutionContext::raw_js(self : ExecutionContext) -> @cf_sys.JsValue {
  self.raw
}

///|
/// Read the `ctx.props` metadata attached to a loopback `WorkerEntrypoint` call.
pub fn ExecutionContext::props(self : ExecutionContext) -> Json {
  let v = @cf_sys.js_object_get(self.raw, "props")
  if @cf_sys.js_is_nullish(v) {
    self.fallback_props
  } else {
    js_val_to_json(v)
  }
}

///|
/// Schedule background work via top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until(work : async () -> Unit noraise) -> Unit {
  @cf_sys.wait_until(work) catch {
    _ => ()
  }
}

///|
/// Schedule background work directly via Cloudflare's `ctx.waitUntil(...)`.
pub fn ExecutionContext::wait_until(
  self : ExecutionContext,
  work : async () -> Unit noraise,
) -> Unit {
  if js_ctx_is_stale(self.raw) {
    return
  }
  let promise = run_js_promise(async fn() {
    work()
    @cf_sys.js_undefined()
  })
  js_ctx_wait_until(self.raw, promise)
}

///|
/// Fall back to origin on unhandled exceptions (`ctx.passThroughOnException()`).
pub fn ExecutionContext::pass_through_on_exception(
  self : ExecutionContext,
) -> Unit {
  js_ctx_pass_through(self.raw)
}
