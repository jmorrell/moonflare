///|
/// Rich error raised by `cf_sys` and Moonflare host/runtime calls, preserving
/// Cloudflare / V8 JS error metadata (`name`, `stack`, `retryable`,
/// `overloaded`, `cause`, and the original `raw` JS value when caught from JS).
pub(all) suberror CfError {
  CfError(
    String,
    name~ : String?,
    stack~ : String?,
    retryable~ : Bool,
    overloaded~ : Bool,
    cause~ : String?,
    raw~ : JsValue?,
  )
}

///|
/// Construct a `CfError` with a message and optional JS error metadata.
pub fn CfError::new(
  message : String,
  name? : String,
  stack? : String,
  retryable~ : Bool = false,
  overloaded~ : Bool = false,
  cause? : String,
  raw? : JsValue,
) -> CfError {
  CfError(message, name~, stack~, retryable~, overloaded~, cause~, raw~)
}

///|
/// Construct a plain `CfError` from a message string.
pub fn CfError::from_message(message : String) -> CfError {
  CfError(
    message,
    name=None,
    stack=None,
    retryable=false,
    overloaded=false,
    cause=None,
    raw=None,
  )
}

///|
extern "js" fn js_extract_cf_error(
  e : JsValue,
  mk : (String, String?, String?, Bool, Bool, String?, JsValue?) -> CfError,
  some_str : (String) -> String?,
  none_str : () -> String?,
  some_js : (JsValue) -> JsValue?,
  none_js : () -> JsValue?,
) -> CfError =
  #| (e, mk, someStr, noneStr, someJs, noneJs) => {
  #|   if (e === null || e === undefined) {
  #|     return mk(String(e), noneStr(), noneStr(), false, false, noneStr(), noneJs());
  #|   }
  #|   if (typeof e === "string") {
  #|     return mk(e, noneStr(), noneStr(), false, false, noneStr(), noneJs());
  #|   }
  #|   const isObj = typeof e === "object" || typeof e === "function";
  #|   let message;
  #|   if (isObj) {
  #|     if (typeof e.message === "string" && e.message.length > 0) {
  #|       message = e.message;
  #|     } else if (e.message !== undefined && e.message !== null && String(e.message).length > 0) {
  #|       message = String(e.message);
  #|     } else {
  #|       message = String(e);
  #|     }
  #|   } else {
  #|     message = String(e);
  #|   }
  #|   const name = isObj && typeof e.name === "string" && e.name.length > 0
  #|     ? someStr(e.name)
  #|     : noneStr();
  #|   const stack = isObj && typeof e.stack === "string" && e.stack.length > 0
  #|     ? someStr(e.stack)
  #|     : noneStr();
  #|   const retryable = Boolean(isObj && e.retryable);
  #|   const overloaded = Boolean(isObj && e.overloaded);
  #|   let cause = noneStr();
  #|   if (isObj && e.cause !== undefined && e.cause !== null) {
  #|     const c = e.cause;
  #|     if (typeof c === "string") {
  #|       cause = someStr(c);
  #|     } else if (typeof c === "object" && c.message !== undefined && c.message !== null && String(c.message).length > 0) {
  #|       cause = someStr(String(c.message));
  #|     } else if (typeof c === "object") {
  #|       try { cause = someStr(JSON.stringify(c)); }
  #|       catch { cause = someStr(String(c)); }
  #|     } else {
  #|       cause = someStr(String(c));
  #|     }
  #|   }
  #|   return mk(message, name, stack, retryable, overloaded, cause, someJs(e));
  #| }

///|
extern "js" fn js_cf_error_to_js(
  message : String,
  name : JsValue,
  stack : JsValue,
  retryable : Bool,
  overloaded : Bool,
  cause : JsValue,
  raw : JsValue,
) -> JsValue =
  #| (message, name, stack, retryable, overloaded, cause, raw) => {
  #|   if (raw !== undefined && raw !== null && raw instanceof Error) {
  #|     return raw;
  #|   }
  #|   const err = cause !== undefined ? new Error(message, { cause }) : new Error(message);
  #|   if (name !== undefined) err.name = name;
  #|   if (stack !== undefined) err.stack = stack;
  #|   if (retryable) err.retryable = true;
  #|   if (overloaded) err.overloaded = true;
  #|   return err;
  #| }

///|
/// Construct a `CfError` from a caught JavaScript exception or rejected Promise
/// value, preserving `.name`, `.stack`, `.retryable`, `.overloaded`, `.cause`,
/// and the original JS error object (`raw`).
pub fn CfError::from_js(value : JsValue) -> CfError {
  js_extract_cf_error(
    value,
    fn(msg, name, stack, retryable, overloaded, cause, raw) {
      CfError(msg, name~, stack~, retryable~, overloaded~, cause~, raw~)
    },
    fn(s) { Some(s) },
    fn() { None },
    fn(v) { Some(v) },
    fn() { None },
  )
}

///|
/// Convert this `CfError` back into a native JavaScript `Error` value,
/// returning the original JS `Error` instance untouched when `raw` holds one
/// or reconstructing an `Error` with `.name`, `.stack`, `.retryable`,
/// `.overloaded`, and `.cause` preserved.
pub fn CfError::to_js_error(self : CfError) -> JsValue {
  match self {
    CfError(msg, name~, stack~, retryable~, overloaded~, cause~, raw~) =>
      js_cf_error_to_js(
        msg,
        string_opt_to_js(name),
        string_opt_to_js(stack),
        retryable,
        overloaded,
        string_opt_to_js(cause),
        js_opt_to_js(raw),
      )
  }
}

///|
/// Return the underlying error message.
pub fn CfError::message(self : CfError) -> String {
  match self {
    CfError(msg, ..) => msg
  }
}

///|
/// Return the JS error name (e.g. `"TypeError"`, `"RangeError"`), if present.
pub fn CfError::name(self : CfError) -> String? {
  match self {
    CfError(_, name~, ..) => name
  }
}

///|
/// Return the JS stack trace, if present.
pub fn CfError::stack(self : CfError) -> String? {
  match self {
    CfError(_, stack~, ..) => stack
  }
}

///|
/// Return whether Cloudflare marked this error as retryable (`err.retryable === true`).
pub fn CfError::is_retryable(self : CfError) -> Bool {
  match self {
    CfError(_, retryable~, ..) => retryable
  }
}

///|
/// Return whether Cloudflare marked this error as overloaded (`err.overloaded === true`).
pub fn CfError::is_overloaded(self : CfError) -> Bool {
  match self {
    CfError(_, overloaded~, ..) => overloaded
  }
}

///|
/// Return the stringified JS `error.cause`, if present.
pub fn CfError::cause(self : CfError) -> String? {
  match self {
    CfError(_, cause~, ..) => cause
  }
}

///|
/// Return the original caught JS error value, if this error originated from JS.
pub fn CfError::raw(self : CfError) -> JsValue? {
  match self {
    CfError(_, raw~, ..) => raw
  }
}

///|
/// Return the error message as a `String`.
pub fn CfError::to_string(self : CfError) -> String {
  self.message()
}

///|
pub impl Show for CfError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub impl Debug for CfError with fn to_repr(self) {
  match self {
    CfError(msg, name~, stack~, retryable~, overloaded~, cause~, ..) =>
      Repr::ctor("CfError", [
        (None, Repr(msg)),
        (Some("name"), Repr(name)),
        (Some("stack"), Repr(stack)),
        (Some("retryable"), Repr(retryable)),
        (Some("overloaded"), Repr(overloaded)),
        (Some("cause"), Repr(cause)),
      ])
  }
}

///|
/// Opaque JavaScript value handle (`any` on V8).
#external
pub type JsValue

///|
/// Opaque JavaScript `Promise` handle.
#external
pub type JsPromise

///|
/// Opaque handle to a native JavaScript `Date` instance.
#external
pub type JsDate

///|
/// Opaque handle to a Cloudflare Workers `RpcTarget` (`cloudflare:workers`).
#external
pub type RpcTarget

///|
/// Opaque handle to a Cloudflare Workers `RpcStub` (`cloudflare:workers`).
///
/// Supports constructing (`RpcStub::new`), duplicating (`dup`), calling remote
/// methods (`call`), and disposing (`dispose`).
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
pub extern "js" fn js_undefined() -> JsValue =
  #| () => undefined

///|
pub extern "js" fn js_null() -> JsValue =
  #| () => null

///|
pub extern "js" fn js_is_nullish(v : JsValue) -> Bool =
  #| (v) => v === null || v === undefined

///|
pub extern "js" fn js_is_undefined(v : JsValue) -> Bool =
  #| (v) => v === undefined

///|
pub extern "js" fn js_as_string(v : JsValue) -> String =
  #| (v) => v === null || v === undefined ? "" : String(v)

///|
pub extern "js" fn js_as_bool(v : JsValue) -> Bool =
  #| (v) => Boolean(v)

///|
pub extern "js" fn js_as_double(v : JsValue) -> Double =
  #| (v) => Number(v)

///|
pub extern "js" fn js_as_int(v : JsValue) -> Int32 =
  #| (v) => Number(v) | 0

///|
pub extern "js" fn js_from_string(s : String) -> JsValue =
  #| (s) => s

///|
pub extern "js" fn js_from_bool(b : Bool) -> JsValue =
  #| (b) => b

///|
pub extern "js" fn js_from_int(i : Int32) -> JsValue =
  #| (i) => i

///|
pub extern "js" fn js_from_double(d : Double) -> JsValue =
  #| (d) => d

///|
extern "js" fn js_bigint_from_string(s : String) -> JsValue =
  #| (s) => BigInt(s)

///|
extern "js" fn js_int64_to_string_try(
  v : JsValue,
  set_err : (String) -> Unit,
) -> String =
  #| (v, setErr) => {
  #|   if (typeof v === "bigint") {
  #|     if (v < -9223372036854775808n || v > 9223372036854775807n) {
  #|       setErr(`[cf_sys] bigint out of Int64 range: ${v.toString()}`);
  #|       return "0";
  #|     }
  #|     return v.toString();
  #|   }
  #|   if (typeof v === "number") {
  #|     if (!Number.isFinite(v) || !Number.isInteger(v)) {
  #|       setErr(`[cf_sys] expected integer number or bigint for Int64, got ${v}`);
  #|       return "0";
  #|     }
  #|     const b = BigInt(v);
  #|     if (b < -9223372036854775808n || b > 9223372036854775807n) {
  #|       setErr(`[cf_sys] number out of Int64 range: ${v}`);
  #|       return "0";
  #|     }
  #|     return b.toString();
  #|   }
  #|   setErr(`[cf_sys] expected number or bigint for Int64, got ${typeof v}`);
  #|   return "0";
  #| }

///|
fn js_int64_to_string(v : JsValue) -> String raise CfError {
  let err_msg : Ref[String?] = { val: None, }
  let res = js_int64_to_string_try(v, fn(msg) { err_msg.val = Some(msg) })
  match err_msg.val {
    Some(msg) => raise CfError::from_message(msg)
    None => res
  }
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
    err => raise CfError::from_message("cf_sys Int64 decode error: \{err}")
  }
}

///|
extern "js" fn js_date_from_js_try(
  v : JsValue,
  set_err : (String) -> Unit,
) -> JsDate =
  #| (v, setErr) => {
  #|   if (!(v instanceof Date)) {
  #|     setErr("[cf_sys] expected Date instance for JsDate");
  #|     return new Date(NaN);
  #|   }
  #|   return v;
  #| }

///|
extern "js" fn js_date_as_value(d : JsDate) -> JsValue =
  #| (d) => d

///|
extern "js" fn js_date_from_epoch_ms(ms : Double) -> JsDate =
  #| (ms) => new Date(ms)

///|
extern "js" fn js_date_epoch_ms(d : JsDate) -> Double =
  #| (d) => d.getTime()

///|
extern "js" fn js_date_to_iso_string(d : JsDate) -> String =
  #| (d) => Number.isNaN(d.getTime()) ? "Invalid Date" : d.toISOString()

///|
pub fn JsDate::from_js_value(v : JsValue) -> JsDate raise CfError {
  let err_msg : Ref[String?] = { val: None, }
  let res = js_date_from_js_try(v, fn(msg) { err_msg.val = Some(msg) })
  match err_msg.val {
    Some(msg) => raise CfError::from_message(msg)
    None => res
  }
}

///|
pub fn JsDate::as_js_value(self : JsDate) -> JsValue {
  js_date_as_value(self)
}

///|
pub fn JsDate::from_epoch_ms(ms : Double) -> JsDate {
  js_date_from_epoch_ms(ms)
}

///|
pub fn JsDate::epoch_ms(self : JsDate) -> Double {
  js_date_epoch_ms(self)
}

///|
pub fn JsDate::to_iso_string(self : JsDate) -> String {
  js_date_to_iso_string(self)
}

///|
extern "js" fn js_is_double_array_source(v : JsValue) -> Bool =
  #| (v) => Array.isArray(v) || v instanceof Float32Array || v instanceof Float64Array

///|
extern "js" fn js_object_keys(v : JsValue) -> JsValue =
  #| (v) => v !== null && v !== undefined && (typeof v === "object" || typeof v === "function") ? Object.keys(v) : []

///|
/// Convert MoonBit `Bytes` to a native JavaScript `Uint8Array`.
pub extern "js" fn js_from_bytes(b : Bytes) -> JsValue =
  #| (b) => (b instanceof Uint8Array ? b : new Uint8Array(b))

///|
extern "js" fn js_bytes_try(v : JsValue, set_err : (String) -> Unit) -> Bytes =
  #| (v, setErr) => {
  #|   if (v instanceof Uint8Array) return v;
  #|   if (v instanceof ArrayBuffer) return new Uint8Array(v);
  #|   if (ArrayBuffer.isView(v)) {
  #|     return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
  #|   }
  #|   setErr("[cf_sys] value is not binary (expected Uint8Array, ArrayBuffer, or ArrayBufferView)");
  #|   return new Uint8Array(0);
  #| }

///|
/// Convert a native binary JS value (`Uint8Array`, `ArrayBuffer`, or any
/// `ArrayBufferView`) into MoonBit `Bytes`.
pub fn js_as_bytes(v : JsValue) -> Bytes raise CfError {
  let err_msg : Ref[String?] = { val: None, }
  let res = js_bytes_try(v, fn(msg) { err_msg.val = Some(msg) })
  match err_msg.val {
    Some(msg) => raise CfError::from_message(msg)
    None => res
  }
}

///|
extern "js" fn js_bytes_to_stream(b : Bytes) -> ReadableStream =
  #| (b) => {
  #|   const bytes = b instanceof Uint8Array ? b.slice() : new Uint8Array(b);
  #|   if (typeof FixedLengthStream === "function") {
  #|     const fls = new FixedLengthStream(bytes.byteLength);
  #|     const writer = fls.writable.getWriter();
  #|     if (bytes.byteLength > 0) writer.write(bytes).catch(() => {});
  #|     writer.close().catch(() => {});
  #|     return fls.readable;
  #|   }
  #|   return new ReadableStream({
  #|     start(controller) {
  #|       if (bytes.length > 0) controller.enqueue(bytes);
  #|       controller.close();
  #|     },
  #|   });
  #| }

///|
/// Create a single-chunk Web `ReadableStream` from MoonBit `Bytes`.
pub fn ReadableStream::from_bytes(b : Bytes) -> ReadableStream {
  js_bytes_to_stream(b)
}

///|
pub extern "js" fn js_array_new() -> JsValue =
  #| () => []

///|
pub extern "js" fn js_array_push(arr : JsValue, v : JsValue) -> Unit =
  #| (arr, v) => {
  #|   arr.push(v)
  #| }

///|
pub extern "js" fn js_array_length(arr : JsValue) -> Int32 =
  #| (arr) => arr && typeof arr.length === "number" ? arr.length : 0

///|
pub extern "js" fn js_array_get(arr : JsValue, index : Int32) -> JsValue =
  #| (arr, index) => arr[index]

///|
pub extern "js" fn js_object_new() -> JsValue =
  #| () => ({})

///|
pub extern "js" fn js_object_set(
  obj : JsValue,
  key : String,
  value : JsValue,
) -> Unit =
  #| (obj, key, value) => {
  #|   if (obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function")) {
  #|     if (key === "__proto__") {
  #|       Object.defineProperty(obj, key, { value, enumerable: true, writable: true, configurable: true });
  #|     } else {
  #|       obj[key] = value;
  #|     }
  #|   }
  #| }

///|
pub extern "js" fn js_object_get(obj : JsValue, key : String) -> JsValue =
  #| (obj, key) => obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function") ? obj[key] : undefined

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
    raise CfError::from_message(
      "[cf_sys] expected Array, Float32Array, or Float64Array",
    )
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
extern "js" fn js_env_ok(env : JsValue) -> Bool =
  #| (e) => Boolean(e && e.ok)

///|
extern "js" fn js_env_value(env : JsValue) -> JsValue =
  #| (e) => e.value

///|
extern "js" fn js_env_error_raw(env : JsValue) -> JsValue =
  #| (e) => e && e.error !== undefined && e.error !== null ? e.error : undefined

///|
fn unwrap_sync_envelope(envelope : JsValue) -> JsValue raise CfError {
  if !js_env_ok(envelope) {
    let raw = js_env_error_raw(envelope)
    if js_is_nullish(raw) {
      raise CfError::from_message("cf_sys host call failed")
    } else {
      raise CfError::from_js(raw)
    }
  }
  js_env_value(envelope)
}

///|
fn unwrap_ffi_result(v : JsValue) -> JsValue raise CfError {
  unwrap_sync_envelope(v)
}

///|
extern "js" fn js_env_binding_try(
  env : JsValue,
  name : String,
  set_err : (String) -> Unit,
) -> JsValue =
  #| (env, name, setErr) => {
  #|   if (!env || typeof env !== "object" || env[name] === undefined || env[name] === null) {
  #|     setErr(`[cf_sys] Missing env binding "${name}"`);
  #|     return undefined;
  #|   }
  #|   return env[name];
  #| }

///|
extern "js" fn js_conv_to_json_walker(
  root : JsValue,
  mode : Int32,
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
  #| (root, mode, mkNull, mkBool, mkNum, mkStr, arrNew, arrPush, arrDone, objNew, objSet, objDone, setErr) => {
  #|   // mode: 0 = lossy (never fails), 1 = json-safe (rejects circular/BigInt), 2 = strict (rejects binary/Map/Set/BigInt/circular)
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
  #|       if (mode === 0) return mkNum(Number(v));
  #|       return fail("Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead");
  #|     }
  #|     if (t !== "object") return mkNull();
  #|     if (mode === 2 && typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|       return fail(`Cannot convert binary value (${typeName(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`);
  #|     }
  #|     if (v instanceof Date) {
  #|       const ms = v.getTime();
  #|       return Number.isFinite(ms) ? mkStr(v.toISOString()) : mkNull();
  #|     }
  #|     if (mode === 2) {
  #|       if (
  #|         (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|         (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer)
  #|       ) {
  #|         return fail(`Cannot convert binary value (${typeName(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`);
  #|       }
  #|       if (v instanceof Map) {
  #|         return fail("Cannot convert Map value to Json; use get_structured() instead");
  #|       }
  #|       if (v instanceof Set) {
  #|         return fail("Cannot convert Set value to Json; use get_structured() instead");
  #|       }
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
  #|         if (mode === 2) {
  #|           if (tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]") {
  #|             return fail(`Cannot convert binary value (${typeName(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`);
  #|           }
  #|           if (tag === "[object Map]") {
  #|             return fail("Cannot convert Map value to Json; use get_structured() instead");
  #|           }
  #|           if (tag === "[object Set]") {
  #|             return fail("Cannot convert Set value to Json; use get_structured() instead");
  #|           }
  #|           if (tag === "[object BigInt]") {
  #|             return fail("Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead");
  #|           }
  #|         }
  #|       }
  #|     }
  #|     if (visiting.has(v)) {
  #|       return mode === 0 ? mkNull() : fail("Cannot convert circular structure to Json");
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
/// Convert a MoonBit `Json` value directly into a native JS value without
/// stringifying/re-parsing, safely defining `"__proto__"` as an own data property.
pub fn json_to_js_value(value : Json) -> JsValue {
  match value {
    Null => js_null()
    True => js_from_bool(true)
    False => js_from_bool(false)
    Number(n, ..) => js_from_double(n)
    String(s) => js_from_string(s)
    Array(arr) => {
      let out = js_array_new()
      for item in arr {
        js_array_push(out, json_to_js_value(item))
      }
      out
    }
    Object(map) => {
      let out = js_object_new()
      for k, v in map {
        js_object_set(out, k, json_to_js_value(v))
      }
      out
    }
  }
}

///|
#warnings("-24")
pub fn json_to_js(j : Json) -> JsValue raise CfError {
  json_to_js_value(j)
}

///|
fn js_to_json_with_mode(v : JsValue, mode : Int32) -> (Json, String?) {
  let err_msg : Ref[String?] = { val: None, }
  let out = js_conv_to_json_walker(
    v,
    mode,
    fn() { Json::null() },
    fn(b) { Json::boolean(b) },
    fn(n) { Json::number(n) },
    fn(s) { Json::string(s) },
    fn() { [] },
    fn(a, item) { a.push(item) },
    fn(a) { Json::array(a) },
    fn() { Map([]) },
    fn(m, k, item) { m.set(k, item) },
    fn(m) { Json::object(m) },
    fn(msg) { err_msg.val = Some(msg) },
  )
  (out, err_msg.val)
}

///|
/// Convert any native JS value directly into a MoonBit `Json` value lossily.
pub fn js_to_json_lossy(v : JsValue) -> Json {
  js_to_json_with_mode(v, 0).0
}

///|
/// Convert a native JS value into a MoonBit `Json` value, raising `CfError` on
/// circular references or `BigInt` values.
pub fn js_to_json(v : JsValue) -> Json raise CfError {
  let (out, err) = js_to_json_with_mode(v, 1)
  match err {
    Some(msg) => raise CfError::from_message(msg)
    None => out
  }
}

///|
/// Strictly convert a native JS value into a MoonBit `Json` value, raising
/// `CfError` on non-JSON structured-clone values (`ArrayBuffer`,
/// `ArrayBuffer.isView` / `TypedArray` / `Uint8Array`, `Map`, `Set`, `BigInt`)
/// or circular references.
pub fn js_to_json_checked(v : JsValue) -> Json raise CfError {
  let (out, err) = js_to_json_with_mode(v, 2)
  match err {
    Some(msg) => raise CfError::from_message(msg)
    None => out
  }
}

///|
async fn[T, E : Error] cf_sys_suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
extern "js" fn js_make_reject_slot() -> JsValue =
  #| () => ({ reject: null })

///|
let async_reject_slot : JsValue = js_make_reject_slot()

///|
extern "js" fn js_with_reject_slot(
  slot : JsValue,
  on_reject : (JsValue) -> Unit,
  run : () -> Unit,
) -> Unit =
  #| (slot, onReject, run) => {
  #|   const prev = slot.reject;
  #|   slot.reject = onReject;
  #|   try {
  #|     run();
  #|   } catch (e) {
  #|     onReject(e);
  #|   } finally {
  #|     slot.reject = prev;
  #|   }
  #| }

///|
/// Execute `run` inside a JS Promise reject scope so any raw JS exception
/// thrown synchronously or after an `await` inside a `.then` continuation
/// rejects via `on_reject` instead of hanging the outer Promise.
pub fn run_with_reject_scope(
  on_reject : (JsValue) -> Unit,
  run : () -> Unit,
) -> Unit {
  js_with_reject_slot(async_reject_slot, on_reject, run)
}

///|
extern "js" fn js_promise_then_slot(
  slot : JsValue,
  p : JsValue,
  on_ok : (JsValue) -> Unit,
  on_err : (JsValue) -> Unit,
) -> Unit =
  #| (slot, p, onOk, onErr) => {
  #|   const outerReject = slot.reject;
  #|   const invoke = (fn, arg) => {
  #|     const prev = slot.reject;
  #|     slot.reject = outerReject;
  #|     try {
  #|       fn(arg);
  #|     } catch (e) {
  #|       if (outerReject) {
  #|         outerReject(e);
  #|       } else {
  #|         throw e;
  #|       }
  #|     } finally {
  #|       slot.reject = prev;
  #|     }
  #|   };
  #|   Promise.resolve(p).then(
  #|     (v) => invoke(onOk, v),
  #|     (e) => invoke(onErr, e),
  #|   );
  #| }

///|
extern "js" fn js_error_message(e : JsValue) -> String =
  #| (e) => e && e.message ? String(e.message) : String(e)

///|
extern "js" fn js_promise_as_value(p : JsPromise) -> JsValue =
  #| (p) => p

///|
pub fn JsPromise::from_js_value(v : JsValue) -> JsPromise {
  js_cast_promise(v)
}

///|
pub fn JsPromise::as_js_value(self : JsPromise) -> JsValue {
  js_promise_as_value(self)
}

///|
/// Attach `.then` handlers to any JS Promise / thenable while preserving the
/// enclosing `run_with_reject_scope` so raw JS throws inside continuations
/// reject the outer Promise cleanly instead of hanging.
pub fn promise_then_raw(
  p : JsValue,
  on_ok : (JsValue) -> Unit,
  on_err : (JsValue) -> Unit,
) -> Unit {
  js_promise_then_slot(async_reject_slot, p, on_ok, on_err)
}

///|
/// Await an opaque `JsPromise` directly on V8 via MoonBit's CPS `%async.suspend`.
pub async fn await_promise(p : JsPromise) -> JsValue raise CfError {
  cf_sys_suspend(fn(on_ok, on_err) {
    promise_then_raw(js_promise_as_value(p), on_ok, fn(e) {
      on_err(CfError::from_js(e))
    })
  })
}

///|
pub impl EnvLike for JsValue with fn get_binding_js(self, name) {
  let err_msg : Ref[String?] = { val: None, }
  let res = js_env_binding_try(self, name, fn(msg) { err_msg.val = Some(msg) })
  match err_msg.val {
    Some(msg) => raise CfError::from_message(msg)
    None => res
  }
}

///|
extern "js" fn js_cf_workers_export(name : String) -> JsValue =
  #| (name) => {
  #|   const mod = globalThis && globalThis.__mf_cf_workers;
  #|   if (!mod || mod[name] === undefined || mod[name] === null) {
  #|     return { ok: false, error: `[cf_sys] cloudflare:workers export "${name}" is not available` };
  #|   }
  #|   return { ok: true, value: mod[name] };
  #| }

///|
fn cf_workers_export(name : String) -> JsValue raise CfError {
  unwrap_sync_envelope(js_cf_workers_export(name))
}

///|
extern "js" fn js_global_get_try(name : String) -> JsValue =
  #| (name) => {
  #|   try {
  #|     const value = globalThis ? globalThis[name] : undefined;
  #|     if (value === undefined || value === null) {
  #|       return { ok: false, error: `[cf_sys] global "${name}" is not available` };
  #|     }
  #|     return { ok: true, value };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
fn cf_global_get(name : String) -> JsValue raise CfError {
  unwrap_sync_envelope(js_global_get_try(name))
}

///|
fn cf_sys_run_async(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
extern "js" fn js_cast_promise(v : JsValue) -> JsPromise =
  #| (v) => v

///|
extern "js" fn js_wait_until_promise(p : JsPromise) -> JsValue =
  #| (p) => {
  #|   try {
  #|     const mod = globalThis && globalThis.__mf_cf_workers;
  #|     if (!mod || typeof mod.waitUntil !== "function") {
  #|       return { ok: false, error: '[cf_sys] cloudflare:workers export "waitUntil" is not available' };
  #|     }
  #|     mod.waitUntil(Promise.resolve(p));
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_wait_until_task(
  starter : (() -> Unit, (JsValue) -> Unit) -> Unit,
) -> JsValue =
  #| (starter) => {
  #|   try {
  #|     const mod = globalThis && globalThis.__mf_cf_workers;
  #|     if (!mod || typeof mod.waitUntil !== "function") {
  #|       return { ok: false, error: '[cf_sys] cloudflare:workers export "waitUntil" is not available' };
  #|     }
  #|     const p = new Promise((resolve, reject) => starter(
  #|       () => resolve(undefined),
  #|       (e) => reject(e instanceof Error ? e : new Error(String(e))),
  #|     ));
  #|     mod.waitUntil(p);
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
/// Register a `JsPromise` with top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until_promise(promise : JsPromise) -> Unit raise CfError {
  let _ = unwrap_sync_envelope(js_wait_until_promise(promise))
  ()
}

///|
/// Schedule background work via top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until(work : async () -> Unit noraise) -> Unit raise CfError {
  let env = js_wait_until_task(fn(on_ok, on_reject) {
    run_with_reject_scope(on_reject, fn() {
      cf_sys_run_async(async fn() noraise {
        work()
        on_ok()
      })
    })
  })
  let _ = unwrap_sync_envelope(env)
  ()
}

///|
extern "js" fn js_tracing_named_span_sync(
  self : Tracing,
  method_name : String,
  name : String,
  cb : (JsValue) -> JsValue,
) -> JsValue =
  #| (self, methodName, name, cb) => {
  #|   try {
  #|     self[methodName](name, (span) => {
  #|       try {
  #|         const err = cb(span);
  #|         if (err !== null && err !== undefined) throw new Error(String(err));
  #|       } finally {
  #|         if (methodName === "startActiveSpan" && span && typeof span.end === "function") {
  #|           try { span.end(); } catch {}
  #|         }
  #|       }
  #|     });
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_tracing_named_span_async(
  self : Tracing,
  method_name : String,
  name : String,
  starter : (JsValue, () -> Unit, (String) -> Unit) -> Unit,
) -> JsValue =
  #| (self, methodName, name, starter) => {
  #|   try {
  #|     const p = Promise.resolve(
  #|       self[methodName](name, (span) => new Promise((resolve, reject) => {
  #|         let ended = false;
  #|         const endSpan = () => {
  #|           if (!ended && methodName === "startActiveSpan" && span && typeof span.end === "function") {
  #|             ended = true;
  #|             try { span.end(); } catch {}
  #|           }
  #|         };
  #|         try {
  #|           starter(
  #|             span,
  #|             () => { endSpan(); resolve(undefined); },
  #|             (msg) => { endSpan(); reject(new Error(msg)); },
  #|           );
  #|         } catch (e) {
  #|           endSpan();
  #|           reject(e);
  #|         }
  #|       })),
  #|     );
  #|     return { ok: true, value: p };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_tracing_with_active_span_sync(
  self : Tracing,
  span : Span,
  cb : (JsValue) -> JsValue,
) -> JsValue =
  #| (self, span, cb) => {
  #|   try {
  #|     self.withActiveSpan(span, () => {
  #|       const err = cb(undefined);
  #|       if (err !== null && err !== undefined) throw new Error(String(err));
  #|     });
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_tracing_with_active_span_async(
  self : Tracing,
  span : Span,
  starter : (JsValue, () -> Unit, (String) -> Unit) -> Unit,
) -> JsValue =
  #| (self, span, starter) => {
  #|   try {
  #|     const p = Promise.resolve(
  #|       self.withActiveSpan(span, () => new Promise((resolve, reject) => {
  #|         starter(undefined, () => resolve(undefined), (msg) => reject(new Error(msg)));
  #|       })),
  #|     );
  #|     return { ok: true, value: p };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_with_workers_scope_sync(
  export_name : String,
  arg1 : JsValue,
  arg2 : JsValue,
  arity : Int32,
  cb : (JsValue) -> JsValue,
) -> JsValue =
  #| (exportName, arg1, arg2, arity, cb) => {
  #|   try {
  #|     const mod = globalThis && globalThis.__mf_cf_workers;
  #|     const fn = mod && mod[exportName];
  #|     if (typeof fn !== "function") {
  #|       return { ok: false, error: `[cf_sys] cloudflare:workers export "${exportName}" is not available` };
  #|     }
  #|     const run = () => {
  #|       const err = cb(undefined);
  #|       if (err !== null && err !== undefined) throw new Error(String(err));
  #|     };
  #|     if (arity === 2) fn(arg1, arg2, run);
  #|     else fn(arg1, run);
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_with_workers_scope_async(
  export_name : String,
  arg1 : JsValue,
  arg2 : JsValue,
  arity : Int32,
  starter : (JsValue, () -> Unit, (String) -> Unit) -> Unit,
) -> JsValue =
  #| (exportName, arg1, arg2, arity, starter) => {
  #|   try {
  #|     const mod = globalThis && globalThis.__mf_cf_workers;
  #|     const fn = mod && mod[exportName];
  #|     if (typeof fn !== "function") {
  #|       return { ok: false, error: `[cf_sys] cloudflare:workers export "${exportName}" is not available` };
  #|     }
  #|     const run = () => new Promise((resolve, reject) => {
  #|       starter(undefined, () => resolve(undefined), (msg) => reject(new Error(msg)));
  #|     });
  #|     const p = Promise.resolve(arity === 2 ? fn(arg1, arg2, run) : fn(arg1, run));
  #|     return { ok: true, value: p };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
fn[T] run_scoped_sync(
  label : String,
  invoke : ((JsValue) -> JsValue) -> JsValue,
  f : (JsValue) -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let env = invoke(fn(arg) {
    let val = f(arg) catch {
      e => {
        err_ref.val = Some(e)
        return js_from_string("\{e}")
      }
    }
    result_ref.val = Some(val)
    js_undefined()
  })
  match err_ref.val {
    Some(e) => raise e
    None => ()
  }
  let _ = unwrap_sync_envelope(env)
  match result_ref.val {
    Some(v) => v
    None =>
      raise CfError::from_message("\{label} callback did not produce a value")
  }
}

///|
async fn[T] run_scoped_async(
  label : String,
  invoke : ((JsValue, () -> Unit, (String) -> Unit) -> Unit) -> JsValue,
  f : async (JsValue) -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let env = invoke(fn(arg, on_ok, on_err) {
    run_with_reject_scope(fn(e) { on_err(js_error_message(e)) }, fn() {
      cf_sys_run_async(async fn() noraise {
        let val = f(arg) catch {
          e => {
            err_ref.val = Some(e)
            on_err("\{e}")
            return
          }
        }
        result_ref.val = Some(val)
        on_ok()
      })
    })
  })
  let promise = js_cast_promise(unwrap_sync_envelope(env))
  let _ = await_promise(promise) catch {
    e =>
      match err_ref.val {
        Some(orig) => raise orig
        None => raise e
      }
  }
  match err_ref.val {
    Some(e) => raise e
    None => ()
  }
  match result_ref.val {
    Some(v) => v
    None =>
      raise CfError::from_message("\{label} callback did not produce a value")
  }
}

///|
/// Enter a scoped span (`tracing.enterSpan(name, callback)`), automatically
/// ending the span when `f` completes or raises.
pub fn[T] Tracing::enter_span(
  self : Tracing,
  name : String,
  f : (Span) -> T raise Error,
) -> T raise Error {
  run_scoped_sync(
    "Tracing::enter_span",
    fn(cb) { js_tracing_named_span_sync(self, "enterSpan", name, cb) },
    raw => f(Span::from_js_value(raw)),
  )
}

///|
/// Enter a scoped async span (`tracing.enterSpan(name, async (span) => ...)`),
/// keeping the span active across awaits and ending it when `f` resolves or raises.
pub async fn[T] Tracing::enter_span_async(
  self : Tracing,
  name : String,
  f : async (Span) -> T raise Error,
) -> T raise Error {
  run_scoped_async(
    "Tracing::enter_span_async",
    fn(starter) {
      js_tracing_named_span_async(self, "enterSpan", name, starter)
    },
    async fn(raw) { f(Span::from_js_value(raw)) },
  )
}

///|
/// Start an active span (`tracing.startActiveSpan(name, callback)`), passing the
/// new span to `f` and keeping it active for the duration of the callback.
pub fn[T] Tracing::start_active_span(
  self : Tracing,
  name : String,
  f : (Span) -> T raise Error,
) -> T raise Error {
  run_scoped_sync(
    "Tracing::start_active_span",
    fn(cb) { js_tracing_named_span_sync(self, "startActiveSpan", name, cb) },
    raw => f(Span::from_js_value(raw)),
  )
}

///|
/// Start an active async span (`tracing.startActiveSpan(name, async (span) => ...)`),
/// keeping the span active across awaits.
pub async fn[T] Tracing::start_active_span_async(
  self : Tracing,
  name : String,
  f : async (Span) -> T raise Error,
) -> T raise Error {
  run_scoped_async(
    "Tracing::start_active_span_async",
    fn(starter) {
      js_tracing_named_span_async(self, "startActiveSpan", name, starter)
    },
    async fn(raw) { f(Span::from_js_value(raw)) },
  )
}

///|
/// Run a synchronous function with `span` set as the active span (`tracing.withActiveSpan`).
pub fn[T] Tracing::with_active_span(
  self : Tracing,
  span : Span,
  f : () -> T raise Error,
) -> T raise Error {
  run_scoped_sync(
    "Tracing::with_active_span",
    fn(cb) { js_tracing_with_active_span_sync(self, span, cb) },
    _unused => f(),
  )
}

///|
/// Run an async function with `span` set as the active span (`tracing.withActiveSpan`).
pub async fn[T] Tracing::with_active_span_async(
  self : Tracing,
  span : Span,
  f : async () -> T raise Error,
) -> T raise Error {
  run_scoped_async(
    "Tracing::with_active_span_async",
    fn(starter) { js_tracing_with_active_span_async(self, span, starter) },
    async fn(_unused) { f() },
  )
}

///|
/// Run a synchronous function with ambient `cloudflare:workers` `env` replaced by `new_env`.
pub fn[T] with_env(new_env : JsValue, f : () -> T raise Error) -> T raise Error {
  run_scoped_sync(
    "with_env",
    fn(cb) {
      js_with_workers_scope_sync("withEnv", new_env, js_undefined(), 1, cb)
    },
    _unused => f(),
  )
}

///|
/// Run an async function with ambient `cloudflare:workers` `env` replaced by `new_env`.
pub async fn[T] with_env_async(
  new_env : JsValue,
  f : async () -> T raise Error,
) -> T raise Error {
  run_scoped_async(
    "with_env_async",
    fn(starter) {
      js_with_workers_scope_async(
        "withEnv",
        new_env,
        js_undefined(),
        1,
        starter,
      )
    },
    async fn(_unused) { f() },
  )
}

///|
/// Run a synchronous function with ambient `cloudflare:workers` `exports` replaced by `new_exports`.
pub fn[T] with_exports(
  new_exports : JsValue,
  f : () -> T raise Error,
) -> T raise Error {
  run_scoped_sync(
    "with_exports",
    fn(cb) {
      js_with_workers_scope_sync(
        "withExports",
        new_exports,
        js_undefined(),
        1,
        cb,
      )
    },
    _unused => f(),
  )
}

///|
/// Run an async function with ambient `cloudflare:workers` `exports` replaced by `new_exports`.
pub async fn[T] with_exports_async(
  new_exports : JsValue,
  f : async () -> T raise Error,
) -> T raise Error {
  run_scoped_async(
    "with_exports_async",
    fn(starter) {
      js_with_workers_scope_async(
        "withExports",
        new_exports,
        js_undefined(),
        1,
        starter,
      )
    },
    async fn(_unused) { f() },
  )
}

///|
/// Run a synchronous function with ambient `cloudflare:workers` `env` and `exports` replaced.
pub fn[T] with_env_and_exports(
  new_env : JsValue,
  new_exports : JsValue,
  f : () -> T raise Error,
) -> T raise Error {
  run_scoped_sync(
    "with_env_and_exports",
    fn(cb) {
      js_with_workers_scope_sync(
        "withEnvAndExports", new_env, new_exports, 2, cb,
      )
    },
    _unused => f(),
  )
}

///|
/// Run an async function with ambient `cloudflare:workers` `env` and `exports` replaced.
pub async fn[T] with_env_and_exports_async(
  new_env : JsValue,
  new_exports : JsValue,
  f : async () -> T raise Error,
) -> T raise Error {
  run_scoped_async(
    "with_env_and_exports_async",
    fn(starter) {
      js_with_workers_scope_async(
        "withEnvAndExports", new_env, new_exports, 2, starter,
      )
    },
    async fn(_unused) { f() },
  )
}

///|
extern "js" fn js_cast_rpc_target(v : JsValue) -> RpcTarget =
  #| (v) => v

///|
extern "js" fn js_as_val_rpc_target(v : RpcTarget) -> JsValue =
  #| (v) => v

///|
extern "js" fn js_cast_rpc_stub(v : JsValue) -> RpcStub =
  #| (v) => v

///|
extern "js" fn js_as_val_rpc_stub(v : RpcStub) -> JsValue =
  #| (v) => v

///|
extern "js" fn js_rpc_dispose(v : JsValue) -> JsValue =
  #| (v) => {
  #|   try {
  #|     if (v && typeof Symbol !== "undefined" && typeof v[Symbol.dispose] === "function") {
  #|       v[Symbol.dispose]();
  #|     }
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_rpc_target_is_instance(v : JsValue) -> Bool =
  #| (v) => {
  #|   const mod = globalThis && globalThis.__mf_cf_workers;
  #|   const Ctor = mod && mod.RpcTarget;
  #|   return typeof Ctor === "function" && v instanceof Ctor;
  #| }

///|
extern "js" fn js_rpc_stub_new(target : JsValue) -> JsValue =
  #| (target) => {
  #|   try {
  #|     const mod = globalThis && globalThis.__mf_cf_workers;
  #|     const Ctor = mod && mod.RpcStub;
  #|     if (typeof Ctor !== "function") {
  #|       return { ok: false, error: '[cf_sys] cloudflare:workers export "RpcStub" is not available' };
  #|     }
  #|     return { ok: true, value: new Ctor(target) };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_rpc_stub_dup(stub : RpcStub) -> JsValue =
  #| (stub) => {
  #|   try {
  #|     return { ok: true, value: stub.dup() };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_rpc_stub_call(
  stub : RpcStub,
  method_name : String,
  args : JsValue,
) -> JsPromise =
  #| (stub, methodName, args) => {
  #|   try {
  #|     if (!stub || typeof stub[methodName] !== "function") {
  #|       return Promise.reject(new Error(`[cf_sys] RpcStub method "${methodName}" is not a function`));
  #|     }
  #|     return Promise.resolve(stub[methodName](...(Array.isArray(args) ? args : [])));
  #|   } catch (e) {
  #|     return Promise.reject(e);
  #|   }
  #| }

///|
pub fn RpcTarget::from_js_value(v : JsValue) -> RpcTarget {
  js_cast_rpc_target(v)
}

///|
pub fn RpcTarget::as_js_value(self : RpcTarget) -> JsValue {
  js_as_val_rpc_target(self)
}

///|
pub fn RpcTarget::is_instance(v : JsValue) -> Bool {
  js_rpc_target_is_instance(v)
}

///|
pub fn RpcTarget::dispose(self : RpcTarget) -> Unit raise CfError {
  let _ = unwrap_sync_envelope(js_rpc_dispose(self.as_js_value()))
  ()
}

///|
pub fn RpcStub::from_js_value(v : JsValue) -> RpcStub {
  js_cast_rpc_stub(v)
}

///|
pub fn RpcStub::as_js_value(self : RpcStub) -> JsValue {
  js_as_val_rpc_stub(self)
}

///|
pub fn RpcStub::new(target : JsValue) -> RpcStub raise CfError {
  RpcStub::from_js_value(unwrap_sync_envelope(js_rpc_stub_new(target)))
}

///|
pub fn RpcStub::dup(self : RpcStub) -> RpcStub raise CfError {
  RpcStub::from_js_value(unwrap_sync_envelope(js_rpc_stub_dup(self)))
}

///|
pub fn RpcStub::dispose(self : RpcStub) -> Unit raise CfError {
  let _ = unwrap_sync_envelope(js_rpc_dispose(self.as_js_value()))
  ()
}

///|
pub async fn RpcStub::call(
  self : RpcStub,
  method_name : String,
  args? : Array[JsValue],
) -> JsValue raise CfError {
  let js_args = match args {
    Some(a) => js_array_from_values(a)
    None => js_array_new()
  }
  await_promise(js_rpc_stub_call(self, method_name, js_args))
}

///|
/// Conversion trait for native attribute values accepted by `Span::set_attribute`.
pub(open) trait SpanAttrValue {
  fn to_js_attr(Self) -> JsValue raise CfError
}

///|
pub impl SpanAttrValue for String with fn to_js_attr(self) {
  js_from_string(self)
}

///|
pub impl SpanAttrValue for Bool with fn to_js_attr(self) {
  js_from_bool(self)
}

///|
pub impl SpanAttrValue for Int32 with fn to_js_attr(self) {
  js_from_int(self)
}

///|
pub impl SpanAttrValue for Int64 with fn to_js_attr(self) {
  js_from_double(self.to_double())
}

///|
pub impl SpanAttrValue for Double with fn to_js_attr(self) {
  js_from_double(self)
}

///|
pub impl SpanAttrValue for Json with fn to_js_attr(self) {
  json_to_js(self)
}

///|
pub impl[T : ToJson] SpanAttrValue for Array[T] with fn to_js_attr(self) {
  json_to_js(ToJson::to_json(self))
}

///|
extern "js" fn js_make_noop_tracing() -> Tracing =
  #| () => {
  #|   const r = (v) => () => v;
  #|   const s = { isTraced: false, spanContext: r({ traceId: "0".repeat(32), spanId: "0".repeat(16), traceFlags: 0 }), recordException() {}, end() {} };
  #|   s.setAttribute = s.setAttributes = s.updateName = s.setStatus = s.addEvent = s.addLink = s.addLinks = r(s);
  #|   const f = (_n, cb, ...a) => cb(s, ...a);
  #|   return { enterSpan: f, startActiveSpan: f, startSpan: r(s), getActiveSpan: r(), withActiveSpan: (_s, cb, ...a) => cb(...a), Span() {} };
  #| }

///|
let noop_tracing_singleton : Tracing = js_make_noop_tracing()

///|
extern "js" fn js_workers_export_or(
  name : String,
  fallback : JsValue,
) -> JsValue =
  #| (name, fallback) => {
  #|   const m = globalThis && globalThis.__mf_cf_workers;
  #|   return m && m[name] != null ? m[name] : fallback;
  #| }

///|
/// Return the ambient `cloudflare:workers.tracing` singleton, or a process-local
/// no-op `Tracing` instance when unavailable (e.g. `TestEnv` / `moon test`).
fn tracing_or_noop() -> Tracing {
  Tracing::from_js_value(
    js_workers_export_or("tracing", noop_tracing_singleton.as_js_value()),
  )
}

///|
/// Convert MoonBit `Bytes` to a fresh, mutable JS `Uint8Array` copy so JS APIs
/// (such as WebCrypto) can never mutate immutable MoonBit `Bytes`.
extern "js" fn js_bytes_copy(b : Bytes) -> JsValue =
  #| (b) => (b instanceof Uint8Array ? b.slice() : new Uint8Array(b))

///|
/// Conversion trait for binary buffer inputs accepted by `SubtleCrypto` methods
/// (`Bytes`, `BytesView`, or raw `JsValue`).
///
/// `Bytes` and `BytesView` produce fresh `Uint8Array` copies so immutable
/// MoonBit byte buffers are never mutated by JS.
pub(open) trait BufferSource {
  fn to_js_buffer(Self) -> JsValue
}

///|
pub impl BufferSource for Bytes with fn to_js_buffer(self) {
  js_bytes_copy(self)
}

///|
pub impl BufferSource for BytesView with fn to_js_buffer(self) {
  js_bytes_copy(self.to_owned())
}

///|
pub impl BufferSource for JsValue with fn to_js_buffer(self) {
  self
}

///|
/// Typed WebCrypto `Pbkdf2Params` descriptor implementing `CryptoAlgorithm`.
#derive(Eq, Debug)
pub(all) struct Pbkdf2Params {
  salt : Bytes
  iterations : Int32
  hash : String
}

///|
pub fn Pbkdf2Params::new(
  salt~ : Bytes,
  iterations~ : Int32,
  hash~ : String,
) -> Pbkdf2Params {
  { salt, iterations, hash, }
}

///|
pub impl CryptoAlgorithm for Pbkdf2Params with fn to_js_algorithm(self) {
  let obj = js_object_new()
  js_object_set(obj, "name", js_from_string("PBKDF2"))
  js_object_set(obj, "salt", js_bytes_copy(self.salt))
  js_object_set(obj, "iterations", js_from_int(self.iterations))
  js_object_set(obj, "hash", js_from_string(self.hash))
  obj
}

///|
/// Typed WebCrypto `AesGcmParams` descriptor implementing `CryptoAlgorithm`.
#derive(Eq, Debug)
pub(all) struct AesGcmParams {
  iv : Bytes
  additional_data : Bytes?
  tag_length : Int32?
}

///|
pub fn AesGcmParams::new(
  iv~ : Bytes,
  additional_data? : Bytes,
  tag_length? : Int32,
) -> AesGcmParams {
  { iv, additional_data, tag_length, }
}

///|
pub impl CryptoAlgorithm for AesGcmParams with fn to_js_algorithm(self) {
  let obj = js_object_new()
  js_object_set(obj, "name", js_from_string("AES-GCM"))
  js_object_set(obj, "iv", js_bytes_copy(self.iv))
  match self.additional_data {
    Some(ad) => js_object_set(obj, "additionalData", js_bytes_copy(ad))
    None => ()
  }
  match self.tag_length {
    Some(tl) => js_object_set(obj, "tagLength", js_from_int(tl))
    None => ()
  }
  obj
}

///|
/// Typed WebCrypto `HkdfParams` descriptor implementing `CryptoAlgorithm`.
#derive(Eq, Debug)
pub(all) struct HkdfParams {
  hash : String
  salt : Bytes
  info : Bytes
}

///|
pub fn HkdfParams::new(
  hash~ : String,
  salt~ : Bytes,
  info~ : Bytes,
) -> HkdfParams {
  { hash, salt, info, }
}

///|
pub impl CryptoAlgorithm for HkdfParams with fn to_js_algorithm(self) {
  let obj = js_object_new()
  js_object_set(obj, "name", js_from_string("HKDF"))
  js_object_set(obj, "hash", js_from_string(self.hash))
  js_object_set(obj, "salt", js_bytes_copy(self.salt))
  js_object_set(obj, "info", js_bytes_copy(self.info))
  obj
}

///|
/// Conversion trait for algorithm descriptors accepted by `SubtleCrypto` methods
/// (`String` algorithm name, `Json` descriptor, `Map[String, V]`, or raw
/// `JsValue` when binary parameters such as `iv` / `salt` are required).
pub(open) trait CryptoAlgorithm {
  fn to_js_algorithm(Self) -> JsValue raise CfError
}

///|
pub impl CryptoAlgorithm for String with fn to_js_algorithm(self) {
  js_from_string(self)
}

///|
pub impl CryptoAlgorithm for Json with fn to_js_algorithm(self) {
  json_to_js(self)
}

///|
pub impl CryptoAlgorithm for JsValue with fn to_js_algorithm(self) {
  self
}

///|
pub impl[V : @json.ToJson] CryptoAlgorithm for Map[String, V] with fn to_js_algorithm(
  self,
) {
  let obj = js_object_new()
  for k, v in self {
    js_object_set(obj, k, json_to_js_value(ToJson::to_json(v)))
  }
  obj
}

///|
/// Conversion trait for raw MIME content accepted by `EmailMessage::new`.
pub(open) trait EmailMessageBody {
  fn to_js_email_body(Self) -> JsValue raise CfError
}

///|
pub impl EmailMessageBody for String with fn to_js_email_body(self) {
  js_from_string(self)
}

///|
pub impl EmailMessageBody for Bytes with fn to_js_email_body(self) {
  ReadableStream::from_bytes(self).as_js_value()
}

///|
pub impl EmailMessageBody for ReadableStream with fn to_js_email_body(self) {
  self.as_js_value()
}

///|
/// Conversion trait for inputs accepted by `SendEmail::send` (`EmailMessage` or JSON `EmailMessageBuilder`).
pub(open) trait SendEmailInput {
  fn to_js_email_input(Self) -> JsValue raise CfError
}

///|
pub impl SendEmailInput for EmailMessage with fn to_js_email_input(self) {
  self.as_js_value()
}

///|
pub impl SendEmailInput for Json with fn to_js_email_input(self) {
  json_to_js(self)
}

///|
/// Conversion trait for `http_metadata` accepted by `R2PutOptions::new` and
/// `R2MultipartOptions::new` (`R2HTTPMetadata`, `Headers`, or raw `JsValue`).
pub(open) trait R2HttpMetadataInput {
  fn to_js_r2_http_metadata(Self) -> JsValue
}

///|
pub impl R2HttpMetadataInput for R2HTTPMetadata with fn to_js_r2_http_metadata(
  self,
) {
  self.to_js_value()
}

///|
pub impl R2HttpMetadataInput for Headers with fn to_js_r2_http_metadata(self) {
  self.as_js_value()
}

///|
pub impl R2HttpMetadataInput for JsValue with fn to_js_r2_http_metadata(self) {
  self
}

///|
/// Conversion trait for `only_if` accepted by `R2GetOptions::new` and
/// `R2PutOptions::new` (`R2Conditional`, `Headers`, or raw `JsValue`).
pub(open) trait R2ConditionalInput {
  fn to_js_r2_conditional(Self) -> JsValue
}

///|
pub impl R2ConditionalInput for R2Conditional with fn to_js_r2_conditional(self) {
  self.to_js_value()
}

///|
pub impl R2ConditionalInput for Headers with fn to_js_r2_conditional(self) {
  self.as_js_value()
}

///|
pub impl R2ConditionalInput for JsValue with fn to_js_r2_conditional(self) {
  self
}

///|
/// Conversion trait for `headers` accepted by `RequestInit::new`,
/// `ResponseInit::new`, and `Headers::from` (`Headers`, `Array[(String, String)]`,
/// `Map[String, String]`, or raw `JsValue`).
pub(open) trait HeadersInput {
  fn to_js_headers(Self) -> JsValue
}

///|
pub impl HeadersInput for Headers with fn to_js_headers(self) {
  self.as_js_value()
}

///|
pub impl HeadersInput for Array[(String, String)] with fn to_js_headers(self) {
  headers_init_to_js(self)
}

///|
pub impl HeadersInput for Map[String, String] with fn to_js_headers(self) {
  string_map_to_js(self)
}

///|
pub impl HeadersInput for JsValue with fn to_js_headers(self) {
  self
}

///|
/// Conversion trait for structured JSON/JS payloads accepted by options fields
/// such as `KVNamespacePutOptions.metadata`, `WorkflowInstanceCreateOptions.params`,
/// `VectorizeQueryOptions.filter`, and `VectorizeVector::new(metadata=...)`
/// (`Json`, `Map[String, V]`, `Array[V]`, primitives, or raw `JsValue`).
pub(open) trait JsInput {
  fn to_js_input(Self) -> JsValue
}

///|
pub impl JsInput for Json with fn to_js_input(self) {
  json_to_js_value(self)
}

///|
pub impl JsInput for JsValue with fn to_js_input(self) {
  self
}

///|
pub impl JsInput for String with fn to_js_input(self) {
  js_from_string(self)
}

///|
pub impl JsInput for Bool with fn to_js_input(self) {
  js_from_bool(self)
}

///|
pub impl JsInput for Int32 with fn to_js_input(self) {
  js_from_int(self)
}

///|
pub impl JsInput for Int64 with fn to_js_input(self) {
  js_from_int64(self)
}

///|
pub impl JsInput for Double with fn to_js_input(self) {
  js_from_double(self)
}

///|
pub impl[V : @json.ToJson] JsInput for Map[String, V] with fn to_js_input(self) {
  let obj = js_object_new()
  for k, v in self {
    js_object_set(obj, k, json_to_js_value(ToJson::to_json(v)))
  }
  obj
}

///|
pub impl[V : @json.ToJson] JsInput for Array[V] with fn to_js_input(self) {
  let arr = js_array_new()
  for v in self {
    js_array_push(arr, json_to_js_value(ToJson::to_json(v)))
  }
  arr
}

///|
/// Metadata retrieval level for `VectorizeQueryOptions.return_metadata`.
/// Lowers to `false` (`None`), `"indexed"` (`Indexed`), or `"all"` (`All`) in JS.
#derive(Eq, Debug)
pub(all) enum VectorizeReturnMetadata {
  None
  Indexed
  All
}

///|
pub fn VectorizeReturnMetadata::to_string(
  self : VectorizeReturnMetadata,
) -> String {
  match self {
    None => "none"
    Indexed => "indexed"
    All => "all"
  }
}

///|
pub impl Show for VectorizeReturnMetadata with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub fn VectorizeReturnMetadata::to_js_value(
  self : VectorizeReturnMetadata,
) -> JsValue {
  match self {
    None => js_from_bool(false)
    Indexed => js_from_string("indexed")
    All => js_from_string("all")
  }
}

///|
pub fn VectorizeReturnMetadata::from_js_value(
  v : JsValue,
) -> VectorizeReturnMetadata raise CfError {
  if js_is_nullish(v) {
    raise CfError::from_message(
      "Expected boolean or string for VectorizeReturnMetadata",
    )
  }
  let s = js_as_string(v)
  if s == "none" || s == "false" {
    VectorizeReturnMetadata::None
  } else if s == "indexed" {
    VectorizeReturnMetadata::Indexed
  } else if s == "all" || s == "true" {
    VectorizeReturnMetadata::All
  } else {
    raise CfError::from_message("Unknown VectorizeReturnMetadata value: \{s}")
  }
}

///|
/// Conversion trait for `AnalyticsEngineDataPoint.indexes` and `.blobs`
/// elements (`String`, `Bytes`, `String?`, `Bytes?`, or raw `JsValue`).
pub(open) trait AnalyticsDataInput {
  fn to_js_analytics_data(Self) -> JsValue
}

///|
pub impl AnalyticsDataInput for String with fn to_js_analytics_data(self) {
  js_from_string(self)
}

///|
pub impl AnalyticsDataInput for Bytes with fn to_js_analytics_data(self) {
  js_from_bytes(self)
}

///|
pub impl[T : AnalyticsDataInput] AnalyticsDataInput for T? with fn to_js_analytics_data(
  self,
) {
  match self {
    Some(v) => v.to_js_analytics_data()
    None => js_null()
  }
}

///|
pub impl AnalyticsDataInput for JsValue with fn to_js_analytics_data(self) {
  self
}

///|
extern "js" fn ffi_email_message_ctor_new(
  from : String,
  to : String,
  raw : JsValue,
) -> JsValue =
  #| (from, to, raw) => {
  #|   try {
  #|     const mod = globalThis && globalThis.__mf_cf_email;
  #|     const Ctor = mod && mod.EmailMessage;
  #|     if (typeof Ctor !== "function") {
  #|       return { ok: false, error: '[cf_sys] cloudflare:email export "EmailMessage" is not available' };
  #|     }
  #|     return { ok: true, value: new Ctor(from, to, raw) };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
/// Construct a new `EmailMessage` imported from `"cloudflare:email"`
/// (`new EmailMessage(from, to, raw)`).
pub fn[V : EmailMessageBody] EmailMessage::new(
  from : String,
  to : String,
  raw : V,
) -> EmailMessage raise CfError {
  let raw_val = unwrap_ffi_result(
    ffi_email_message_ctor_new(
      from,
      to,
      EmailMessageBody::to_js_email_body(raw),
    ),
  )
  EmailMessage::from_js_value(raw_val)
}
