///|
fn to_host_err(err : @cf_sys.CfError) -> @runtime.HostError {
  @runtime.HostError(err.message())
}

///|
fn headers_opt_to_js(headers : &@http.ToHeaders?) -> @cf_sys.JsValue {
  match headers {
    Some(h) => @cf_sys.headers_init_to_js(h.to_header_pairs())
    None => @cf_sys.js_array_new()
  }
}

///|
fn build_request_init(
  http_method : String,
  headers : &@http.ToHeaders?,
  body : Bytes,
) -> @cf_sys.RequestInit {
  let m = http_method.to_upper()
  let body_opt : @cf_sys.JsValue? = if m != "GET" &&
    m != "HEAD" &&
    body.length() > 0 {
    Some(@cf_sys.js_from_bytes(body))
  } else {
    None
  }
  @cf_sys.RequestInit::new(
    method_=m,
    headers=headers_opt_to_js(headers),
    body?=body_opt,
  )
}

///|
extern "js" fn js_copy_bytes_checked(
  v : @cf_sys.JsValue,
  label : String,
  set_err : (String) -> Unit,
) -> Bytes =
  #| (v, label, setErr) => {
  #|   if (v instanceof Uint8Array) return v.slice();
  #|   if (
  #|     (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|     (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer) ||
  #|     Object.prototype.toString.call(v) === "[object ArrayBuffer]" ||
  #|     Object.prototype.toString.call(v) === "[object SharedArrayBuffer]"
  #|   ) {
  #|     return new Uint8Array(v).slice();
  #|   }
  #|   if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|     return new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice();
  #|   }
  #|   const kind = v === null ? "null" : (v && v.constructor && v.constructor.name) || typeof v;
  #|   setErr(`${label} expected binary value (Uint8Array/ArrayBuffer), got ${kind}`);
  #|   return new Uint8Array(0);
  #| }

///|
fn js_as_bytes_checked(
  v : @cf_sys.JsValue,
  label : String,
) -> Bytes raise @runtime.HostError {
  let err_msg : Ref[String?] = { val: None, }
  let bytes = js_copy_bytes_checked(v, label, fn(msg) {
    err_msg.val = Some(msg)
  })
  match err_msg.val {
    Some(msg) => raise @runtime.HostError(msg)
    None => bytes
  }
}

///|
fn unwrap_sync_envelope(
  envelope : @cf_sys.JsValue,
) -> @cf_sys.JsValue raise @runtime.HostError {
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @cf_sys.js_as_string(@cf_sys.js_object_get(envelope, "error")),
    )
  }
  @cf_sys.js_object_get(envelope, "value")
}

///|
fn js_prop_str_or(
  obj : @cf_sys.JsValue,
  key : String,
  default : String,
) -> String {
  let v = @cf_sys.js_object_get(obj, key)
  if @cf_sys.js_is_nullish(v) {
    default
  } else {
    @cf_sys.js_as_string(v)
  }
}

///|
fn js_prop_int_or(
  obj : @cf_sys.JsValue,
  key : String,
  default : Int32,
) -> Int32 {
  let v = @cf_sys.js_object_get(obj, key)
  if @cf_sys.js_is_nullish(v) {
    default
  } else {
    @cf_sys.js_as_int(v)
  }
}

///|
fn js_prop_int64_or(
  obj : @cf_sys.JsValue,
  key : String,
  default : Int64,
) -> Int64 {
  let v = @cf_sys.js_object_get(obj, key)
  if @cf_sys.js_is_nullish(v) {
    default
  } else {
    @cf_sys.js_as_double(v).to_int64()
  }
}

///|
fn js_prop_bool_or(obj : @cf_sys.JsValue, key : String, default : Bool) -> Bool {
  let v = @cf_sys.js_object_get(obj, key)
  if @cf_sys.js_is_nullish(v) {
    default
  } else {
    @cf_sys.js_as_bool(v)
  }
}

///|
fn decode_string_array(arr : @cf_sys.JsValue) -> Array[String] {
  let len = @cf_sys.js_array_length(arr)
  let out : Array[String] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    out.push(@cf_sys.js_as_string(@cf_sys.js_array_get(arr, i)))
  }
  out
}

///|
fn decode_json_array_checked(
  arr : @cf_sys.JsValue,
) -> Array[Json] raise @runtime.HostError {
  let len = @cf_sys.js_array_length(arr)
  let out : Array[Json] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    out.push(@runtime.js_val_to_json_checked(@cf_sys.js_array_get(arr, i)))
  }
  out
}

///|
extern "js" fn js_set_sink_scheduled(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => { const s = globalThis.__mf_js_sink; if (s) s.scheduled = h; }

///|
extern "js" fn js_set_sink_queue(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => { const s = globalThis.__mf_js_sink; if (s) s.queue = h; }

///|
extern "js" fn js_set_sink_do_fetch(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.doFetch ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_do_alarm(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.doAlarm ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_do_rpc(
  class_name : String,
  handler : (@cf_sys.JsValue, String, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.doRpc ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_do_ws_message(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.doWsMessage ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_do_ws_close(
  class_name : String,
  handler : (
    @cf_sys.JsValue,
    @cf_sys.JsValue,
    Int32,
    String,
    Bool,
    @cf_sys.JsValue,
  ) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.doWsClose ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_do_ws_error(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, String, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.doWsError ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_tail(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => { const s = globalThis.__mf_js_sink; if (s) s.tail = h; }

///|
extern "js" fn js_set_sink_email(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => { const s = globalThis.__mf_js_sink; if (s) s.email = h; }

///|
extern "js" fn js_set_sink_service_rpc(
  class_name : String,
  handler : (String, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.serviceRpc ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_service_fetch(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.serviceFetch ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_workflow_run(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.workflowRun ||= Object.create(null))[cls] = h; }

///|
extern "js" fn js_set_sink_pipeline_transform(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s.pipelineTransform ||= Object.create(null))[cls] = h; }

///|
fn register_js_scheduled(
  handler : async (@cf_sys.JsValue, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_scheduled(fn(ctrl, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        ctrl,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_queue(
  handler : async (@cf_sys.JsValue, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_queue(fn(batch, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        batch,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_do_fetch(
  class_name : String,
  handler : async (@cf_sys.JsValue, @cf_sys.JsValue, @runtime.Env) -> @cf_sys.JsValue raise Error,
) -> Unit {
  js_set_sink_do_fetch(class_name, fn(state, req, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, req, @runtime.Env::from_js(env))
    })
  })
}

///|
fn register_js_do_alarm(
  class_name : String,
  handler : async (@cf_sys.JsValue, @runtime.Env) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_alarm(class_name, fn(state, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, @runtime.Env::from_js(env))
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_do_rpc(
  class_name : String,
  handler : async (@cf_sys.JsValue, String, @cf_sys.JsValue, @runtime.Env) -> @cf_sys.JsValue raise Error,
) -> Unit {
  js_set_sink_do_rpc(class_name, fn(state, method_name, args, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, method_name, args, @runtime.Env::from_js(env))
    })
  })
}

///|
fn register_js_do_ws_message(
  class_name : String,
  handler : async (
    @cf_sys.JsValue,
    @cf_sys.JsValue,
    @cf_sys.JsValue,
    @runtime.Env,
  ) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_ws_message(class_name, fn(state, ws, msg, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, ws, msg, @runtime.Env::from_js(env))
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_do_ws_close(
  class_name : String,
  handler : async (
    @cf_sys.JsValue,
    @cf_sys.JsValue,
    Int32,
    String,
    Bool,
    @runtime.Env,
  ) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_ws_close(class_name, fn(
    state,
    ws,
    code,
    reason,
    was_clean,
    env,
  ) {
    @runtime.run_js_promise(async fn() {
      handler(state, ws, code, reason, was_clean, @runtime.Env::from_js(env))
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_do_ws_error(
  class_name : String,
  handler : async (@cf_sys.JsValue, @cf_sys.JsValue, String, @runtime.Env) -> Unit raise Error,
) -> Unit {
  js_set_sink_do_ws_error(class_name, fn(state, ws, err_msg, env) {
    @runtime.run_js_promise(async fn() {
      handler(state, ws, err_msg, @runtime.Env::from_js(env))
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_tail(
  handler : async (@cf_sys.JsValue, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_tail(fn(events, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        events,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_email(
  handler : async (@cf_sys.JsValue, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink_email(fn(message, env, ctx) {
    @runtime.run_js_promise(async fn() {
      handler(
        message,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @cf_sys.js_undefined()
    })
  })
}

///|
fn register_js_service_rpc(
  class_name : String,
  handler : async (
    String,
    @cf_sys.JsValue,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> @cf_sys.JsValue raise Error,
) -> Unit {
  js_set_sink_service_rpc(class_name, fn(method_name, args, env, ctx) {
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
  handler : async (@cf_sys.JsValue, @runtime.Env, @runtime.ExecutionContext) -> @cf_sys.JsValue raise Error,
) -> Unit {
  js_set_sink_service_fetch(class_name, fn(raw_req, env, ctx) {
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
  handler : (
    @cf_sys.JsValue,
    @cf_sys.JsValue,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> @cf_sys.JsValue,
) -> Unit {
  js_set_sink_workflow_run(class_name, fn(event, step, env, ctx) {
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
  handler : async (
    @cf_sys.JsValue,
    @cf_sys.JsValue,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> @cf_sys.JsValue raise Error,
) -> Unit {
  js_set_sink_pipeline_transform(class_name, fn(records, metadata, env, ctx) {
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
