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
extern "js" fn js_as_bytes_raw(v : JsAny) -> Bytes =
  #| (v) => {
  #|   if (v instanceof Uint8Array) return v;
  #|   if (ArrayBuffer.isView(v)) {
  #|     return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
  #|   }
  #|   return new Uint8Array(v);
  #| }

///|
extern "js" fn js_as_int_raw(v : JsAny) -> Int32 =
  #| (v) => v | 0

///|
extern "js" fn js_as_double_raw(v : JsAny) -> Double =
  #| (v) => Number(v)

///|
extern "js" fn js_as_bool_raw(v : JsAny) -> Bool =
  #| (v) => Boolean(v)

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
extern "js" fn js_set_sink_fetch(
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.fetch = h;
  #| }

///|
extern "js" fn js_set_sink_scheduled(
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.scheduled = h;
  #| }

///|
extern "js" fn js_set_sink_queue(
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.queue = h;
  #| }

///|
extern "js" fn js_set_sink_do_fetch(
  class_name : String,
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doFetch ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_do_alarm(
  class_name : String,
  handler : (JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doAlarm ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_do_rpc(
  class_name : String,
  handler : (JsAny, String, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doRpc ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_do_ws_message(
  class_name : String,
  handler : (JsAny, JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doWsMessage ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_do_ws_close(
  class_name : String,
  handler : (JsAny, JsAny, Int32, String, Bool, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doWsClose ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_do_ws_error(
  class_name : String,
  handler : (JsAny, JsAny, String, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doWsError ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_tail(
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.tail = h;
  #| }

///|
extern "js" fn js_set_sink_email(
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.email = h;
  #| }

///|
extern "js" fn js_set_sink_service_rpc(
  class_name : String,
  handler : (String, JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.serviceRpc ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_service_fetch(
  class_name : String,
  handler : (JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.serviceFetch ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_workflow_run(
  class_name : String,
  handler : (JsAny, JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.workflowRun ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
extern "js" fn js_set_sink_pipeline_transform(
  class_name : String,
  handler : (JsAny, JsAny, JsAny, JsAny) -> JsAny,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.pipelineTransform ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub fn js_undefined() -> JsAny {
  js_undef()
}

///|
pub fn js_is_nullish(v : JsAny) -> Bool {
  js_is_nullish_raw(v)
}

///|
pub fn js_as_string(v : JsAny) -> String {
  js_as_string_raw(v)
}

///|
pub fn js_as_bytes(v : JsAny) -> Bytes {
  js_as_bytes_raw(v)
}

///|
pub fn js_as_int(v : JsAny) -> Int32 {
  js_as_int_raw(v)
}

///|
pub fn js_as_double(v : JsAny) -> Double {
  js_as_double_raw(v)
}

///|
pub fn js_as_bool(v : JsAny) -> Bool {
  js_as_bool_raw(v)
}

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
  { raw: js_empty_obj(), }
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
  let err_msg : Ref[String?] = { val: None, }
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
  task_id : Int32
  priv raw : JsAny
}

///|
pub fn ExecutionContext::new(task_id : Int32) -> ExecutionContext {
  { task_id, raw: js_undef(), }
}

///|
pub fn ExecutionContext::from_js(raw : JsAny) -> ExecutionContext {
  { task_id: 0, raw, }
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
    Json::null()
  } else {
    js_val_to_json(v)
  }
}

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

///|
/// Register the native JS fetch handler directly with the Worker entrypoint sink.
pub fn register_js_fetch(
  handler : async (JsAny, Env, ExecutionContext) -> JsAny raise Error,
) -> Unit {
  js_set_sink_fetch(fn(req, env, ctx) {
    run_js_promise(async fn() {
      handler(req, Env::from_js(env), ExecutionContext::from_js(ctx))
    })
  })
}

///|
/// Register the native JS scheduled handler directly with the Worker entrypoint sink.
pub fn register_js_scheduled(
  handler : async (JsAny, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_scheduled(fn(ctrl, env, ctx) {
    run_js_promise(async fn() {
      handler(ctrl, Env::from_js(env), ExecutionContext::from_js(ctx))
      js_undef()
    })
  })
}

///|
/// Register the native JS queue handler directly with the Worker entrypoint sink.
pub fn register_js_queue(
  handler : async (JsAny, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_queue(fn(batch, env, ctx) {
    run_js_promise(async fn() {
      handler(batch, Env::from_js(env), ExecutionContext::from_js(ctx))
      js_undef()
    })
  })
}

///|
/// Register a native JS Durable Object fetch handler by class name.
pub fn register_js_do_fetch(
  class_name : String,
  handler : async (JsAny, JsAny, Env) -> JsAny raise Error,
) -> Unit {
  js_set_sink_do_fetch(class_name, fn(state, req, env) {
    run_js_promise(async fn() { handler(state, req, Env::from_js(env)) })
  })
}

///|
/// Register a native JS Durable Object alarm handler by class name.
pub fn register_js_do_alarm(
  class_name : String,
  handler : async (JsAny, Env) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_alarm(class_name, fn(state, env) {
    run_js_promise(async fn() {
      handler(state, Env::from_js(env))
      js_undef()
    })
  })
}

///|
/// Register a native JS Durable Object RPC dispatcher by class name.
pub fn register_js_do_rpc(
  class_name : String,
  handler : async (JsAny, String, JsAny, Env) -> JsAny raise Error,
) -> Unit {
  js_set_sink_do_rpc(class_name, fn(state, method_name, args, env) {
    run_js_promise(async fn() {
      handler(state, method_name, args, Env::from_js(env))
    })
  })
}

///|
/// Register a native JS Durable Object WebSocket Hibernation message handler.
pub fn register_js_do_ws_message(
  class_name : String,
  handler : async (JsAny, JsAny, JsAny, Env) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_ws_message(class_name, fn(state, ws, msg, env) {
    run_js_promise(async fn() {
      handler(state, ws, msg, Env::from_js(env))
      js_undef()
    })
  })
}

///|
/// Register a native JS Durable Object WebSocket Hibernation close handler.
pub fn register_js_do_ws_close(
  class_name : String,
  handler : async (JsAny, JsAny, Int32, String, Bool, Env) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_ws_close(class_name, fn(
    state,
    ws,
    code,
    reason,
    was_clean,
    env,
  ) {
    run_js_promise(async fn() {
      handler(state, ws, code, reason, was_clean, Env::from_js(env))
      js_undef()
    })
  })
}

///|
/// Register a native JS Durable Object WebSocket Hibernation error handler.
pub fn register_js_do_ws_error(
  class_name : String,
  handler : async (JsAny, JsAny, String, Env) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_ws_error(class_name, fn(state, ws, err_msg, env) {
    run_js_promise(async fn() {
      handler(state, ws, err_msg, Env::from_js(env))
      js_undef()
    })
  })
}

///|
/// Register a native JS Tail Worker handler.
pub fn register_js_tail(
  handler : async (JsAny, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_tail(fn(events, env, ctx) {
    run_js_promise(async fn() {
      handler(events, Env::from_js(env), ExecutionContext::from_js(ctx))
      js_undef()
    })
  })
}

///|
/// Register a native JS Email Routing handler.
pub fn register_js_email(
  handler : async (JsAny, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_email(fn(message, env, ctx) {
    run_js_promise(async fn() {
      handler(message, Env::from_js(env), ExecutionContext::from_js(ctx))
      js_undef()
    })
  })
}

///|
/// Register a native JS WorkerEntrypoint RPC dispatcher by class name.
pub fn register_js_service_rpc(
  class_name : String,
  handler : async (String, JsAny, Env, ExecutionContext) -> JsAny raise Error,
) -> Unit {
  js_set_sink_service_rpc(class_name, fn(method_name, args, env, ctx) {
    run_js_promise(async fn() {
      handler(
        method_name,
        args,
        Env::from_js(env),
        ExecutionContext::from_js(ctx),
      )
    })
  })
}

///|
/// Register a native JS WorkerEntrypoint fetch handler by class name.
pub fn register_js_service_fetch(
  class_name : String,
  handler : async (JsAny, Env, ExecutionContext) -> JsAny raise Error,
) -> Unit {
  js_set_sink_service_fetch(class_name, fn(raw_req, env, ctx) {
    run_js_promise(async fn() {
      handler(raw_req, Env::from_js(env), ExecutionContext::from_js(ctx))
    })
  })
}

///|
/// Register a native JS WorkflowEntrypoint run handler returning its own JS Promise
/// (used by `@bindings.on_workflow_run` so `NonRetryableError` rejects as a real
/// `cloudflare:workflows` `NonRetryableError`).
pub fn register_js_workflow_run_raw(
  class_name : String,
  handler : (JsAny, JsAny, Env, ExecutionContext) -> JsAny,
) -> Unit {
  js_set_sink_workflow_run(class_name, fn(event, step, env, ctx) {
    handler(event, step, Env::from_js(env), ExecutionContext::from_js(ctx))
  })
}

///|
/// Register a native JS PipelineTransformationEntrypoint run handler by class name.
pub fn register_js_pipeline_transform(
  class_name : String,
  handler : async (JsAny, JsAny, Env, ExecutionContext) -> JsAny raise Error,
) -> Unit {
  js_set_sink_pipeline_transform(class_name, fn(records, metadata, env, ctx) {
    run_js_promise(async fn() {
      handler(
        records,
        metadata,
        Env::from_js(env),
        ExecutionContext::from_js(ctx),
      )
    })
  })
}

///|
/// Whether the native JS host environment is active (always `true` on `--target js`).
pub fn has_platform_transport() -> Bool {
  true
}

///|
/// No-op on the native JS target (allows explicit `mf_resolve` exports to DCE cleanly).
pub fn resolve(call_id : Int32, ok : Int32) -> Unit {
  let _ = (call_id, ok)
  ()
}

///|
/// No-op on the native JS target (allows explicit `mf_dispatch` exports to DCE cleanly).
pub fn dispatch(task_id : Int32, kind : Int32) -> Unit {
  let _ = (task_id, kind)
  ()
}
