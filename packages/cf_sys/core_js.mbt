///|
pub extern "js" fn js_undefined() -> JsValue = #| () => undefined

///|
pub extern "js" fn js_null() -> JsValue = #| () => null

///|
pub extern "js" fn js_is_nullish(v : JsValue) -> Bool =
  #| (v) => v === null || v === undefined

///|
pub extern "js" fn js_as_string(v : JsValue) -> String =
  #| (v) => v === null || v === undefined ? "" : String(v)

///|
pub extern "js" fn js_as_bool(v : JsValue) -> Bool = #| (v) => Boolean(v)

///|
pub extern "js" fn js_as_double(v : JsValue) -> Double = #| (v) => Number(v)

///|
pub extern "js" fn js_as_int(v : JsValue) -> Int32 = #| (v) => Number(v) | 0

///|
pub extern "js" fn js_from_string(s : String) -> JsValue = #| (s) => s

///|
pub extern "js" fn js_from_bool(b : Bool) -> JsValue = #| (b) => b

///|
pub extern "js" fn js_from_int(i : Int32) -> JsValue = #| (i) => i

///|
pub extern "js" fn js_from_double(d : Double) -> JsValue = #| (d) => d

///|
extern "js" fn js_array_new() -> JsValue = #| () => []

///|
extern "js" fn js_array_push(arr : JsValue, v : JsValue) -> Unit =
  #| (arr, v) => {
  #|   arr.push(v)
  #| }

///|
extern "js" fn js_array_length(arr : JsValue) -> Int32 =
  #| (arr) => arr && typeof arr.length === "number" ? arr.length : 0

///|
extern "js" fn js_array_get(arr : JsValue, index : Int32) -> JsValue =
  #| (arr, index) => arr[index]

///|
extern "js" fn js_object_new() -> JsValue = #| () => ({})

///|
extern "js" fn js_object_set(obj : JsValue, key : String, value : JsValue) -> Unit =
  #| (obj, key, value) => {
  #|   obj[key] = value
  #| }

///|
extern "js" fn js_env_ok(env : JsValue) -> Bool =
  #| (e) => Boolean(e && e.ok)

///|
extern "js" fn js_env_value(env : JsValue) -> JsValue =
  #| (e) => e.value

///|
extern "js" fn js_env_error(env : JsValue) -> String =
  #| (e) => e && e.error != null ? String(e.error) : "cf_sys host call failed"

///|
fn unwrap_sync_envelope(
  envelope : JsValue,
) -> JsValue raise CfError {
  if !js_env_ok(envelope) {
    raise CfError(js_env_error(envelope))
  }
  js_env_value(envelope)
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
extern "js" fn js_json_parse_try(
  raw : String,
  set_err : (String) -> Unit,
) -> JsValue =
  #| (raw, setErr) => {
  #|   try {
  #|     return JSON.parse(raw);
  #|   } catch (e) {
  #|     setErr(e && e.message ? e.message : String(e));
  #|     return undefined;
  #|   }
  #| }

///|
extern "js" fn js_json_stringify_try(
  v : JsValue,
  set_err : (String) -> Unit,
) -> String =
  #| (v, setErr) => {
  #|   try {
  #|     const s = JSON.stringify(v);
  #|     return s === undefined ? "null" : s;
  #|   } catch (e) {
  #|     setErr(e && e.message ? e.message : String(e));
  #|     return "null";
  #|   }
  #| }

///|
pub fn json_to_js(j : Json) -> JsValue raise CfError {
  let err_msg : Ref[String?] = { val: None, }
  let res = js_json_parse_try(j.stringify(), fn(msg) {
    err_msg.val = Some(msg)
  })
  match err_msg.val {
    Some(msg) => raise CfError("cf_sys JSON encode error: \{msg}")
    None => res
  }
}

///|
pub fn js_to_json(v : JsValue) -> Json raise CfError {
  let err_msg : Ref[String?] = { val: None, }
  let raw = js_json_stringify_try(v, fn(msg) { err_msg.val = Some(msg) })
  match err_msg.val {
    Some(msg) => raise CfError("cf_sys JSON stringify error: \{msg}")
    None =>
      @json.parse(raw) catch {
        err => raise CfError("cf_sys JSON decode error: \{err}")
      }
  }
}

///|
async fn[T, E : Error] cf_sys_suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
extern "js" fn js_promise_then(
  p : JsPromise,
  on_ok : (JsValue) -> Unit,
  on_err : (String) -> Unit,
) -> Unit =
  #| (p, onOk, onErr) => {
  #|   p.then(
  #|     (v) => onOk(v),
  #|     (e) => onErr(e && e.message ? String(e.message) : String(e)),
  #|   );
  #| }

///|
/// Await an opaque `JsPromise` directly on V8 via MoonBit's CPS `%async.suspend`.
pub async fn await_promise(p : JsPromise) -> JsValue raise CfError {
  cf_sys_suspend(fn(on_ok, on_err) {
    js_promise_then(p, on_ok, fn(msg) { on_err(CfError(msg)) })
  })
}

///|
pub impl EnvLike for JsValue with get_binding_js(self, name) {
  let err_msg : Ref[String?] = { val: None, }
  let res = js_env_binding_try(self, name, fn(msg) {
    err_msg.val = Some(msg)
  })
  match err_msg.val {
    Some(msg) => raise CfError(msg)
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
  #|     return { ok: false, error: e && e.message ? String(e.message) : String(e) };
  #|   }
  #| }

///|
fn cf_global_get(name : String) -> JsValue raise CfError {
  unwrap_sync_envelope(js_global_get_try(name))
}

///|
/// No-op on `--target js` (WasmGC uses this for `externref` promise resolution).
pub fn resolve_promise(
  _call_id : Int32,
  _ok : Int32,
  _val : JsValue,
) -> Unit {
  ()
}
