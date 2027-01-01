///|
extern "js" fn js_fetcher_fetch_unified(
  fetcher : @cf_sys.JsValue,
  input : @cf_sys.JsValue,
  http_method : @cf_sys.JsValue,
  headers : @cf_sys.JsValue,
  body : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (fetcher, input, method, headers, body) => {
  #|   try {
  #|     const isReq =
  #|       (typeof Request === "function" && input instanceof Request) ||
  #|       (input !== null &&
  #|         input !== undefined &&
  #|         typeof input === "object" &&
  #|         !(typeof URL === "function" && input instanceof URL) &&
  #|         typeof input.url === "string");
  #|     const hasMethod = method !== undefined;
  #|     const hasHeaders = headers !== undefined;
  #|     const hasBody = body !== undefined;
  #|     if (isReq) {
  #|       if (!hasMethod && !hasHeaders && !hasBody) {
  #|         return Promise.resolve(fetcher.fetch(input));
  #|       }
  #|       const init = {};
  #|       const m = hasMethod ? String(method).toUpperCase() : undefined;
  #|       if (hasMethod) init.method = m;
  #|       if (hasHeaders) init.headers = headers;
  #|       if (hasBody) {
  #|         const effectiveMethod = m || String(input.method || "GET").toUpperCase();
  #|         if (effectiveMethod !== "GET" && effectiveMethod !== "HEAD") {
  #|           init.body = body;
  #|         } else if (body.byteLength > 0) {
  #|           init.body = body;
  #|         }
  #|       }
  #|       if (hasMethod && (m === "GET" || m === "HEAD") && !hasBody && input.body != null) {
  #|         if (!hasHeaders && input.headers) init.headers = input.headers;
  #|         return Promise.resolve(fetcher.fetch(input.url, init));
  #|       }
  #|       return Promise.resolve(fetcher.fetch(input, init));
  #|     }
  #|     const m = (hasMethod ? String(method) : "GET").toUpperCase();
  #|     const init = { method: m };
  #|     if (hasHeaders) init.headers = headers;
  #|     if (hasBody && m !== "GET" && m !== "HEAD" && body.byteLength > 0) {
  #|       init.body = body;
  #|     }
  #|     return Promise.resolve(fetcher.fetch(input, init));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
async fn fetcher_fetch_unified(
  fetcher : @cf_sys.JsValue,
  input : &@http.FetchInput,
  http_method : @http.Method?,
  headers : &@http.ToHeaders?,
  body : Bytes?,
) -> @http.Response raise @cf_sys.CfError {
  let js_input = input.to_fetch_js()
  let method_arg = match http_method {
    Some(m) => @cf_sys.js_from_string(m.to_string())
    None => @cf_sys.js_undefined()
  }
  let headers_arg = match headers {
    Some(h) => @cf_sys.headers_init_to_js(h.to_header_pairs())
    None => @cf_sys.js_undefined()
  }
  let body_arg = match body {
    Some(b) => @cf_sys.js_from_bytes(b)
    None => @cf_sys.js_undefined()
  }
  let resp = @cf_sys.await_promise(
    js_fetcher_fetch_unified(fetcher, js_input, method_arg, headers_arg, body_arg),
  )
  @http.Response::from_js(resp)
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
) -> Bytes raise @cf_sys.CfError {
  let err_msg : Ref[String?] = { val: None, }
  let bytes = js_copy_bytes_checked(v, label, fn(msg) {
    err_msg.val = Some(msg)
  })
  match err_msg.val {
    Some(msg) => raise @cf_sys.CfError::from_message(msg)
    None => bytes
  }
}

///|
fn unwrap_sync_envelope(
  envelope : @cf_sys.JsValue,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  if !js_prop_bool_or(envelope, "ok", false) {
    let err = @cf_sys.js_object_get(envelope, "error")
    if @cf_sys.js_is_nullish(err) {
      raise @cf_sys.CfError::from_message("cf_sys host call failed")
    } else {
      raise @cf_sys.CfError::from_js(err)
    }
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
) -> Array[Json] raise @cf_sys.CfError {
  let len = @cf_sys.js_array_length(arr)
  let out : Array[Json] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    out.push(@cf_sys.js_to_json_checked(@cf_sys.js_array_get(arr, i)))
  }
  out
}

///|
fn[A, B] unsafe_js_cast(x : A) -> B = "%identity"

///|
extern "js" fn js_set_sink_raw(kind : String, handler : @cf_sys.JsValue) -> Unit =
  #| (kind, h) => { const s = globalThis.__mf_js_sink; if (s) s[kind] = h; }

///|
extern "js" fn js_set_class_sink_raw(
  kind : String,
  class_name : String,
  handler : @cf_sys.JsValue,
) -> Unit =
  #| (kind, cls, h) => { const s = globalThis.__mf_js_sink; if (s) (s[kind] ||= Object.create(null))[cls] = h; }

///|
fn[F] js_set_sink(kind : String, handler : F) -> Unit {
  js_set_sink_raw(kind, unsafe_js_cast(handler))
}

///|
fn[F] js_set_class_sink(kind : String, class_name : String, handler : F) -> Unit {
  js_set_class_sink_raw(kind, class_name, unsafe_js_cast(handler))
}

///|
fn register_js_event(
  kind : String,
  handler : async (@cf_sys.JsValue, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink(kind, fn(
    raw : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      handler(raw, Env::from_js(env), ExecutionContext::from_js(ctx))
      @cf_sys.js_undefined()
    })
  })
}
