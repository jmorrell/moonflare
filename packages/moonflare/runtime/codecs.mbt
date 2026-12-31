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
extern "js" fn js_conv_to_json(
  v : @cf_sys.JsValue,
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
  #|     if (t === "number") return Number.isFinite(v) ? mkNum(v) : mkNull();
  #|     if (t === "string") return mkStr(v);
  #|     if (t === "bigint") return mkNum(Number(v));
  #|     if (t !== "object") return mkNull();
  #|     if (v instanceof Date || Object.prototype.toString.call(v) === "[object Date]") {
  #|       const ms = typeof v.getTime === "function" ? v.getTime() : NaN;
  #|       return Number.isFinite(ms) ? mkStr(v.toISOString()) : mkNull();
  #|     }
  #|     if (Array.isArray(v)) {
  #|       const a = arrNew();
  #|       for (let i = 0; i < v.length; i++) arrPush(a, conv(v[i]));
  #|       return arrDone(a);
  #|     }
  #|     const m = objNew();
  #|     const keys = Object.keys(v);
  #|     for (let i = 0; i < keys.length; i++) {
  #|       const k = keys[i];
  #|       const prop = v[k];
  #|       const pt = typeof prop;
  #|       if (prop !== undefined && pt !== "function" && pt !== "symbol") {
  #|         objSet(m, k, conv(prop));
  #|       }
  #|     }
  #|     return objDone(m);
  #|   };
  #|   return conv(root);
  #| }

///|
extern "js" fn js_conv_to_json_checked(
  v : @cf_sys.JsValue,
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
  #| (root, mkNull, mkBool, mkNum, mkStr, arrNew, arrPush, arrDone, objNew, objSet, objDone, setErr) => {
  #|   let failed = false;
  #|   const visiting = new Set();
  #|   const fail = (msg) => {
  #|     if (!failed) {
  #|       failed = true;
  #|       setErr(msg);
  #|     }
  #|     return mkNull();
  #|   };
  #|   const getTag = (x) => {
  #|     try {
  #|       return Object.prototype.toString.call(x);
  #|     } catch {
  #|       return "";
  #|     }
  #|   };
  #|   const typeName = (x) => {
  #|     try {
  #|       if (x && x.constructor && typeof x.constructor.name === "string" && x.constructor.name.length > 0) {
  #|         return x.constructor.name;
  #|       }
  #|     } catch {}
  #|     const tag = getTag(x);
  #|     return tag.startsWith("[object ") && tag.endsWith("]") ? tag.slice(8, -1) : "Object";
  #|   };
  #|   const conv = (v) => {
  #|     if (failed) return mkNull();
  #|     if (v === null || v === undefined) return mkNull();
  #|     const t = typeof v;
  #|     if (t === "boolean") return mkBool(v);
  #|     if (t === "number") return Number.isFinite(v) ? mkNum(v) : mkNull();
  #|     if (t === "string") return mkStr(v);
  #|     if (t === "bigint") {
  #|       return fail("Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead");
  #|     }
  #|     if (t !== "object") return mkNull();
  #|     if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|       return fail(`Cannot convert binary value (${typeName(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`);
  #|     }
  #|     if (v instanceof Date) {
  #|       const ms = v.getTime();
  #|       return Number.isFinite(ms) ? mkStr(v.toISOString()) : mkNull();
  #|     }
  #|     if (
  #|       (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|       (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer)
  #|     ) {
  #|       return fail(`Cannot convert binary value (${typeName(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`);
  #|     }
  #|     if (v instanceof Map) {
  #|       return fail("Cannot convert Map value to Json; use get_structured() instead");
  #|     }
  #|     if (v instanceof Set) {
  #|       return fail("Cannot convert Set value to Json; use get_structured() instead");
  #|     }
  #|     if (!Array.isArray(v)) {
  #|       let isPlain = false;
  #|       try {
  #|         isPlain = v.constructor === Object || Object.getPrototypeOf(v) === null;
  #|       } catch {}
  #|       if (!isPlain) {
  #|         const tag = getTag(v);
  #|         if (tag === "[object Date]" && typeof v.getTime === "function" && typeof v.toISOString === "function") {
  #|           const ms = v.getTime();
  #|           return Number.isFinite(ms) ? mkStr(v.toISOString()) : mkNull();
  #|         }
  #|         if (tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]") {
  #|           return fail(`Cannot convert binary value (${typeName(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`);
  #|         }
  #|         if (tag === "[object Map]") {
  #|           return fail("Cannot convert Map value to Json; use get_structured() instead");
  #|         }
  #|         if (tag === "[object Set]") {
  #|           return fail("Cannot convert Set value to Json; use get_structured() instead");
  #|         }
  #|         if (tag === "[object BigInt]") {
  #|           return fail("Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead");
  #|         }
  #|       }
  #|     }
  #|     if (visiting.has(v)) {
  #|       return fail("Cannot convert circular structure to Json");
  #|     }
  #|     visiting.add(v);
  #|     try {
  #|       if (!Array.isArray(v) && typeof v.toJSON === "function") {
  #|         const next = v.toJSON();
  #|         if (next !== v) return conv(next);
  #|       }
  #|       if (Array.isArray(v)) {
  #|         const a = arrNew();
  #|         for (let i = 0; i < v.length; i++) {
  #|           arrPush(a, conv(v[i]));
  #|           if (failed) return mkNull();
  #|         }
  #|         return arrDone(a);
  #|       }
  #|       const m = objNew();
  #|       const keys = Object.keys(v);
  #|       for (let i = 0; i < keys.length; i++) {
  #|         const k = keys[i];
  #|         const prop = v[k];
  #|         const pt = typeof prop;
  #|         if (prop !== undefined && pt !== "function" && pt !== "symbol") {
  #|           objSet(m, k, conv(prop));
  #|           if (failed) return mkNull();
  #|         }
  #|       }
  #|       return objDone(m);
  #|     } finally {
  #|       visiting.delete(v);
  #|     }
  #|   };
  #|   return conv(root);
  #| }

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
  match value {
    Null => @cf_sys.js_null()
    True => @cf_sys.js_from_bool(true)
    False => @cf_sys.js_from_bool(false)
    Number(n, ..) => @cf_sys.js_from_double(n)
    String(s) => @cf_sys.js_from_string(s)
    Array(arr) => {
      let out = @cf_sys.js_array_new()
      for item in arr {
        @cf_sys.js_array_push(out, json_to_js_val(item))
      }
      out
    }
    Object(map) => {
      let out = @cf_sys.js_object_new()
      for k, v in map {
        @cf_sys.js_object_set(out, k, json_to_js_val(v))
      }
      out
    }
  }
}

///|
/// Convert any native JS value directly into a MoonBit `Json` value.
pub fn js_val_to_json(value : @cf_sys.JsValue) -> Json {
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
/// Strictly convert a native JS value into a MoonBit `Json` value, raising
/// `HostError` on non-JSON structured-clone values (`ArrayBuffer`,
/// `ArrayBuffer.isView` / `TypedArray` / `Uint8Array`, `Map`, `Set`, `BigInt`)
/// or circular references. `Date` converts to an ISO-8601 string (or `null`
/// for invalid dates) and `NaN` / `Infinity` / `-Infinity` convert to `null`.
pub fn js_val_to_json_checked(value : @cf_sys.JsValue) -> Json raise HostError {
  let err_msg : Ref[String?] = { val: None, }
  let out = js_conv_to_json_checked(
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
    fn(msg) { err_msg.val = Some(msg) },
  )
  match err_msg.val {
    Some(msg) => raise HostError(msg)
    None => out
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
