///|
fn wasm_js_undefined() -> JsValue = "cf_sys" "js_undefined"

///|
fn wasm_js_null() -> JsValue = "cf_sys" "js_null"

///|
fn wasm_is_nullish(v : JsValue) -> Int32 = "cf_sys" "is_nullish"

///|
fn wasm_as_string(v : JsValue) -> String = "cf_sys" "as_string"

///|
fn wasm_as_bool(v : JsValue) -> Int32 = "cf_sys" "as_bool"

///|
fn wasm_as_double(v : JsValue) -> Double = "cf_sys" "as_double"

///|
fn wasm_as_int(v : JsValue) -> Int32 = "cf_sys" "as_int"

///|
fn wasm_from_string(s : String) -> JsValue = "cf_sys" "from_string"

///|
fn wasm_from_bool(v : Int32) -> JsValue = "cf_sys" "from_bool"

///|
fn wasm_from_int(v : Int32) -> JsValue = "cf_sys" "from_int"

///|
fn wasm_from_double(v : Double) -> JsValue = "cf_sys" "from_double"

///|
fn wasm_array_new() -> JsValue = "cf_sys" "array_new"

///|
fn wasm_array_push(arr : JsValue, v : JsValue) -> Unit = "cf_sys" "array_push"

///|
fn wasm_array_length(arr : JsValue) -> Int32 = "cf_sys" "array_length"

///|
fn wasm_array_get(arr : JsValue, index : Int32) -> JsValue = "cf_sys" "array_get"

///|
fn wasm_object_new() -> JsValue = "cf_sys" "object_new"

///|
fn wasm_object_set(obj : JsValue, key : String, value : JsValue) -> Unit =
  "cf_sys" "object_set"

///|
fn wasm_global_get(name : String) -> JsValue = "cf_sys" "global_get"

///|
fn wasm_json_parse(s : String) -> JsValue = "cf_sys" "json_parse"

///|
fn wasm_json_stringify(v : JsValue) -> String = "cf_sys" "json_stringify"

///|
fn wasm_has_error() -> Int32 = "cf_sys" "has_error"

///|
fn wasm_take_error() -> String = "cf_sys" "take_error"

///|
fn wasm_env_binding(name : String) -> JsValue = "cf_sys" "env_binding"

///|
fn wasm_cf_workers_export(name : String) -> JsValue = "cf_sys" "cf_workers_export"

///|
fn wasm_await_promise(call_id : Int32, p : JsPromise) -> Unit = "cf_sys" "await_promise"

///|
pub fn js_undefined() -> JsValue {
  wasm_js_undefined()
}

///|
pub fn js_null() -> JsValue {
  wasm_js_null()
}

///|
pub fn js_is_nullish(v : JsValue) -> Bool {
  wasm_is_nullish(v) != 0
}

///|
pub fn js_as_string(v : JsValue) -> String {
  wasm_as_string(v)
}

///|
pub fn js_as_bool(v : JsValue) -> Bool {
  wasm_as_bool(v) != 0
}

///|
pub fn js_as_double(v : JsValue) -> Double {
  wasm_as_double(v)
}

///|
pub fn js_as_int(v : JsValue) -> Int32 {
  wasm_as_int(v)
}

///|
pub fn js_from_string(s : String) -> JsValue {
  wasm_from_string(s)
}

///|
pub fn js_from_bool(b : Bool) -> JsValue {
  wasm_from_bool(if b { 1 } else { 0 })
}

///|
pub fn js_from_int(i : Int32) -> JsValue {
  wasm_from_int(i)
}

///|
pub fn js_from_double(d : Double) -> JsValue {
  wasm_from_double(d)
}

///|
fn js_array_new() -> JsValue {
  wasm_array_new()
}

///|
fn js_array_push(arr : JsValue, v : JsValue) -> Unit {
  wasm_array_push(arr, v)
}

///|
fn js_array_length(arr : JsValue) -> Int32 {
  wasm_array_length(arr)
}

///|
fn js_array_get(arr : JsValue, index : Int32) -> JsValue {
  wasm_array_get(arr, index)
}

///|
fn js_object_new() -> JsValue {
  wasm_object_new()
}

///|
fn js_object_set(obj : JsValue, key : String, value : JsValue) -> Unit {
  wasm_object_set(obj, key, value)
}

///|
fn check_sync_result(v : JsValue) -> JsValue raise CfError {
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  v
}

///|
pub fn json_to_js(j : Json) -> JsValue raise CfError {
  check_sync_result(wasm_json_parse(j.stringify()))
}

///|
pub fn js_to_json(v : JsValue) -> Json raise CfError {
  let raw = wasm_json_stringify(v)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  @json.parse(raw) catch {
    err => raise CfError("cf_sys JSON decode error: \{err}")
  }
}

///|
pub impl EnvLike for JsValue with get_binding_js(self, name) {
  let _ = self
  check_sync_result(wasm_env_binding(name))
}

///|
fn cf_workers_export(name : String) -> JsValue raise CfError {
  check_sync_result(wasm_cf_workers_export(name))
}

///|
fn cf_global_get(name : String) -> JsValue raise CfError {
  check_sync_result(wasm_global_get(name))
}

///|
priv struct PendingPromise {
  on_ok : (JsValue) -> Unit
  on_err : (CfError) -> Unit
}

///|
let pending_promises : Map[Int32, PendingPromise] = Map([])

///|
let next_promise_id : Ref[Int32] = { val: 1, }

///|
async fn[T, E : Error] cf_sys_suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
/// Single generic Promise -> CPS trampoline shared by ALL async `cf_sys` methods on WasmGC.
pub async fn await_promise(p : JsPromise) -> JsValue raise CfError {
  cf_sys_suspend(fn(on_ok, on_err) {
    let mut id = next_promise_id.val
    if id <= 0 {
      id = 1
    }
    while pending_promises.contains(id) {
      id = if id >= 2147483647 { 1 } else { id + 1 }
    }
    next_promise_id.val = if id >= 2147483647 { 1 } else { id + 1 }
    pending_promises.set(id, { on_ok, on_err })
    wasm_await_promise(id, p)
  })
}

///|
/// Called by the JS host (`mf_cf_sys_resolve`) when a `JsPromise` settles on WasmGC.
pub fn resolve_promise(call_id : Int32, ok : Int32, val : JsValue) -> Unit {
  match pending_promises.get(call_id) {
    Some(entry) => {
      pending_promises.remove(call_id)
      if ok != 0 {
        (entry.on_ok)(val)
      } else {
        (entry.on_err)(CfError(wasm_as_string(val)))
      }
    }
    None => ()
  }
}
