///|
extern "js" fn js_obj_prop(obj : @runtime.JsAny, key : String) -> @runtime.JsAny =
  #| (o, k) => (o != null ? o[k] : undefined)

///|
extern "js" fn js_array_new() -> @runtime.JsAny =
  #| () => []

///|
extern "js" fn js_array_push(arr : @runtime.JsAny, val : @runtime.JsAny) -> Unit =
  #| (a, v) => { a.push(v); }

///|
extern "js" fn js_array_len(arr : @runtime.JsAny) -> Int32 =
  #| (a) => (Array.isArray(a) ? a.length : 0)

///|
extern "js" fn js_array_get(arr : @runtime.JsAny, idx : Int32) -> @runtime.JsAny =
  #| (a, i) => a[i]

///|
extern "js" fn js_obj_new() -> @runtime.JsAny =
  #| () => ({})

///|
extern "js" fn js_obj_set(
  obj : @runtime.JsAny,
  key : String,
  val : @runtime.JsAny,
) -> Unit =
  #| (o, k, v) => { o[k] = v; }

///|
extern "js" fn js_from_string(s : String) -> @runtime.JsAny =
  #| (s) => s

///|
extern "js" fn js_from_int(n : Int32) -> @runtime.JsAny =
  #| (n) => n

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
  let arr = js_array_new()
  for pair in pairs {
    let entry = js_array_new()
    js_array_push(entry, js_from_string(pair.0))
    js_array_push(entry, js_from_string(pair.1))
    js_array_push(arr, entry)
  }
  arr
}

///|
fn js_prop_str_or(
  obj : @runtime.JsAny,
  key : String,
  default : String,
) -> String {
  let v = js_obj_prop(obj, key)
  if @runtime.js_is_nullish(v) {
    default
  } else {
    @runtime.js_as_string(v)
  }
}

///|
fn js_prop_int_or(
  obj : @runtime.JsAny,
  key : String,
  default : Int32,
) -> Int32 {
  let v = js_obj_prop(obj, key)
  if @runtime.js_is_nullish(v) {
    default
  } else {
    @runtime.js_as_int(v)
  }
}

///|
fn js_prop_int64_or(
  obj : @runtime.JsAny,
  key : String,
  default : Int64,
) -> Int64 {
  let v = js_obj_prop(obj, key)
  if @runtime.js_is_nullish(v) {
    default
  } else {
    @runtime.js_as_double(v).to_int64()
  }
}

///|
fn js_prop_bool_or(obj : @runtime.JsAny, key : String, default : Bool) -> Bool {
  let v = js_obj_prop(obj, key)
  if @runtime.js_is_nullish(v) {
    default
  } else {
    @runtime.js_as_bool(v)
  }
}
