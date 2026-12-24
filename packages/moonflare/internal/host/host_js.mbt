///|
/// Register the native JS fetch handler directly with the Worker entrypoint sink.
pub fn register_js_fetch(
  handler : async (@runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> @runtime.JsAny raise Error,
) -> Unit {
  @js_ffi.js_set_sink_fetch(fn(req, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        req,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
    })
  })
}

///|
/// Register the native JS scheduled handler directly with the Worker entrypoint sink.
pub fn register_js_scheduled(
  handler : async (@runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_scheduled(fn(ctrl, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        ctrl,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register the native JS queue handler directly with the Worker entrypoint sink.
pub fn register_js_queue(
  handler : async (@runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_queue(fn(batch, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        batch,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS Durable Object fetch handler by class name.
pub fn register_js_do_fetch(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.JsAny, @runtime.Env) -> @runtime.JsAny raise Error,
) -> Unit {
  @js_ffi.js_set_sink_do_fetch(class_name, fn(state, req, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, req, @runtime.Env::from_js(env))
    })
  })
}

///|
/// Register a native JS Durable Object alarm handler by class name.
pub fn register_js_do_alarm(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.Env) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_do_alarm(class_name, fn(state, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, @runtime.Env::from_js(env))
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS Durable Object RPC dispatcher by class name.
pub fn register_js_do_rpc(
  class_name : String,
  handler : async (@runtime.JsAny, String, @runtime.JsAny, @runtime.Env) -> @runtime.JsAny raise Error,
) -> Unit {
  @js_ffi.js_set_sink_do_rpc(class_name, fn(state, method_name, args, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, method_name, args, @runtime.Env::from_js(env))
    })
  })
}

///|
/// Register a native JS Durable Object WebSocket Hibernation message handler.
pub fn register_js_do_ws_message(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.JsAny, @runtime.JsAny, @runtime.Env) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_do_ws_message(class_name, fn(state, ws, msg, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, ws, msg, @runtime.Env::from_js(env))
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS Durable Object WebSocket Hibernation close handler.
pub fn register_js_do_ws_close(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.JsAny, Int, String, Bool, @runtime.Env) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_do_ws_close(class_name, fn(
    state,
    ws,
    code,
    reason,
    was_clean,
    env,
  ) {
    @runtime.run_js_promise(async fn() {
      handler(state, ws, code, reason, was_clean, @runtime.Env::from_js(env))
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS Durable Object WebSocket Hibernation error handler.
pub fn register_js_do_ws_error(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.JsAny, String, @runtime.Env) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_do_ws_error(class_name, fn(state, ws, err_msg, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, ws, err_msg, @runtime.Env::from_js(env))
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS Tail Worker handler.
pub fn register_js_tail(
  handler : async (@runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_tail(fn(events, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        events,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS Email Routing handler.
pub fn register_js_email(
  handler : async (@runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @js_ffi.js_set_sink_email(fn(message, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        message,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @js_ffi.js_undefined()
    })
  })
}

///|
/// Register a native JS WorkerEntrypoint RPC dispatcher by class name.
pub fn register_js_service_rpc(
  class_name : String,
  handler : async (String, @runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> @runtime.JsAny raise Error,
) -> Unit {
  @js_ffi.js_set_sink_service_rpc(class_name, fn(method_name, args, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        method_name,
        args,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
    })
  })
}

///|
/// Register a native JS WorkerEntrypoint fetch handler by class name.
pub fn register_js_service_fetch(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> @runtime.JsAny raise Error,
) -> Unit {
  @js_ffi.js_set_sink_service_fetch(class_name, fn(raw_req, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        raw_req,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
    })
  })
}

///|
/// Register a native JS WorkflowEntrypoint run handler returning its own JS Promise.
pub fn register_js_workflow_run_raw(
  class_name : String,
  handler : (@runtime.JsAny, @runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> @runtime.JsAny,
) -> Unit {
  @js_ffi.js_set_sink_workflow_run(class_name, fn(event, step, env, ctx) {
    handler(
      event,
      step,
      @runtime.Env::from_js(env),
      @runtime.ExecutionContext::from_js(ctx),
    )
  })
}

///|
/// Register a native JS PipelineTransformationEntrypoint run handler by class name.
pub fn register_js_pipeline_transform(
  class_name : String,
  handler : async (@runtime.JsAny, @runtime.JsAny, @runtime.Env, @runtime.ExecutionContext) -> @runtime.JsAny raise Error,
) -> Unit {
  @js_ffi.js_set_sink_pipeline_transform(class_name, fn(
    records,
    metadata,
    env,
    ctx,
  ) {
    @runtime.run_js_promise(async fn() {
      handler(
        records,
        metadata,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
    })
  })
}
