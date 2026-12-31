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
fn wasm_bigint_from_string(s : String) -> JsValue = "cf_sys" "bigint_from_string"

///|
fn wasm_int64_to_string(v : JsValue) -> String = "cf_sys" "int64_to_string"

///|
fn wasm_date_from_js_value(v : JsValue) -> JsDate = "cf_sys" "date_from_js_value"

///|
fn wasm_date_as_value(d : JsDate) -> JsValue = "cf_sys" "identity"

///|
fn wasm_date_from_epoch_ms(ms : Double) -> JsDate = "cf_sys" "date_from_epoch_ms"

///|
fn wasm_date_epoch_ms(d : JsDate) -> Double = "cf_sys" "date_epoch_ms"

///|
fn wasm_date_to_iso_string(d : JsDate) -> String = "cf_sys" "date_to_iso_string"

///|
fn wasm_is_double_array_source(v : JsValue) -> Int32 = "cf_sys" "is_double_array_source"

///|
fn wasm_object_keys(v : JsValue) -> JsValue = "cf_sys" "object_keys"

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
fn wasm_object_get(obj : JsValue, key : String) -> JsValue =
  "cf_sys" "object_get"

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
fn wasm_js_binding(env : JsValue, name : String) -> JsValue = "cf_sys" "js_binding"

///|
fn wasm_cf_workers_export(name : String) -> JsValue = "cf_sys" "cf_workers_export"

///|
fn wasm_wait_until_promise(p : JsPromise) -> JsValue = "cf_sys" "wait_until_promise"

///|
fn wasm_wait_until_start(cb_id : Int32) -> JsValue = "cf_sys" "wait_until_start"

///|
fn wasm_with_workers_scope_sync(
  export_name : String,
  arg1 : JsValue,
  arg2 : JsValue,
  arity : Int32,
  cb_id : Int32,
) -> JsValue = "cf_sys" "with_workers_scope_sync"

///|
fn wasm_with_workers_scope_async(
  export_name : String,
  arg1 : JsValue,
  arg2 : JsValue,
  arity : Int32,
  cb_id : Int32,
) -> JsPromise = "cf_sys" "with_workers_scope_async"

///|
fn wasm_cast_rpc_target(v : JsValue) -> RpcTarget = "cf_sys" "identity"

///|
fn wasm_as_val_rpc_target(v : RpcTarget) -> JsValue = "cf_sys" "identity"

///|
fn wasm_cast_rpc_stub(v : JsValue) -> RpcStub = "cf_sys" "identity"

///|
fn wasm_as_val_rpc_stub(v : RpcStub) -> JsValue = "cf_sys" "identity"

///|
fn wasm_rpc_stub_new(target : JsValue) -> JsValue = "cf_sys" "rpc_stub_new"

///|
fn wasm_rpc_stub_dup(stub : RpcStub) -> JsValue = "cf_sys" "rpc_stub_dup"

///|
fn wasm_rpc_dispose(v : JsValue) -> JsValue = "cf_sys" "rpc_dispose"

///|
fn wasm_rpc_stub_call(
  stub : RpcStub,
  method_name : String,
  args : JsValue,
) -> JsPromise = "cf_sys" "rpc_stub_call"

///|
fn wasm_rpc_target_is_instance(v : JsValue) -> Int32 = "cf_sys" "rpc_target_is_instance"

///|
fn ffi_email_message_ctor_new(
  from : String,
  to : String,
  raw : JsValue,
) -> JsValue = "cf_sys" "EmailMessage_ctor_new"

///|
fn wasm_await_promise(call_id : Int32, p : JsPromise) -> Unit = "cf_sys" "await_promise"

///|
fn wasm_register_resolve(
  cb : FuncRef[(Int32, Int32, JsValue) -> Unit],
) -> Unit = "cf_sys" "register_resolve"

///|
fn wasm_register_invoke_cb(
  cb : FuncRef[(Int32, JsValue) -> JsValue],
) -> Unit = "cf_sys" "register_invoke_cb"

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
pub fn js_as_int(v : JsValue) -> Int {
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
pub fn js_from_int(i : Int) -> JsValue {
  wasm_from_int(i)
}

///|
pub fn js_from_double(d : Double) -> JsValue {
  wasm_from_double(d)
}

///|
fn js_bigint_from_string(s : String) -> JsValue {
  wasm_bigint_from_string(s)
}

///|
fn js_int64_to_string(v : JsValue) -> String raise CfError {
  let s = wasm_int64_to_string(v)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  s
}

///|
pub fn JsDate::from_js_value(v : JsValue) -> JsDate raise CfError {
  let d = wasm_date_from_js_value(v)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  d
}

///|
pub fn JsDate::as_js_value(self : JsDate) -> JsValue {
  wasm_date_as_value(self)
}

///|
pub fn JsDate::from_epoch_ms(ms : Double) -> JsDate {
  wasm_date_from_epoch_ms(ms)
}

///|
pub fn JsDate::epoch_ms(self : JsDate) -> Double {
  wasm_date_epoch_ms(self)
}

///|
pub fn JsDate::to_iso_string(self : JsDate) -> String {
  wasm_date_to_iso_string(self)
}

///|
fn js_is_double_array_source(v : JsValue) -> Bool {
  wasm_is_double_array_source(v) != 0
}

///|
fn js_object_keys(v : JsValue) -> JsValue {
  wasm_object_keys(v)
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
) -> Int raise CfError {
  let id = wasm_stream_to_handle(stream)
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  id
}

///|
/// Look up a `cf_sys.ReadableStream` by its MoonFlare WasmGC handle ID.
pub fn readable_stream_from_handle(
  handle : Int,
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
pub fn js_object_new() -> JsValue {
  wasm_object_new()
}

///|
pub fn js_object_set(obj : JsValue, key : String, value : JsValue) -> Unit {
  wasm_object_set(obj, key, value)
}

///|
pub fn js_object_get(obj : JsValue, key : String) -> JsValue {
  wasm_object_get(obj, key)
}

///|
fn check_sync_result(v : JsValue) -> JsValue raise CfError {
  if wasm_has_error() != 0 {
    raise CfError(wasm_take_error())
  }
  v
}

///|
fn unwrap_ffi_result(v : JsValue) -> JsValue raise CfError {
  check_sync_result(v)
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
  check_sync_result(wasm_js_binding(self, name))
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
let resolve_registered : Ref[Bool] = { val: false }

///|
fn ensure_resolve_registered() -> Unit {
  if !resolve_registered.val {
    resolve_registered.val = true
    wasm_register_resolve(fn(call_id, ok, val) {
      resolve_promise(call_id, ok, val)
    })
  }
}

///|
/// Single generic Promise -> CPS trampoline shared by ALL async `cf_sys` methods on WasmGC.
pub async fn await_promise(p : JsPromise) -> JsValue raise CfError {
  ensure_resolve_registered()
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
let active_async_cbs : Map[Int32, Unit] = Map([])

///|
let next_callback_id : Ref[Int32] = { val: 1, }

///|
fn alloc_callback_id() -> Int32 {
  let mut id = next_callback_id.val
  if id <= 0 {
    id = 1
  }
  while pending_callbacks.contains(id) || active_async_cbs.contains(id) {
    id = if id >= 2147483647 { 1 } else { id + 1 }
  }
  next_callback_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
let invoke_cb_registered : Ref[Bool] = { val: false }

///|
fn ensure_invoke_cb_registered() -> Unit {
  if !invoke_cb_registered.val {
    invoke_cb_registered.val = true
    wasm_register_invoke_cb(fn(cb_id, arg) { invoke_callback(cb_id, arg) })
  }
}

///|
fn register_callback(cb : (JsValue) -> JsValue) -> Int32 {
  ensure_invoke_cb_registered()
  let id = alloc_callback_id()
  pending_callbacks.set(id, cb)
  id
}

///|
/// Called by the JS host via registered FuncRef to invoke a re-entrant callback on WasmGC.
fn invoke_callback(cb_id : Int32, arg : JsValue) -> JsValue {
  match pending_callbacks.get(cb_id) {
    Some(cb) => {
      pending_callbacks.remove(cb_id)
      cb(arg)
    }
    None => js_from_string("Unknown cf_sys callback id: \{cb_id}")
  }
}

///|
/// Register a `JsPromise` with top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until_promise(promise : JsPromise) -> Unit raise CfError {
  let _ = check_sync_result(wasm_wait_until_promise(promise))
  ()
}

///|
/// Schedule background work via top-level `waitUntil` from `"cloudflare:workers"`
/// without needing an `ExecutionContext`.
pub fn wait_until(work : async () -> Unit noraise) -> Unit raise CfError {
  let cb_id_box : Ref[Int32] = { val: 0, }
  let cb_id = register_callback(fn(_unused) {
    let id = cb_id_box.val
    active_async_cbs.set(id, ())
    cf_sys_run_async(async fn() noraise {
      work()
      active_async_cbs.remove(id)
      wasm_settle_async_cb(id, 1, "")
    })
    js_undefined()
  })
  cb_id_box.val = cb_id
  errdefer pending_callbacks.remove(cb_id)
  let _ = check_sync_result(wasm_wait_until_start(cb_id))
  ()
}

///|
fn[T] run_scoped_sync(
  label : String,
  invoke : (Int32) -> JsValue,
  f : (JsValue) -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let cb_id = register_callback(fn(arg) {
    let val = f(arg) catch {
      e => {
        err_ref.val = Some(e)
        return js_from_string("\{e}")
      }
    }
    result_ref.val = Some(val)
    js_undefined()
  })
  let raw = invoke(cb_id)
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
    None => raise CfError("\{label} callback did not produce a value")
  }
}

///|
async fn[T] run_scoped_async(
  label : String,
  invoke : (Int32) -> JsPromise,
  f : async (JsValue) -> T raise Error,
) -> T raise Error {
  let result_ref : Ref[T?] = { val: None, }
  let err_ref : Ref[Error?] = { val: None, }
  let cb_id_box : Ref[Int32] = { val: 0, }
  let cb_id = register_callback(fn(arg) {
    let id = cb_id_box.val
    cf_sys_run_async(async fn() noraise {
      let val = f(arg) catch {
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
  let promise = invoke(cb_id)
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
    None => raise CfError("\{label} callback did not produce a value")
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
    fn(cb_id) { wasm_tracing_enter_span_sync(self, name, cb_id) },
    (raw) => f(Span::from_js_value(raw)),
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
    fn(cb_id) { wasm_tracing_enter_span_async(self, name, cb_id) },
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
    fn(cb_id) { wasm_tracing_with_active_span_sync(self, span, cb_id) },
    (_unused) => f(),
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
    fn(cb_id) { wasm_tracing_with_active_span_async(self, span, cb_id) },
    async fn(_unused) { f() },
  )
}

///|
/// Run a synchronous function with ambient `cloudflare:workers` `env` replaced by `new_env`.
pub fn[T] with_env(
  new_env : JsValue,
  f : () -> T raise Error,
) -> T raise Error {
  run_scoped_sync(
    "with_env",
    fn(cb_id) {
      wasm_with_workers_scope_sync("withEnv", new_env, js_undefined(), 1, cb_id)
    },
    (_unused) => f(),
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
    fn(cb_id) {
      wasm_with_workers_scope_async("withEnv", new_env, js_undefined(), 1, cb_id)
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
    fn(cb_id) {
      wasm_with_workers_scope_sync(
        "withExports",
        new_exports,
        js_undefined(),
        1,
        cb_id,
      )
    },
    (_unused) => f(),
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
    fn(cb_id) {
      wasm_with_workers_scope_async(
        "withExports",
        new_exports,
        js_undefined(),
        1,
        cb_id,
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
    fn(cb_id) {
      wasm_with_workers_scope_sync(
        "withEnvAndExports",
        new_env,
        new_exports,
        2,
        cb_id,
      )
    },
    (_unused) => f(),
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
    fn(cb_id) {
      wasm_with_workers_scope_async(
        "withEnvAndExports",
        new_env,
        new_exports,
        2,
        cb_id,
      )
    },
    async fn(_unused) { f() },
  )
}

///|
pub fn RpcTarget::from_js_value(v : JsValue) -> RpcTarget {
  wasm_cast_rpc_target(v)
}

///|
pub fn RpcTarget::as_js_value(self : RpcTarget) -> JsValue {
  wasm_as_val_rpc_target(self)
}

///|
pub fn RpcTarget::is_instance(v : JsValue) -> Bool {
  wasm_rpc_target_is_instance(v) != 0
}

///|
pub fn RpcTarget::dispose(self : RpcTarget) -> Unit raise CfError {
  let _ = check_sync_result(wasm_rpc_dispose(self.as_js_value()))
  ()
}

///|
pub fn RpcStub::from_js_value(v : JsValue) -> RpcStub {
  wasm_cast_rpc_stub(v)
}

///|
pub fn RpcStub::as_js_value(self : RpcStub) -> JsValue {
  wasm_as_val_rpc_stub(self)
}

///|
pub fn RpcStub::new(target : JsValue) -> RpcStub raise CfError {
  RpcStub::from_js_value(check_sync_result(wasm_rpc_stub_new(target)))
}

///|
pub fn RpcStub::dup(self : RpcStub) -> RpcStub raise CfError {
  RpcStub::from_js_value(check_sync_result(wasm_rpc_stub_dup(self)))
}

///|
pub fn RpcStub::dispose(self : RpcStub) -> Unit raise CfError {
  let _ = check_sync_result(wasm_rpc_dispose(self.as_js_value()))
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
  await_promise(wasm_rpc_stub_call(self, method_name, js_args))
}

///|
/// Called by the JS host via registered FuncRef when a `JsPromise` settles on WasmGC.
fn resolve_promise(call_id : Int32, ok : Int32, val : JsValue) -> Unit {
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
