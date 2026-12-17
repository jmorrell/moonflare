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
fn wasm_bytes_from_latin1(s : String) -> JsValue = "cf_sys" "bytes_from_latin1"

///|
fn wasm_bytes_to_latin1(v : JsValue) -> String = "cf_sys" "bytes_to_latin1"

///|
fn wasm_bytes_to_stream(v : JsValue) -> ReadableStream = "cf_sys" "bytes_to_stream"

///|
fn wasm_stream_to_handle(s : ReadableStream) -> Int32 = "cf_sys" "stream_to_handle"

///|
fn wasm_handle_to_stream(id : Int32) -> ReadableStream = "cf_sys" "handle_to_stream"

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
pub fn js_from_bytes(b : Bytes) -> JsValue {
  let len = b.length()
  let buf = StringBuilder(capacity=len)
  for i = 0; i < len; i = i + 1 {
    buf.write_char(b[i].to_char())
  }
  wasm_bytes_from_latin1(buf.to_string())
}

///|
pub fn js_as_bytes(v : JsValue) -> Bytes raise CfError {
  let s = wasm_bytes_to_latin1(v)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  let units = s.code_units()
  let len = units.length()
  let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    buf[i] = units[i].to_byte()
  }
  Bytes::from_array(buf[:])
}

///|
/// Create a single-chunk Web `ReadableStream` from MoonBit `Bytes`.
pub fn ReadableStream::from_bytes(b : Bytes) -> ReadableStream {
  wasm_bytes_to_stream(js_from_bytes(b))
}

///|
/// Register a `cf_sys.ReadableStream` in the MoonFlare WasmGC handle table.
pub fn readable_stream_to_handle(
  stream : ReadableStream,
) -> Int32 raise CfError {
  let id = wasm_stream_to_handle(stream)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  id
}

///|
/// Look up a `cf_sys.ReadableStream` by its MoonFlare WasmGC handle ID.
pub fn readable_stream_from_handle(
  handle : Int32,
) -> ReadableStream raise CfError {
  let s = wasm_handle_to_stream(handle)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  s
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
fn wasm_settle_async_cb(cb_id : Int32, ok : Int32, err_msg : String) -> Unit = "cf_sys" "settle_async_cb"

///|
fn wasm_tracing_enter_span_sync(
  self : Tracing,
  name : String,
  cb_id : Int32,
) -> JsValue = "cf_sys" "tracing_enter_span_sync"

///|
fn wasm_tracing_enter_span_async(
  self : Tracing,
  name : String,
  cb_id : Int32,
) -> JsPromise = "cf_sys" "tracing_enter_span_async"

///|
fn wasm_tracing_with_active_span_sync(
  self : Tracing,
  span : Span,
  cb_id : Int32,
) -> JsValue = "cf_sys" "tracing_with_active_span_sync"

///|
fn wasm_tracing_with_active_span_async(
  self : Tracing,
  span : Span,
  cb_id : Int32,
) -> JsPromise = "cf_sys" "tracing_with_active_span_async"

///|
fn cf_sys_run_async(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
let pending_callbacks : Map[Int32, (JsValue) -> JsValue] = Map([])

///|
let next_callback_id : Ref[Int32] = { val: 1, }

///|
fn register_callback(cb : (JsValue) -> JsValue) -> Int32 {
  let mut id = next_callback_id.val
  if id <= 0 {
    id = 1
  }
  while pending_callbacks.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_callback_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  pending_callbacks.set(id, cb)
  id
}

///|
/// Called by the JS host (`mf_cf_sys_invoke_cb`) to invoke a re-entrant callback on WasmGC.
pub fn invoke_callback(cb_id : Int32, arg : JsValue) -> JsValue {
  match pending_callbacks.get(cb_id) {
    Some(cb) => {
      pending_callbacks.remove(cb_id)
      cb(arg)
    }
    None => js_from_string("Unknown cf_sys callback id: \{cb_id}")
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
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let cb_id = register_callback(fn(raw_span) {
    let val = f(Span::from_js_value(raw_span)) catch {
      e => {
        err_ref.val = Some(e)
        return js_from_string("\{e}")
      }
    }
    result_ref.val = Some(val)
    js_undefined()
  })
  let raw = wasm_tracing_enter_span_sync(self, name, cb_id)
  pending_callbacks.remove(cb_id)
  match err_ref.val {
    Some(e) => {
      if wasm_has_error() != 0 {
        let _ = wasm_take_error()
      }
      raise e
    }
    None => ()
  }
  let _ = check_sync_result(raw)
  match result_ref.val {
    Some(v) => v
    None => raise CfError("Tracing::enter_span callback did not produce a value")
  }
}

///|
/// Enter a scoped async span (`tracing.enterSpan(name, async (span) => ...)`),
/// keeping the span active across awaits and ending it when `f` resolves or raises.
pub async fn[T] Tracing::enter_span_async(
  self : Tracing,
  name : String,
  f : async (Span) -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let cb_id_box : Ref[Int32] = { val: 0, }
  let cb_id = register_callback(fn(raw_span) {
    let id = cb_id_box.val
    cf_sys_run_async(async fn() noraise {
      let val = f(Span::from_js_value(raw_span)) catch {
        e => {
          err_ref.val = Some(e)
          wasm_settle_async_cb(id, 0, "\{e}")
          return
        }
      }
      result_ref.val = Some(val)
      wasm_settle_async_cb(id, 1, "")
    })
    js_undefined()
  })
  cb_id_box.val = cb_id
  let promise = wasm_tracing_enter_span_async(self, name, cb_id)
  if wasm_has_error() != 0 {
    pending_callbacks.remove(cb_id)
    raise CfError(wasm_take_error())
  }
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
      raise CfError("Tracing::enter_span_async callback did not produce a value")
  }
}

///|
/// Run a synchronous function with `span` set as the active span (`tracing.withActiveSpan`).
pub fn[T] Tracing::with_active_span(
  self : Tracing,
  span : Span,
  f : () -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let cb_id = register_callback(fn(_unused) {
    let val = f() catch {
      e => {
        err_ref.val = Some(e)
        return js_from_string("\{e}")
      }
    }
    result_ref.val = Some(val)
    js_undefined()
  })
  let raw = wasm_tracing_with_active_span_sync(self, span, cb_id)
  pending_callbacks.remove(cb_id)
  match err_ref.val {
    Some(e) => {
      if wasm_has_error() != 0 {
        let _ = wasm_take_error()
      }
      raise e
    }
    None => ()
  }
  let _ = check_sync_result(raw)
  match result_ref.val {
    Some(v) => v
    None =>
      raise CfError("Tracing::with_active_span callback did not produce a value")
  }
}

///|
/// Run an async function with `span` set as the active span (`tracing.withActiveSpan`).
pub async fn[T] Tracing::with_active_span_async(
  self : Tracing,
  span : Span,
  f : async () -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let cb_id_box : Ref[Int32] = { val: 0, }
  let cb_id = register_callback(fn(_unused) {
    let id = cb_id_box.val
    cf_sys_run_async(async fn() noraise {
      let val = f() catch {
        e => {
          err_ref.val = Some(e)
          wasm_settle_async_cb(id, 0, "\{e}")
          return
        }
      }
      result_ref.val = Some(val)
      wasm_settle_async_cb(id, 1, "")
    })
    js_undefined()
  })
  cb_id_box.val = cb_id
  let promise = wasm_tracing_with_active_span_async(self, span, cb_id)
  if wasm_has_error() != 0 {
    pending_callbacks.remove(cb_id)
    raise CfError(wasm_take_error())
  }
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
      raise CfError(
        "Tracing::with_active_span_async callback did not produce a value",
      )
  }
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
