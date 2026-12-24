///|
async fn[T, E : Error] suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
extern "js" fn js_empty_obj() -> JsAny =
  #| () => ({})

///|
extern "js" fn js_undef() -> JsAny =
  #| () => undefined

///|
extern "js" fn js_is_nullish_raw(v : JsAny) -> Bool =
  #| (v) => v === null || v === undefined

///|
extern "js" fn js_as_string_raw(v : JsAny) -> String =
  #| (v) => String(v)

///|
extern "js" fn js_env_var_raw(env : JsAny, name : String) -> JsAny =
  #| (env, name) => {
  #|   if (!env || typeof env !== "object") return null;
  #|   const v = env[name];
  #|   return typeof v === "string" ? v : null;
  #| }

///|
extern "js" fn js_promise_then(
  p : JsAny,
  on_ok : (JsAny) -> Unit,
  on_err : (String) -> Unit,
) -> Unit =
  #| (p, ok, err) => {
  #|   Promise.resolve(p).then(
  #|     (v) => ok(v),
  #|     (e) => err(e && e.message ? String(e.message) : String(e)),
  #|   );
  #| }

///|
extern "js" fn js_new_promise(
  executor : ((JsAny) -> Unit, (String) -> Unit) -> Unit,
) -> JsAny =
  #| (exec) => new Promise((resolve, reject) => exec(resolve, (msg) => reject(new Error(msg))))

///|
extern "js" fn js_global_wait_until(promise : JsAny) -> Unit =
  #| (p) => {
  #|   const mod = globalThis && globalThis.__mf_cf_workers;
  #|   if (mod && typeof mod.waitUntil === "function") {
  #|     mod.waitUntil(p);
  #|   }
  #| }

///|
extern "js" fn js_ctx_wait_until(ctx : JsAny, promise : JsAny) -> Unit =
  #| (ctx, p) => {
  #|   if (ctx && typeof ctx.waitUntil === "function") {
  #|     ctx.waitUntil(p);
  #|   }
  #| }

///|
extern "js" fn js_ctx_props_raw(ctx : JsAny) -> JsAny =
  #| (ctx) => {
  #|   if (!ctx || ctx.props === undefined) return null;
  #|   return ctx.props;
  #| }

///|
extern "js" fn js_env_raw_value(env : JsAny, name : String) -> JsAny =
  #| (env, name) => {
  #|   if (!env || typeof env !== "object") return null;
  #|   const v = env[name];
  #|   return v === undefined ? null : v;
  #| }

///|
extern "js" fn js_ctx_pass_through(ctx : JsAny) -> Unit =
  #| (ctx) => {
  #|   if (ctx && typeof ctx.passThroughOnException === "function") {
  #|     ctx.passThroughOnException();
  #|   }
  #| }

///|
/// Await any JavaScript Promise directly via MoonBit's CPS `%async.suspend`.
pub async fn await_js(p : JsAny) -> JsAny raise HostError {
  suspend(fn(on_ok, on_err) {
    js_promise_then(p, on_ok, fn(msg) { on_err(HostError(msg)) })
  })
}

///|
/// Run a MoonBit async function and expose its completion as a native JS Promise.
pub fn run_js_promise(work : async () -> JsAny raise Error) -> JsAny {
  js_new_promise(fn(resolve, reject) {
    run_async_raw(async fn() noraise {
      try {
        let v = work()
        resolve(v)
      } catch {
        err => reject("\{err}")
      }
    })
  })
}

///|
/// Run `f` as a detached background task on the native JS target. There is no
/// task cancellation on the JS target, so this simply runs `f` detached, with
/// errors swallowed (handle them inside `f`).
pub fn spawn_background(f : async () -> Unit raise Error) -> Unit {
  run_async_raw(async fn() noraise {
    let _ = try {
      f()
    } catch {
      _ => ()
    }
  })
}

///|
/// Native Cloudflare Workers `env` handle on the `js` target.
pub struct Env {
  priv raw : JsAny
}

///|
pub fn Env::new() -> Env {
  { raw: js_empty_obj() }
}

///|
pub fn Env::from_js(raw : JsAny) -> Env {
  { raw, }
}

///|
pub fn Env::raw_js(self : Env) -> JsAny {
  self.raw
}

///|
/// Look up a Cloudflare binding object on `env[name]`, raising `HostError` if missing.
pub fn Env::js_binding(self : Env, name : String) -> JsAny raise HostError {
  let err_msg : Ref[String?] = { val: None }
  let res = js_env_binding_try(self.raw, name, fn(msg) {
    err_msg.val = Some(msg)
  })
  match err_msg.val {
    Some(msg) => raise HostError(msg)
    None => res
  }
}

///|
extern "js" fn js_raw_to_cf_sys_js_value(v : JsAny) -> @cf_sys.JsValue =
  #| (v) => v

///|
pub impl @cf_sys.EnvLike for Env with get_binding_js(self, name) {
  @cf_sys.EnvLike::get_binding_js(js_raw_to_cf_sys_js_value(self.raw), name)
}

///|
extern "js" fn js_env_binding_try(
  env : JsAny,
  name : String,
  set_err : (String) -> Unit,
) -> JsAny =
  #| (env, name, setErr) => {
  #|   if (!env || typeof env !== "object" || env[name] == null) {
  #|     setErr(`Missing Cloudflare binding: ${name}`);
  #|     return null;
  #|   }
  #|   return env[name];
  #| }

///|
/// Read a plain text environment variable or secret directly from `env[name]`.
#warnings("-67-24")
pub async fn Env::var_opt(self : Env, name : String) -> String? raise HostError {
  let v = js_env_var_raw(self.raw, name)
  if js_is_nullish_raw(v) {
    None
  } else {
    Some(js_as_string_raw(v))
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
  let v = js_env_raw_value(self.raw, name)
  if js_is_nullish_raw(v) {
    None
  } else {
    let converted = js_val_to_json(v)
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
/// Native Cloudflare Workers `ExecutionContext` handle on the `js` target.
pub struct ExecutionContext {
  task_id : Int
  priv raw : JsAny
  priv fallback_props : Json
}

///|
pub fn ExecutionContext::new(
  task_id : Int,
  props~ : Json = Json::null(),
) -> ExecutionContext {
  { task_id, raw: js_undef(), fallback_props: props }
}

///|
pub fn ExecutionContext::from_js(raw : JsAny) -> ExecutionContext {
  { task_id: 0, raw, fallback_props: Json::null() }
}

///|
pub fn ExecutionContext::raw_js(self : ExecutionContext) -> JsAny {
  self.raw
}

///|
/// Read the `ctx.props` metadata attached to a loopback `WorkerEntrypoint` call.
pub fn ExecutionContext::props(self : ExecutionContext) -> Json {
  let v = js_ctx_props_raw(self.raw)
  if js_is_nullish_raw(v) {
    self.fallback_props
  } else {
    js_val_to_json(v)
  }
}

///|
extern "js" fn js_ctx_is_stale(ctx : JsAny) -> Bool =
  #| (ctx) => Boolean(ctx && typeof ctx.__mf_is_stale === "function" && ctx.__mf_is_stale())

///|
/// Schedule background work via top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until(work : async () -> Unit noraise) -> Unit {
  let promise = run_js_promise(async fn() {
    work()
    js_undef()
  })
  js_global_wait_until(promise)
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
    js_undef()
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
