///|
/// Error raised by `cf_sys` host calls and JSON conversions.
#derive(Debug)
pub(all) suberror CfError {
  CfError(String)
}

///|
/// Return the underlying error message.
pub fn CfError::message(self : CfError) -> String {
  match self {
    CfError(msg) => msg
  }
}

///|
/// Return the error message as a `String`.
pub fn CfError::to_string(self : CfError) -> String {
  self.message()
}

///|
pub impl Show for CfError with output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Opaque JavaScript value handle (`any` on `--target js`, native Wasm `externref` on `--target wasm-gc`).
#external
pub type JsValue

///|
/// Opaque JavaScript `Promise` handle (`externref` on `--target wasm-gc`).
#external
pub type JsPromise

///|
/// Opaque handle to a native JavaScript `Date` instance.
#external
pub type JsDate

///|
/// Opaque handle to a Cloudflare Workers `RpcTarget` (`cloudflare:workers`).
///
/// Subclassing `RpcTarget` is JS-class-based; this handle supports passing,
/// inspecting, and disposing `RpcTarget` instances on both JS and WasmGC.
#external
pub type RpcTarget

///|
/// Opaque handle to a Cloudflare Workers `RpcStub` (`cloudflare:workers`).
///
/// Supports constructing (`RpcStub::new`), duplicating (`dup`), calling remote
/// methods (`call`), and disposing (`dispose`) on both JS and WasmGC.
#external
pub type RpcStub

///|
/// Ambient Cloudflare Workers `env` object (`import { env } from "cloudflare:workers"`).
///
/// Implements `EnvLike`, so you can pass `@cf.env()` to `KVNamespace::from_env`
/// etc., including inside `with_env` / `with_env_and_exports` scopes.
pub fn env() -> JsValue raise CfError {
  cf_workers_export("env")
}

///|
/// Ambient Cloudflare Workers `exports` object (`import { exports } from "cloudflare:workers"`).
pub fn exports() -> JsValue raise CfError {
  cf_workers_export("exports")
}

///|
/// Something that can resolve a named Cloudflare binding handle.
pub(open) trait EnvLike {
  fn get_binding_js(Self, String) -> JsValue raise CfError
}

///|
fn string_opt_to_js(opt : String?) -> JsValue {
  match opt {
    Some(s) => js_from_string(s)
    None => js_undefined()
  }
}

///|
fn js_opt_to_js(opt : JsValue?) -> JsValue {
  match opt {
    Some(v) => v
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
/// Convert a JavaScript `Array`, `Float32Array`, or `Float64Array` into a
/// MoonBit `Array[Double]` without JSON serialization.
pub fn js_to_double_array(v : JsValue) -> Array[Double] raise CfError {
  if !js_is_double_array_source(v) {
    raise CfError("[cf_sys] expected Array, Float32Array, or Float64Array")
  }
  let len = js_array_length(v)
  let out : Array[Double] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    out.push(js_as_double(js_array_get(v, i)))
  }
  out
}

///|
/// Convert a plain JavaScript object into a `Map[String, String]` without JSON
/// serialization.
pub fn js_to_string_map(v : JsValue) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  if js_is_nullish(v) {
    return out
  }
  let keys = js_object_keys(v)
  let len = js_array_length(keys)
  for i = 0; i < len; i = i + 1 {
    let k = js_as_string(js_array_get(keys, i))
    out.set(k, js_as_string(js_object_get(v, k)))
  }
  out
}

///|
/// Convert a MoonBit `Int64` to a JavaScript `number` (when within the IEEE-754
/// safe integer range `±(2^53 - 1)`) or `bigint` (otherwise).
pub fn js_from_int64(v : Int64) -> JsValue {
  if v >= -9007199254740991L && v <= 9007199254740991L {
    js_from_double(v.to_double())
  } else {
    js_bigint_from_string(v.to_string())
  }
}

///|
/// Convert a JavaScript `number` or `bigint` into a MoonBit `Int64`.
pub fn js_to_int64(v : JsValue) -> Int64 raise CfError {
  let raw = js_int64_to_string(v)
  @string.parse_int64(raw, radix=10) catch {
    err => raise CfError("cf_sys Int64 decode error: \{err}")
  }
}

///|
/// Convert a `Map[String, String]` into a plain JavaScript object.
pub fn string_map_to_js(m : Map[String, String]) -> JsValue {
  let obj = js_object_new()
  for k, v in m {
    js_object_set(obj, k, js_from_string(v))
  }
  obj
}

///|
/// Convert an `Array[(String, String)]` of header pairs into a JavaScript
/// `Array<[string, string]>` (`HeadersInit` tuple sequence), preserving
/// duplicate header names such as multiple `Set-Cookie` headers.
pub fn headers_init_to_js(headers : Array[(String, String)]) -> JsValue {
  let arr = js_array_new()
  for pair in headers {
    let entry = js_array_new()
    js_array_push(entry, js_from_string(pair.0))
    js_array_push(entry, js_from_string(pair.1))
    js_array_push(arr, entry)
  }
  arr
}

///|
/// Conversion trait for native attribute values accepted by `Span::set_attribute`.
pub(open) trait SpanAttrValue {
  fn to_js_attr(Self) -> JsValue raise CfError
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

///|
/// Conversion trait for algorithm descriptors accepted by `SubtleCrypto` methods.
pub(open) trait CryptoAlgorithm {
  fn to_js_algorithm(Self) -> JsValue raise CfError
}

///|
pub impl CryptoAlgorithm for String with to_js_algorithm(self) {
  js_from_string(self)
}

///|
pub impl CryptoAlgorithm for Json with to_js_algorithm(self) {
  json_to_js(self)
}

///|
/// Conversion trait for raw MIME content accepted by `EmailMessage::new`.
pub(open) trait EmailMessageBody {
  fn to_js_email_body(Self) -> JsValue raise CfError
}

///|
pub impl EmailMessageBody for String with to_js_email_body(self) {
  js_from_string(self)
}

///|
pub impl EmailMessageBody for Bytes with to_js_email_body(self) {
  ReadableStream::from_bytes(self).as_js_value()
}

///|
pub impl EmailMessageBody for ReadableStream with to_js_email_body(self) {
  self.as_js_value()
}

///|
/// Conversion trait for inputs accepted by `SendEmail::send` (`EmailMessage` or JSON `EmailMessageBuilder`).
pub(open) trait SendEmailInput {
  fn to_js_email_input(Self) -> JsValue raise CfError
}

///|
pub impl SendEmailInput for EmailMessage with to_js_email_input(self) {
  self.as_js_value()
}

///|
pub impl SendEmailInput for Json with to_js_email_input(self) {
  json_to_js(self)
}

///|
/// Construct a new `EmailMessage` imported from `"cloudflare:email"`
/// (`new EmailMessage(from, to, raw)`).
pub fn[V : EmailMessageBody] EmailMessage::new(
  from : String,
  to : String,
  raw : V,
) -> EmailMessage raise CfError {
  let raw_val = unwrap_ffi_result(
    ffi_email_message_ctor_new(from, to, EmailMessageBody::to_js_email_body(raw)),
  )
  EmailMessage::from_js_value(raw_val)
}
