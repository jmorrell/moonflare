///|
#external
priv type JsVal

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
extern "js" fn js_null() -> JsVal =
  #| () => null

///|
extern "js" fn js_bool(b : Bool) -> JsVal =
  #| (b) => b

///|
extern "js" fn js_num(n : Double) -> JsVal =
  #| (n) => n

///|
extern "js" fn js_str(s : String) -> JsVal =
  #| (s) => s

///|
extern "js" fn js_arr(len : Int32) -> JsVal =
  #| (len) => new Array(len)

///|
extern "js" fn js_arr_set(arr : JsVal, idx : Int32, v : JsVal) -> Unit =
  #| (arr, idx, v) => { arr[idx] = v; }

///|
extern "js" fn js_obj() -> JsVal =
  #| () => ({})

///|
extern "js" fn js_obj_set(obj : JsVal, key : String, v : JsVal) -> Unit =
  #| (obj, key, v) => { obj[key] = v; }

///|
extern "js" fn js_stringify(v : JsVal) -> String =
  #| (v) => JSON.stringify(v)

///|
extern "js" fn js_parse_json_raw(
  raw : String,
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
  set_err : (String) -> Unit,
) -> Json =
  #| (raw, mkNull, mkBool, mkNum, mkStr, arrNew, arrPush, arrDone, objNew, objSet, objDone, setErr) => {
  #|   try {
  #|     const conv = (v) => {
  #|       if (v === null || v === undefined) return mkNull();
  #|       const t = typeof v;
  #|       if (t === "boolean") return mkBool(v);
  #|       if (t === "number") return mkNum(v);
  #|       if (t === "string") return mkStr(v);
  #|       if (Array.isArray(v)) {
  #|         const a = arrNew();
  #|         for (let i = 0; i < v.length; i++) arrPush(a, conv(v[i]));
  #|         return arrDone(a);
  #|       }
  #|       const m = objNew();
  #|       const keys = Object.keys(v);
  #|       for (let i = 0; i < keys.length; i++) {
  #|         const k = keys[i];
  #|         objSet(m, k, conv(v[k]));
  #|       }
  #|       return objDone(m);
  #|     };
  #|     return conv(JSON.parse(raw));
  #|   } catch (e) {
  #|     setErr(e && e.message ? e.message : String(e));
  #|     return mkNull();
  #|   }
  #| }

///|
fn json_to_jsval(value : Json) -> JsVal {
  match value {
    Null => js_null()
    True => js_bool(true)
    False => js_bool(false)
    Number(n, ..) => js_num(n)
    String(s) => js_str(s)
    Array(arr) => {
      let out = js_arr(arr.length())
      for i = 0; i < arr.length(); i = i + 1 {
        js_arr_set(out, i, json_to_jsval(arr[i]))
      }
      out
    }
    Object(map) => {
      let out = js_obj()
      for k, v in map {
        js_obj_set(out, k, json_to_jsval(v))
      }
      out
    }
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
  let result = js_parse_json_raw(
    raw,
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
    fn(msg) { err_msg.val = Some(msg) },
  )
  match err_msg.val {
    Some(msg) => raise HostError("Invalid JSON: \{msg}")
    None => result
  }
}

///|
/// Serialize JSON using V8's native `JSON.stringify` on JS.
pub fn stringify_json(value : Json) -> String {
  js_stringify(json_to_jsval(value))
}
