///|
pub extern "js" fn js_undefined() -> JsValue = #| () => undefined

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
extern "js" fn js_env_val_to_js_val(v : @runtime.JsAny) -> JsValue =
  #| (v) => v

///|
extern "js" fn js_val_to_runtime_any(v : JsValue) -> @runtime.JsAny =
  #| (v) => v

///|
extern "js" fn js_promise_to_runtime_any(p : JsPromise) -> @runtime.JsAny =
  #| (p) => p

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
) -> JsValue raise @runtime.HostError {
  if !js_env_ok(envelope) {
    raise @runtime.HostError(js_env_error(envelope))
  }
  js_env_value(envelope)
}

///|
pub fn json_to_js(j : Json) -> JsValue raise @runtime.HostError {
  js_env_val_to_js_val(@runtime.json_to_js_val(j))
}

///|
pub fn js_to_json(v : JsValue) -> Json raise @runtime.HostError {
  @runtime.js_val_to_json(js_val_to_runtime_any(v))
}

///|
/// Await an opaque `JsPromise` directly on V8 via MoonBit's CPS `%async.suspend`.
pub async fn await_promise(p : JsPromise) -> JsValue raise @runtime.HostError {
  let raw = @runtime.await_js(js_promise_to_runtime_any(p))
  js_env_val_to_js_val(raw)
}

///|
fn env_binding(
  env : @runtime.Env,
  name : String,
) -> JsValue raise @runtime.HostError {
  js_env_val_to_js_val(env.js_binding(name))
}

///|
extern "js" fn js_cf_workers_export(name : String) -> JsValue =
  #| (name) => {
  #|   const mod = globalThis && globalThis.__mf_cf_workers;
  #|   if (!mod || mod[name] === undefined || mod[name] === null) {
  #|     return { ok: false, error: `[moonflare/cf_sys] cloudflare:workers export "${name}" is not available` };
  #|   }
  #|   return { ok: true, value: mod[name] };
  #| }

///|
fn cf_workers_export(name : String) -> JsValue raise @runtime.HostError {
  unwrap_sync_envelope(js_cf_workers_export(name))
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
