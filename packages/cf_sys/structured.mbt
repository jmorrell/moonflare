///|
/// Lossless representation of V8 Structured Clone values for Durable Object
/// storage (`get_structured` / `put_structured`), WebSocket attachments,
/// Workflows, Queues, and Workers RPC.
#derive(Eq, Debug)
pub(all) enum StructuredValue {
  Null
  Bool(Bool)
  BigInt(BigInt)
  Number(Double)
  String(String)
  Bytes(Bytes)
  Date(Int64)
  Array(Array[StructuredValue])
  Object(Map[String, StructuredValue])
  Map(Array[(StructuredValue, StructuredValue)])
  Set(Array[StructuredValue])
}

///|
/// Convert a `Json` value into a `StructuredValue`.
pub fn StructuredValue::from_json(value : Json) -> StructuredValue {
  match value {
    Null => StructuredValue::Null
    True => StructuredValue::Bool(true)
    False => StructuredValue::Bool(false)
    Number(n, ..) => StructuredValue::Number(n)
    String(s) => StructuredValue::String(s)
    Array(arr) => {
      let out : Array[StructuredValue] = Array(capacity=arr.length())
      for item in arr {
        out.push(StructuredValue::from_json(item))
      }
      StructuredValue::Array(out)
    }
    Object(map) => {
      let out : Map[String, StructuredValue] = Map([])
      for k, v in map {
        out.set(k, StructuredValue::from_json(v))
      }
      StructuredValue::Object(out)
    }
  }
}

///|
extern "js" fn js_map_new() -> JsValue =
  #| () => new Map()

///|
extern "js" fn js_map_set(m : JsValue, k : JsValue, v : JsValue) -> Unit =
  #| (m, k, v) => { m.set(k, v); }

///|
extern "js" fn js_set_new() -> JsValue =
  #| () => new Set()

///|
extern "js" fn js_set_add(s : JsValue, v : JsValue) -> Unit =
  #| (s, v) => { s.add(v); }

///|
extern "js" fn js_conv_to_structured_value(
  root : JsValue,
  mk_null : () -> StructuredValue,
  mk_bool : (Bool) -> StructuredValue,
  mk_bigint : (String) -> StructuredValue,
  mk_num : (Double) -> StructuredValue,
  mk_str : (String) -> StructuredValue,
  mk_bytes : (Bytes) -> StructuredValue,
  mk_date : (Double) -> StructuredValue,
  arr_new : () -> Array[StructuredValue],
  arr_push : (Array[StructuredValue], StructuredValue) -> Unit,
  arr_done : (Array[StructuredValue]) -> StructuredValue,
  obj_new : () -> Map[String, StructuredValue],
  obj_set : (Map[String, StructuredValue], String, StructuredValue) -> Unit,
  obj_done : (Map[String, StructuredValue]) -> StructuredValue,
  map_new : () -> Array[(StructuredValue, StructuredValue)],
  map_push : (
    Array[(StructuredValue, StructuredValue)],
    StructuredValue,
    StructuredValue,
  ) -> Unit,
  map_done : (Array[(StructuredValue, StructuredValue)]) -> StructuredValue,
  set_done : (Array[StructuredValue]) -> StructuredValue,
  set_err : (String) -> Unit,
) -> StructuredValue =
  #| (root, mkNull, mkBool, mkBigInt, mkNum, mkStr, mkBytes, mkDate, arrNew, arrPush, arrDone, objNew, objSet, objDone, mapNew, mapPush, mapDone, setDone, setErr) => {
  #|   let failed = false;
  #|   const visiting = new Set();
  #|   const fail = (msg) => {
  #|     if (!failed) { failed = true; setErr(msg); }
  #|     return mkNull();
  #|   };
  #|   const getTag = (x) => {
  #|     try { return Object.prototype.toString.call(x); } catch { return ""; }
  #|   };
  #|   const conv = (v) => {
  #|     if (failed) return mkNull();
  #|     if (v === null || v === undefined) return mkNull();
  #|     const t = typeof v;
  #|     if (t === "boolean") return mkBool(v);
  #|     if (t === "number") return mkNum(v);
  #|     if (t === "string") return mkStr(v);
  #|     if (t === "bigint") return mkBigInt(v.toString());
  #|     if (t !== "object") return fail(`Unsupported JS type "${t}" for StructuredValue`);
  #|     if (v instanceof Uint8Array) return mkBytes(v.slice());
  #|     if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|       return mkBytes(new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice());
  #|     }
  #|     if (
  #|       (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|       (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer)
  #|     ) {
  #|       return mkBytes(new Uint8Array(v).slice());
  #|     }
  #|     if (v instanceof Date) {
  #|       const ms = v.getTime();
  #|       if (!Number.isFinite(ms)) return fail("Invalid Date cannot be converted to StructuredValue::Date");
  #|       return mkDate(ms);
  #|     }
  #|     let isMap = v instanceof Map;
  #|     let isSet = v instanceof Set;
  #|     if (!isMap && !isSet && !Array.isArray(v)) {
  #|       let isPlain = false;
  #|       try { isPlain = v.constructor === Object || Object.getPrototypeOf(v) === null; } catch {}
  #|       if (!isPlain) {
  #|         const tag = getTag(v);
  #|         if (tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]") {
  #|           return mkBytes(new Uint8Array(v).slice());
  #|         }
  #|         if (tag === "[object Date]" && typeof v.getTime === "function") {
  #|           const ms = v.getTime();
  #|           if (!Number.isFinite(ms)) return fail("Invalid Date cannot be converted to StructuredValue::Date");
  #|           return mkDate(ms);
  #|         }
  #|         if (tag === "[object Map]") isMap = true;
  #|         else if (tag === "[object Set]") isSet = true;
  #|       }
  #|     }
  #|     if (visiting.has(v)) return fail("Circular reference cannot be converted to StructuredValue");
  #|     visiting.add(v);
  #|     try {
  #|       if (isMap) {
  #|         const entries = mapNew();
  #|         for (const [k, val] of v.entries()) {
  #|           const ck = conv(k);
  #|           if (failed) return mkNull();
  #|           const cv = conv(val);
  #|           if (failed) return mkNull();
  #|           mapPush(entries, ck, cv);
  #|         }
  #|         return mapDone(entries);
  #|       }
  #|       if (isSet) {
  #|         const items = arrNew();
  #|         for (const item of v.values()) {
  #|           arrPush(items, conv(item));
  #|           if (failed) return mkNull();
  #|         }
  #|         return setDone(items);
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
  #|         objSet(m, k, conv(v[k]));
  #|         if (failed) return mkNull();
  #|       }
  #|       return objDone(m);
  #|     } finally {
  #|       visiting.delete(v);
  #|     }
  #|   };
  #|   return conv(root);
  #| }

///|
fn structured_value_to_js(value : StructuredValue) -> JsValue raise CfError {
  match value {
    Null => js_null()
    Bool(b) => js_from_bool(b)
    BigInt(n) => js_bigint_from_string(n.to_string())
    Number(d) => js_from_double(d)
    String(s) => js_from_string(s)
    Bytes(b) => js_from_bytes(b)
    Date(ms) => {
      if ms < -8_640_000_000_000_000L || ms > 8_640_000_000_000_000L {
        raise CfError::from_message("Out-of-range Date timestamp: \{ms}")
      }
      JsDate::from_epoch_ms(ms.to_double()).as_js_value()
    }
    Array(items) => {
      let out = js_array_new()
      for item in items {
        js_array_push(out, structured_value_to_js(item))
      }
      out
    }
    Object(map) => {
      let out = js_object_new()
      for k, v in map {
        js_object_set(out, k, structured_value_to_js(v))
      }
      out
    }
    Map(entries) => {
      let out = js_map_new()
      for pair in entries {
        js_map_set(
          out,
          structured_value_to_js(pair.0),
          structured_value_to_js(pair.1),
        )
      }
      out
    }
    Set(items) => {
      let out = js_set_new()
      for item in items {
        js_set_add(out, structured_value_to_js(item))
      }
      out
    }
  }
}

///|
/// Convert a `StructuredValue` losslessly into a native V8 `JsValue`.
pub fn StructuredValue::to_js_value(
  self : StructuredValue,
) -> JsValue raise CfError {
  structured_value_to_js(self)
}

///|
/// Decode a native V8 `JsValue` losslessly into a `StructuredValue`.
pub fn StructuredValue::from_js_value(
  value : JsValue,
) -> StructuredValue raise CfError {
  let err_msg : Ref[String?] = { val: None }
  let out = js_conv_to_structured_value(
    value,
    fn() { StructuredValue::Null },
    fn(b) { StructuredValue::Bool(b) },
    fn(s) {
      let bi = @string.parse_bigint(s) catch {
        _ => {
          err_msg.val = Some("Invalid BigInt value: \{s}")
          return StructuredValue::Null
        }
      }
      StructuredValue::BigInt(bi)
    },
    fn(d) { StructuredValue::Number(d) },
    fn(s) { StructuredValue::String(s) },
    fn(b) { StructuredValue::Bytes(b) },
    fn(ms) { StructuredValue::Date(ms.to_int64()) },
    fn() { [] },
    fn(a, v) { a.push(v) },
    fn(a) { StructuredValue::Array(a) },
    fn() { Map([]) },
    fn(m, k, v) { m.set(k, v) },
    fn(m) { StructuredValue::Object(m) },
    fn() { [] },
    fn(a, k, v) { a.push((k, v)) },
    fn(a) { StructuredValue::Map(a) },
    fn(a) { StructuredValue::Set(a) },
    fn(msg) { err_msg.val = Some(msg) },
  )
  match err_msg.val {
    Some(msg) => raise CfError::from_message(msg)
    None => out
  }
}

///|
/// Look up a field on a `StructuredValue::Object` by key.
pub fn StructuredValue::get(
  self : StructuredValue,
  key : String,
) -> StructuredValue? {
  match self {
    Object(map) => map.get(key)
    _ => None
  }
}

///|
/// Extract a `String` if this value is `StructuredValue::String`.
pub fn StructuredValue::as_string(self : StructuredValue) -> String? {
  match self {
    String(s) => Some(s)
    _ => None
  }
}

///|
/// Extract a `Double` if this value is `StructuredValue::Number`.
pub fn StructuredValue::as_number(self : StructuredValue) -> Double? {
  match self {
    Number(n) => Some(n)
    _ => None
  }
}

///|
/// Extract a `Bool` if this value is `StructuredValue::Bool`.
pub fn StructuredValue::as_bool(self : StructuredValue) -> Bool? {
  match self {
    Bool(b) => Some(b)
    _ => None
  }
}

///|
/// Extract `Bytes` if this value is `StructuredValue::Bytes`.
pub fn StructuredValue::as_bytes(self : StructuredValue) -> Bytes? {
  match self {
    Bytes(b) => Some(b)
    _ => None
  }
}

///|
/// Extract the element array if this value is `StructuredValue::Array`.
pub fn StructuredValue::as_array(
  self : StructuredValue,
) -> Array[StructuredValue]? {
  match self {
    Array(arr) => Some(arr)
    _ => None
  }
}

///|
/// Extract the field map if this value is `StructuredValue::Object`.
pub fn StructuredValue::as_object(
  self : StructuredValue,
) -> Map[String, StructuredValue]? {
  match self {
    Object(map) => Some(map)
    _ => None
  }
}

///|
/// Look up a `String` field on a `StructuredValue::Object`.
pub fn StructuredValue::get_string(
  self : StructuredValue,
  key : String,
) -> String? {
  match self.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
/// Look up a `Double` field on a `StructuredValue::Object`.
pub fn StructuredValue::get_number(
  self : StructuredValue,
  key : String,
) -> Double? {
  match self.get(key) {
    Some(Number(n)) => Some(n)
    _ => None
  }
}

///|
/// Look up an `Int64` field on a `StructuredValue::Object`.
/// Accepts `BigInt` (within signed 64-bit range), `Date` (epoch ms), or an
/// exact safe-integer `Number` (`±(2^53 - 1)`).
pub fn StructuredValue::get_int64(
  self : StructuredValue,
  key : String,
) -> Int64? {
  match self.get(key) {
    Some(BigInt(n)) => parse_int64(n.to_string())
    Some(Date(ms)) => Some(ms)
    Some(Number(d)) =>
      if is_safe_exact_int(d) {
        Some(d.to_int64())
      } else {
        None
      }
    _ => None
  }
}

///|
/// Look up a `Bool` field on a `StructuredValue::Object`.
pub fn StructuredValue::get_bool(self : StructuredValue, key : String) -> Bool? {
  match self.get(key) {
    Some(Bool(b)) => Some(b)
    _ => None
  }
}

///|
/// Look up a `Date` epoch-millisecond timestamp on a `StructuredValue::Object`.
pub fn StructuredValue::get_date(
  self : StructuredValue,
  key : String,
) -> Int64? {
  match self.get(key) {
    Some(Date(ms)) => Some(ms)
    _ => None
  }
}

///|
/// Look up a `Bytes` field on a `StructuredValue::Object`.
pub fn StructuredValue::get_bytes(
  self : StructuredValue,
  key : String,
) -> Bytes? {
  match self.get(key) {
    Some(Bytes(b)) => Some(b)
    _ => None
  }
}

///|
/// Project a `StructuredValue` into a `Json` value:
/// - `Null` -> `Json::null()`
/// - `Bool(b)` -> `Json::boolean(b)`
/// - `BigInt(n)` -> decimal `Json::string`
/// - `Number(d)` -> `Json::number(d)` when finite, otherwise `Json::null()`
/// - `String(s)` -> `Json::string(s)`
/// - `Bytes(b)` -> `Json::array` of byte integers (`0..255`)
/// - `Date(ms)` -> ISO-8601 `Json::string`
/// - `Array(items)` / `Set(items)` -> `Json::array`
/// - `Object(map)` -> `Json::object`
/// - `Map(entries)` -> `Json::array` of `[key, value]` pairs
pub fn StructuredValue::to_json(self : StructuredValue) -> @json.Json {
  match self {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    BigInt(n) => Json::string(n.to_string())
    Number(d) =>
      if d.is_nan() || d.is_inf() {
        Json::null()
      } else {
        Json::number(d)
      }
    String(s) => Json::string(s)
    Bytes(b) => {
      let arr : Array[Json] = Array(capacity=b.length())
      for i = 0; i < b.length(); i = i + 1 {
        arr.push(Json::number(b[i].to_int().to_double()))
      }
      Json::array(arr)
    }
    Date(ms) => Json::string(JsDate::from_epoch_ms(ms.to_double()).to_iso_string())
    Array(items) | Set(items) => {
      let arr : Array[Json] = Array(capacity=items.length())
      for item in items {
        arr.push(item.to_json())
      }
      Json::array(arr)
    }
    Object(map) => {
      let obj : Map[String, Json] = Map([])
      for k, v in map {
        obj.set(k, v.to_json())
      }
      Json::object(obj)
    }
    Map(entries) => {
      let arr : Array[Json] = Array(capacity=entries.length())
      for pair in entries {
        arr.push(Json::array([pair.0.to_json(), pair.1.to_json()]))
      }
      Json::array(arr)
    }
  }
}
