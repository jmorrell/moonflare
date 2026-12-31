///|
extern "js" fn js_pairs_from_headers(
  headers : @runtime.JsAny,
  push : (String, String) -> Unit,
) -> Unit =
  #| (headers, push) => {
  #|   if (!headers || typeof headers.forEach !== "function") return;
  #|   headers.forEach((v, k) => push(String(k), String(v)));
  #| }

///|
fn js_headers_to_pairs(headers : @runtime.JsAny) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  js_pairs_from_headers(headers, fn(k, v) { out.push((k, v)) })
  out
}

///|
fn js_pairs_to_js_headers(pairs : Array[(String, String)]) -> @runtime.JsAny {
  let arr = @js_ffi.js_array_new()
  for pair in pairs {
    let entry = @js_ffi.js_array_new()
    @js_ffi.js_array_push(entry, @js_ffi.js_str(pair.0))
    @js_ffi.js_array_push(entry, @js_ffi.js_str(pair.1))
    @js_ffi.js_array_push(arr, entry)
  }
  arr
}

///|
fn js_prop_str_or(
  obj : @runtime.JsAny,
  key : String,
  default : String,
) -> String {
  let v = @js_ffi.js_obj_prop(obj, key)
  if @js_ffi.js_is_nullish(v) {
    default
  } else {
    @js_ffi.js_as_string(v)
  }
}

///|
fn js_prop_int_or(
  obj : @runtime.JsAny,
  key : String,
  default : Int,
) -> Int {
  let v = @js_ffi.js_obj_prop(obj, key)
  if @js_ffi.js_is_nullish(v) {
    default
  } else {
    @js_ffi.js_as_int(v)
  }
}

///|
fn js_prop_int64_or(
  obj : @runtime.JsAny,
  key : String,
  default : Int64,
) -> Int64 {
  let v = @js_ffi.js_obj_prop(obj, key)
  if @js_ffi.js_is_nullish(v) {
    default
  } else {
    @js_ffi.js_as_double(v).to_int64()
  }
}

///|
fn js_prop_bool_or(obj : @runtime.JsAny, key : String, default : Bool) -> Bool {
  let v = @js_ffi.js_obj_prop(obj, key)
  if @js_ffi.js_is_nullish(v) {
    default
  } else {
    @js_ffi.js_as_bool(v)
  }
}

///|
fn register_js_scheduled(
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
fn register_js_queue(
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
fn register_js_do_fetch(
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
fn register_js_do_alarm(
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
fn register_js_do_rpc(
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
fn register_js_do_ws_message(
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
fn register_js_do_ws_close(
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
fn register_js_do_ws_error(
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
fn register_js_tail(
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
fn register_js_email(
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
fn register_js_service_rpc(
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
fn register_js_service_fetch(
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
fn register_js_workflow_run_raw(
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
fn register_js_pipeline_transform(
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
