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
extern "js" fn js_set_sink_fetch(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.fetch = h;
  #| }

///|
/// Register a high-level async HTTP fetch handler directly on the native JS entrypoint.
pub fn on_fetch(
  handler : async (@http.Request, Env, ExecutionContext) -> @http.Response raise Error,
) -> Unit {
  js_set_sink_fetch(fn(raw_req, env, ctx) {
    run_js_promise(async fn() {
      let req = @http.Request::from_js(raw_req)
      let resp = handler(
        req,
        Env::from_js(env),
        ExecutionContext::from_js(ctx),
      )
      resp.to_js_response()
    })
  })
}

///|
/// Trait implemented by environment types that can be constructed from a raw
/// Cloudflare Workers `Env` (`Env` itself as identity, generated `AppEnv` in
/// `moonflare.generated.mbt`, or any custom environment wrapper).
pub(open) trait FromEnv {
  from_env(Env) -> Self
}

///|
pub impl FromEnv for Env with from_env(env) {
  env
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
/// Look up a Cloudflare binding object on `env[name]`, raising `CfError` if missing.
pub fn Env::js_binding(
  self : Env,
  name : String,
) -> @cf_sys.JsValue raise CfError {
  @cf_sys.EnvLike::get_binding_js(self.raw, name)
}

///|
pub impl @cf_sys.EnvLike for Env with fn get_binding_js(self, name) {
  @cf_sys.EnvLike::get_binding_js(self.raw, name)
}

///|
/// Read a plain text environment variable or secret synchronously from `env[name]`.
pub fn Env::var_opt(self : Env, name : String) -> String? {
  let v = js_env_var_raw(self.raw, name)
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    Some(@cf_sys.js_as_string(v))
  }
}

///|
/// Read a required environment variable synchronously, raising `CfError` if absent.
pub fn Env::var_required(self : Env, name : String) -> String raise CfError {
  match self.var_opt(name) {
    Some(v) => v
    None => raise @cf_sys.CfError::from_message("Missing required env var: \{name}")
  }
}

///|
/// Read a JSON environment variable / `bindings.json(...)` binding synchronously.
pub fn Env::var_json(self : Env, name : String) -> Json? raise CfError {
  let v = @cf_sys.js_object_get(self.raw, name)
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    let converted = @cf_sys.js_to_json_checked(v)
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
/// Trait implemented by execution contexts that expose Cloudflare loopback
/// exports (`ctx.exports`), including both `ExecutionContext` and
/// `DurableObjectContext`.
pub(open) trait ExportsContext {
  raw_exports_ctx(Self) -> @cf_sys.JsValue
}

///|
pub impl ExportsContext for ExecutionContext with raw_exports_ctx(self) {
  self.raw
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
    @cf_sys.js_to_json_lossy(v)
  }
}

///|
/// Read and decode `ctx.props` into a typed MoonBit value implementing `@json.FromJson`.
pub fn[T : @json.FromJson] ExecutionContext::props_as(
  self : ExecutionContext,
) -> T raise @json.JsonDecodeError {
  @json.from_json(self.props())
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
/// Return the raw `ctx.exports` loopback exports object on this execution
/// context (`undefined` when absent).
pub fn ExecutionContext::exports_js(self : ExecutionContext) -> @cf_sys.JsValue {
  if @cf_sys.js_is_nullish(self.raw) {
    @cf_sys.js_undefined()
  } else {
    @cf_sys.js_object_get(self.raw, "exports")
  }
}

///|
/// Schedule background work via `ctx.waitUntil(...)`, catching any raised
/// error and emitting a structured `log_error` tagged with `label`.
pub fn ExecutionContext::wait_until_logged(
  self : ExecutionContext,
  label : String,
  f : async () -> Unit raise Error,
) -> Unit {
  self.wait_until(async fn() noraise {
    f() catch {
      err =>
        log_error(
          "wait_until_failed",
          data={ "label": label, "error": "\{err}" },
        )
    }
  })
}

///|
/// Fall back to origin on unhandled exceptions (`ctx.passThroughOnException()`).
pub fn ExecutionContext::pass_through_on_exception(
  self : ExecutionContext,
) -> Unit {
  js_ctx_pass_through(self.raw)
}
