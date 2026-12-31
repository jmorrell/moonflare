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
    out.push(@runtime.js_val_to_json_checked(@cf_sys.js_array_get(arr, i)))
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
  handler : async (@cf_sys.JsValue, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  js_set_sink(kind, fn(
    raw : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      handler(
        raw,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      @cf_sys.js_undefined()
    })
  })
}
