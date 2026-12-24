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
