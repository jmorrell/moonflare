///|
/// Re-export `@cf_sys.JsValue` as the single JS value type across MoonFlare.
pub using @cf_sys {type JsValue}

///|
extern "js" fn js_encode_utf8(s : String) -> Bytes =
  #| (s) => {
  #|   const enc = (globalThis.__mf_te ||= new TextEncoder());
  #|   return enc.encode(s);
  #| }

///|
extern "js" fn js_decode_utf8(b : Bytes) -> String =
  #| (b) => {
  #|   const dec = (globalThis.__mf_td ||= new TextDecoder());
  #|   return dec.decode(b);
  #| }

///|
extern "js" fn js_stringify(v : @cf_sys.JsValue) -> String =
  #| (v) => JSON.stringify(v)

///|
extern "js" fn js_json_parse_try(
  raw : String,
  set_err : (String) -> Unit,
) -> @cf_sys.JsValue =
  #| (raw, setErr) => {
  #|   try {
  #|     return JSON.parse(raw);
  #|   } catch (e) {
  #|     setErr(e && e.message ? e.message : String(e));
  #|     return null;
  #|   }
  #| }

///|
/// Convert a MoonBit `Json` value directly into a native JS value.
pub fn json_to_js_val(value : Json) -> @cf_sys.JsValue {
  @cf_sys.json_to_js_value(value)
}

///|
/// Convert any native JS value directly into a MoonBit `Json` value.
pub fn js_val_to_json(value : @cf_sys.JsValue) -> Json {
  @cf_sys.js_to_json_lossy(value)
}

///|
/// Strictly convert a native JS value into a MoonBit `Json` value, raising
/// `HostError` on non-JSON structured-clone values (`ArrayBuffer`,
/// `ArrayBuffer.isView` / `TypedArray` / `Uint8Array`, `Map`, `Set`, `BigInt`)
/// or circular references. `Date` converts to an ISO-8601 string (or `null`
/// for invalid dates) and `NaN` / `Infinity` / `-Infinity` convert to `null`.
pub fn js_val_to_json_checked(value : @cf_sys.JsValue) -> Json raise HostError {
  @cf_sys.js_to_json_checked(value) catch {
    @cf_sys.CfError(msg) => raise HostError(msg)
  }
}

///|
/// Decode UTF-8 bytes into a String using V8's native `TextDecoder` on JS.
pub fn decode_utf8_lossy(bytes : Bytes) -> String {
  if bytes.length() == 0 {
    return ""
  }
  js_decode_utf8(bytes)
}

///|
/// Encode a String into UTF-8 Bytes using V8's native `TextEncoder` on JS.
pub fn encode_utf8(s : String) -> Bytes {
  if s.length() == 0 {
    return b""
  }
  js_encode_utf8(s)
}

///|
/// Parse JSON using V8's native `JSON.parse` on JS (avoids bundling moonbitlang/core/json + strconv).
pub fn parse_json(raw : String) -> Json raise HostError {
  let err_msg : Ref[String?] = { val: None, }
  let parsed = js_json_parse_try(raw, fn(msg) { err_msg.val = Some(msg) })
  match err_msg.val {
    Some(msg) => raise HostError("Invalid JSON: \{msg}")
    None => js_val_to_json(parsed)
  }
}

///|
/// Serialize JSON using V8's native `JSON.stringify` on JS.
pub fn stringify_json(value : Json) -> String {
  js_stringify(json_to_js_val(value))
}
