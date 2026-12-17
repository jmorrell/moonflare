///|
/// Opaque JavaScript value handle (`any` on `--target js`, native Wasm `externref` on `--target wasm-gc`).
#external
pub type JsValue

///|
/// Opaque JavaScript `Promise` handle (`externref` on `--target wasm-gc`).
#external
pub type JsPromise

///|
fn[T : @json.FromJson] decode_data_struct(j : Json) -> T raise @runtime.HostError {
  @json.from_json(j) catch {
    err => raise @runtime.HostError("cf_sys JSON decode error: \{err}")
  }
}

///|
pub fn json_opt_to_js(opt : Json?) -> JsValue raise @runtime.HostError {
  match opt {
    Some(j) => json_to_js(j)
    None => js_undefined()
  }
}

///|
pub fn string_opt_to_js(opt : String?) -> JsValue {
  match opt {
    Some(s) => js_from_string(s)
    None => js_undefined()
  }
}

///|
pub fn js_opt_to_js(opt : JsValue?) -> JsValue {
  match opt {
    Some(v) => v
    None => js_undefined()
  }
}

///|
pub fn[T : ToJson] to_json_opt_to_js(
  opt : T?,
) -> JsValue raise @runtime.HostError {
  match opt {
    Some(v) => json_to_js(ToJson::to_json(v))
    None => js_undefined()
  }
}

///|
/// Build a native JavaScript array from a list of `JsValue` handles.
pub fn js_array_from_values(values : Array[JsValue]) -> JsValue {
  let arr = js_array_new()
  for v in values {
    js_array_push(arr, v)
  }
  arr
}

///|
/// Conversion trait for native attribute values accepted by `Span::set_attribute`.
pub(open) trait SpanAttrValue {
  fn to_js_attr(Self) -> JsValue raise @runtime.HostError
}

///|
pub impl SpanAttrValue for String with to_js_attr(self) {
  js_from_string(self)
}

///|
pub impl SpanAttrValue for Bool with to_js_attr(self) {
  js_from_bool(self)
}

///|
pub impl SpanAttrValue for Int with to_js_attr(self) {
  js_from_int(self)
}

///|
pub impl SpanAttrValue for Int64 with to_js_attr(self) {
  js_from_double(self.to_double())
}

///|
pub impl SpanAttrValue for Double with to_js_attr(self) {
  js_from_double(self)
}

///|
pub impl SpanAttrValue for Json with to_js_attr(self) {
  json_to_js(self)
}

///|
pub impl[T : ToJson] SpanAttrValue for Array[T] with to_js_attr(self) {
  json_to_js(ToJson::to_json(self))
}
