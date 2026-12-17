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
    Some(msg) => raise CfError(msg)
    None => res
  }
}

///|
extern "js" fn js_bytes_to_stream(b : Bytes) -> ReadableStream =
  #| (b) => {
  #|   const bytes = b instanceof Uint8Array ? b.slice() : new Uint8Array(b);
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
/// Internal bridge helper (only active on `wasm-gc`).
pub fn readable_stream_to_handle(
  _stream : ReadableStream,
) -> Int32 raise CfError {
  raise CfError("readable_stream_to_handle is only supported on wasm-gc")
}

///|
/// Internal bridge helper (only active on `wasm-gc`).
pub fn readable_stream_from_handle(
  _handle : Int32,
) -> ReadableStream raise CfError {
  raise CfError("readable_stream_from_handle is only supported on wasm-gc")
}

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
fn cf_sys_run_async(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
extern "js" fn js_tracing_enter_span_sync(
  self : Tracing,
  name : String,
  cb : (JsValue) -> JsValue,
) -> JsValue =
  #| (self, name, cb) => {
  #|   try {
  #|     self.enterSpan(name, (span) => {
  #|       const err = cb(span);
  #|       if (err !== null && err !== undefined) {
  #|         throw new Error(String(err));
  #|       }
  #|     });
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e && e.message ? String(e.message) : String(e) };
  #|   }
  #| }

///|
extern "js" fn js_tracing_enter_span_async(
  self : Tracing,
  name : String,
  starter : (JsValue, () -> Unit, (String) -> Unit) -> Unit,
) -> JsValue =
  #| (self, name, starter) => {
  #|   try {
  #|     const p = Promise.resolve(
  #|       self.enterSpan(name, (span) => {
  #|         return new Promise((resolve, reject) => {
  #|           starter(span, () => resolve(undefined), (msg) => reject(new Error(msg)));
  #|         });
  #|       }),
  #|     );
  #|     return { ok: true, value: p };
  #|   } catch (e) {
  #|     return { ok: false, error: e && e.message ? String(e.message) : String(e) };
  #|   }
  #| }

///|
extern "js" fn js_tracing_with_active_span_sync(
  self : Tracing,
  span : Span,
  cb : () -> JsValue,
) -> JsValue =
  #| (self, span, cb) => {
  #|   try {
  #|     self.withActiveSpan(span, () => {
  #|       const err = cb();
  #|       if (err !== null && err !== undefined) {
  #|         throw new Error(String(err));
  #|       }
  #|     });
  #|     return { ok: true, value: undefined };
  #|   } catch (e) {
  #|     return { ok: false, error: e && e.message ? String(e.message) : String(e) };
  #|   }
  #| }

///|
extern "js" fn js_tracing_with_active_span_async(
  self : Tracing,
  span : Span,
  starter : (() -> Unit, (String) -> Unit) -> Unit,
) -> JsValue =
  #| (self, span, starter) => {
  #|   try {
  #|     const p = Promise.resolve(
  #|       self.withActiveSpan(span, () => {
  #|         return new Promise((resolve, reject) => {
  #|           starter(() => resolve(undefined), (msg) => reject(new Error(msg)));
  #|         });
  #|       }),
  #|     );
  #|     return { ok: true, value: p };
  #|   } catch (e) {
  #|     return { ok: false, error: e && e.message ? String(e.message) : String(e) };
  #|   }
  #| }

///|
extern "js" fn js_cast_promise(v : JsValue) -> JsPromise = #| (v) => v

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
  let env = js_tracing_enter_span_sync(self, name, fn(raw_span) {
    let val = f(Span::from_js_value(raw_span)) catch {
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
  let env = js_tracing_enter_span_async(self, name, fn(
    raw_span,
    on_ok,
    on_err,
  ) {
    cf_sys_run_async(async fn() noraise {
      let val = f(Span::from_js_value(raw_span)) catch {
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
  let env = js_tracing_with_active_span_sync(self, span, fn() {
    let val = f() catch {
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
  let env = js_tracing_with_active_span_async(self, span, fn(on_ok, on_err) {
    cf_sys_run_async(async fn() noraise {
      let val = f() catch {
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
      raise CfError(
        "Tracing::with_active_span_async callback did not produce a value",
      )
  }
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

///|
/// No-op on `--target js` (WasmGC uses this for re-entrant `cf_sys` callbacks).
pub fn invoke_callback(_cb_id : Int32, _arg : JsValue) -> JsValue {
  js_undefined()
}
