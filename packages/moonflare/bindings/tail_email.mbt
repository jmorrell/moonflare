///|
extern "js" fn js_tail_timestamp_ms(event : @runtime.JsAny) -> Double =
  #| (e) => {
  #|   if (!e || typeof e !== "object") return 0;
  #|   const v =
  #|     e.eventTimestamp !== undefined && e.eventTimestamp !== null
  #|       ? e.eventTimestamp
  #|       : e.event_timestamp !== undefined && e.event_timestamp !== null
  #|         ? e.event_timestamp
  #|         : e.timestamp;
  #|   if (v instanceof Date) return v.getTime();
  #|   if (typeof v === "number") return v;
  #|   if (typeof v === "string") {
  #|     const parsed = Date.parse(v);
  #|     if (!Number.isNaN(parsed)) return parsed;
  #|     const num = Number(v);
  #|     return Number.isNaN(num) ? 0 : num;
  #|   }
  #|   return 0;
  #| }

///|
extern "js" fn js_tail_script_name(event : @runtime.JsAny) -> @runtime.JsAny =
  #| (e) => {
  #|   if (!e || typeof e !== "object") return null;
  #|   const v =
  #|     e.scriptName !== undefined && e.scriptName !== null
  #|       ? e.scriptName
  #|       : e.script_name !== undefined && e.script_name !== null
  #|         ? e.script_name
  #|         : null;
  #|   return v === null ? null : String(v);
  #| }

///|
fn js_trace_logs_prop(obj : @runtime.JsAny) -> Array[@cf_sys.TraceLog] {
  let raw = @js_ffi.js_obj_prop(obj, "logs")
  let out : Array[@cf_sys.TraceLog] = []
  let len = @js_ffi.js_array_len(raw)
  for i = 0; i < len; i = i + 1 {
    let entry = @js_ffi.js_array_get(raw, i)
    let log : @cf_sys.TraceLog = @cf_sys.TraceLog::from_js_value(entry) catch {
      _ =>
        {
          timestamp: js_prop_int64_or(entry, "timestamp", 0L).to_double(),
          level: js_prop_str_or(entry, "level", ""),
          message: @js_ffi.js_obj_prop(entry, "message"),
          error_info: None,
        }
    }
    out.push(log)
  }
  out
}

///|
fn js_trace_exceptions_prop(
  obj : @runtime.JsAny,
) -> Array[@cf_sys.TraceException] {
  let raw = @js_ffi.js_obj_prop(obj, "exceptions")
  let out : Array[@cf_sys.TraceException] = []
  let len = @js_ffi.js_array_len(raw)
  for i = 0; i < len; i = i + 1 {
    let entry = @js_ffi.js_array_get(raw, i)
    let exc : @cf_sys.TraceException = @cf_sys.TraceException::from_js_value(
      entry,
    ) catch {
      _ => {
        let raw_stack = @js_ffi.js_obj_prop(entry, "stack")
        let stack = if @js_ffi.js_is_nullish(raw_stack) {
          None
        } else {
          Some(@js_ffi.js_as_string(raw_stack))
        }
        {
          timestamp: js_prop_int64_or(entry, "timestamp", 0L).to_double(),
          message: js_prop_str_or(entry, "message", ""),
          name: js_prop_str_or(entry, "name", ""),
          stack,
        }
      }
    }
    out.push(exc)
  }
  out
}

///|
pub fn on_tail(
  handler : async (
    Array[TailEvent],
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> Unit raise Error,
) -> Unit {
  register_js_tail(async fn(raw_events, env, ctx) {
    let events : Array[TailEvent] = []
    let len = @js_ffi.js_array_len(raw_events)
    for i = 0; i < len; i = i + 1 {
      let item = @js_ffi.js_array_get(raw_events, i)
      let script_name = match js_tail_script_name(item) {
        v =>
          if @js_ffi.js_is_nullish(v) {
            None
          } else {
            Some(@js_ffi.js_as_string(v))
          }
      }
      let outcome = js_prop_str_or(item, "outcome", "")
      let event_timestamp = js_tail_timestamp_ms(item).to_int64()
      let logs = js_trace_logs_prop(item)
      let exceptions = js_trace_exceptions_prop(item)
      events.push({
        script_name,
        outcome,
        event_timestamp,
        logs,
        exceptions,
        raw: item,
      })
    }
    handler(events, env, ctx)
  })
}

///|
extern "js" fn js_email_headers_pairs(msg : @runtime.JsAny) -> @runtime.JsAny =
  #| (m) => {
  #|   const h = m && m.headers;
  #|   const out = [];
  #|   if (!h) return out;
  #|   if (typeof h.entries === "function") {
  #|     for (const [k, v] of h.entries()) out.push([String(k), String(v)]);
  #|     return out;
  #|   }
  #|   if (Array.isArray(h)) {
  #|     for (const entry of h) {
  #|       if (Array.isArray(entry) && entry.length >= 2) {
  #|         out.push([String(entry[0]), String(entry[1])]);
  #|       } else if (entry && typeof entry === "object") {
  #|         const k = entry.k ?? entry.key ?? entry.name;
  #|         const v = entry.v ?? entry.value;
  #|         if (k !== undefined) out.push([String(k), String(v ?? "")]);
  #|       }
  #|     }
  #|     return out;
  #|   }
  #|   if (typeof h.forEach === "function") {
  #|     h.forEach((v, k) => out.push([String(k), String(v)]));
  #|     return out;
  #|   }
  #|   if (typeof h === "object") {
  #|     for (const [k, v] of Object.entries(h)) {
  #|       if (v !== undefined && v !== null) out.push([String(k), String(v)]);
  #|     }
  #|   }
  #|   return out;
  #| }

///|
fn js_email_headers(msg : @runtime.JsAny) -> Array[(String, String)] {
  let pairs = js_email_headers_pairs(msg)
  let out : Array[(String, String)] = []
  let len = @js_ffi.js_array_len(pairs)
  for i = 0; i < len; i = i + 1 {
    let pair = @js_ffi.js_array_get(pairs, i)
    out.push((
      @js_ffi.js_as_string(@js_ffi.js_array_get(pair, 0)),
      @js_ffi.js_as_string(@js_ffi.js_array_get(pair, 1)),
    ))
  }
  out
}

///|
extern "js" fn js_email_raw_bytes(msg : @runtime.JsAny) -> @runtime.JsAny =
  #| (m) => Promise.resolve().then(async () => {
  #|   const raw = m && m.raw;
  #|   if (raw === null || raw === undefined) return new Uint8Array(0);
  #|   if (raw instanceof Uint8Array) return raw;
  #|   if (raw instanceof ArrayBuffer) return new Uint8Array(raw);
  #|   if (ArrayBuffer.isView(raw)) {
  #|     return new Uint8Array(raw.buffer, raw.byteOffset, raw.byteLength);
  #|   }
  #|   if (typeof raw === "string") return new TextEncoder().encode(raw);
  #|   const buf = await new Response(raw).arrayBuffer();
  #|   return new Uint8Array(buf);
  #| })

///|
extern "js" fn js_email_apply(
  msg : @runtime.JsAny,
  reject : @runtime.JsAny,
  forward : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (m, reject, forward) => Promise.resolve().then(async () => {
  #|   if (!m) return;
  #|   if (reject !== null && reject !== undefined && typeof m.setReject === "function") {
  #|     m.setReject(String(reject));
  #|   }
  #|   if (forward !== null && forward !== undefined && typeof m.forward === "function") {
  #|     await m.forward(String(forward));
  #|   }
  #| })

///|
pub fn on_email(
  handler : async (
    EmailMessage,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> Unit raise Error,
) -> Unit {
  register_js_email(async fn(raw_msg, env, ctx) {
    let raw_bytes = @js_ffi.js_as_bytes(
      @runtime.await_js(js_email_raw_bytes(raw_msg)),
    )
    let raw_size = js_prop_int_or(raw_msg, "rawSize", raw_bytes.length())
    let msg : EmailMessage = {
      from: js_prop_str_or(raw_msg, "from", ""),
      to: js_prop_str_or(raw_msg, "to", ""),
      headers: js_email_headers(raw_msg),
      raw: raw_bytes,
      raw_size,
      reject_reason: None,
      forward_to: None,
    }
    handler(msg, env, ctx)
    let reject_arg = match msg.reject_reason {
      Some(reason) => @js_ffi.js_str(reason)
      None => @js_ffi.js_undefined()
    }
    let forward_arg = match msg.forward_to {
      Some(rcpt) => @js_ffi.js_str(rcpt)
      None => @js_ffi.js_undefined()
    }
    let _ = @runtime.await_js(js_email_apply(raw_msg, reject_arg, forward_arg))
    ()
  })
}
