///|
/// Opaque handle to any JavaScript value (only available on the `js` target).
#external
pub type JsAny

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
extern "js" fn js_null() -> JsAny =
  #| () => null

///|
extern "js" fn js_bool(b : Bool) -> JsAny =
  #| (b) => b

///|
extern "js" fn js_num(n : Double) -> JsAny =
  #| (n) => n

///|
extern "js" fn js_str(s : String) -> JsAny =
  #| (s) => s

///|
extern "js" fn js_arr(len : Int32) -> JsAny =
  #| (len) => new Array(len)

///|
extern "js" fn js_arr_set(arr : JsAny, idx : Int32, v : JsAny) -> Unit =
  #| (arr, idx, v) => { arr[idx] = v; }

///|
extern "js" fn js_obj() -> JsAny =
  #| () => ({})

///|
extern "js" fn js_obj_set(obj : JsAny, key : String, v : JsAny) -> Unit =
  #| (obj, key, v) => { obj[key] = v; }

///|
extern "js" fn js_stringify(v : JsAny) -> String =
  #| (v) => JSON.stringify(v)

///|
extern "js" fn js_conv_to_json(
  v : JsAny,
  mk_null : () -> Json,
  mk_bool : (Bool) -> Json,
  mk_num : (Double) -> Json,
  mk_str : (String) -> Json,
  arr_new : () -> Array[Json],
  arr_push : (Array[Json], Json) -> Unit,
  arr_done : (Array[Json]) -> Json,
  obj_new : () -> Map[String, Json],
  obj_set : (Map[String, Json], String, Json) -> Unit,
  obj_done : (Map[String, Json]) -> Json,
) -> Json =
  #| (root, mkNull, mkBool, mkNum, mkStr, arrNew, arrPush, arrDone, objNew, objSet, objDone) => {
  #|   const conv = (v) => {
  #|     if (v === null || v === undefined) return mkNull();
  #|     const t = typeof v;
  #|     if (t === "boolean") return mkBool(v);
  #|     if (t === "number") return mkNum(v);
  #|     if (t === "string") return mkStr(v);
  #|     if (t === "bigint") return mkNum(Number(v));
  #|     if (Array.isArray(v)) {
  #|       const a = arrNew();
  #|       for (let i = 0; i < v.length; i++) arrPush(a, conv(v[i]));
  #|       return arrDone(a);
  #|     }
  #|     const m = objNew();
  #|     const keys = Object.keys(v);
  #|     for (let i = 0; i < keys.length; i++) {
  #|       const k = keys[i];
  #|       if (v[k] !== undefined) objSet(m, k, conv(v[k]));
  #|     }
  #|     return objDone(m);
  #|   };
  #|   return conv(root);
  #| }

///|
extern "js" fn js_json_parse_try(
  raw : String,
  set_err : (String) -> Unit,
) -> JsAny =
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
pub fn json_to_js_val(value : Json) -> JsAny {
  match value {
    Null => js_null()
    True => js_bool(true)
    False => js_bool(false)
    Number(n, ..) => js_num(n)
    String(s) => js_str(s)
    Array(arr) => {
      let out = js_arr(arr.length())
      for i = 0; i < arr.length(); i = i + 1 {
        js_arr_set(out, i, json_to_js_val(arr[i]))
      }
      out
    }
    Object(map) => {
      let out = js_obj()
      for k, v in map {
        js_obj_set(out, k, json_to_js_val(v))
      }
      out
    }
  }
}

///|
/// Convert any native JS value directly into a MoonBit `Json` value.
pub fn js_val_to_json(value : JsAny) -> Json {
  js_conv_to_json(
    value,
    fn() { Json::null() },
    fn(b) { Json::boolean(b) },
    fn(n) { Json::number(n) },
    fn(s) { Json::string(s) },
    fn() { [] },
    fn(a, v) { a.push(v) },
    fn(a) { Json::array(a) },
    fn() { Map([]) },
    fn(m, k, v) { m.set(k, v) },
    fn(m) { Json::object(m) },
  )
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
