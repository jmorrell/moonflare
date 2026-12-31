///|
extern "js" fn js_tail_timestamp_ms(event : @cf_sys.JsValue) -> Double =
  #| (e) => {
  #|   if (!e || typeof e !== "object") return 0;
  #|   const v = e.eventTimestamp ?? e.event_timestamp ?? e.timestamp;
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
fn js_trace_logs_prop(obj : @cf_sys.JsValue) -> Array[@cf_sys.TraceLog] {
  let raw = @cf_sys.js_object_get(obj, "logs")
  let len = @cf_sys.js_array_length(raw)
  let out : Array[@cf_sys.TraceLog] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    let entry = @cf_sys.js_array_get(raw, i)
    let log : @cf_sys.TraceLog = @cf_sys.TraceLog::from_js_value(entry) catch {
      _ =>
        {
          timestamp: js_prop_int64_or(entry, "timestamp", 0L).to_double(),
          level: js_prop_str_or(entry, "level", ""),
          message: @cf_sys.js_object_get(entry, "message"),
          error_info: None,
        }
    }
    out.push(log)
  }
  out
}

///|
fn js_trace_exceptions_prop(
  obj : @cf_sys.JsValue,
) -> Array[@cf_sys.TraceException] {
  let raw = @cf_sys.js_object_get(obj, "exceptions")
  let len = @cf_sys.js_array_length(raw)
  let out : Array[@cf_sys.TraceException] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    let entry = @cf_sys.js_array_get(raw, i)
    let exc : @cf_sys.TraceException = @cf_sys.TraceException::from_js_value(
      entry,
    ) catch {
      _ => {
        let raw_stack = @cf_sys.js_object_get(entry, "stack")
        let stack = if @cf_sys.js_is_nullish(raw_stack) {
          None
        } else {
          Some(@cf_sys.js_as_string(raw_stack))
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
  handler : async (Array[TailEvent], @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  register_js_event("tail", async fn(raw_events, env, ctx) {
    let len = @cf_sys.js_array_length(raw_events)
    let events : Array[TailEvent] = Array(capacity=len)
    for i = 0; i < len; i = i + 1 {
      let item = @cf_sys.js_array_get(raw_events, i)
      let sn = @cf_sys.js_object_get(item, "scriptName")
      let sn2 = if @cf_sys.js_is_nullish(sn) {
        @cf_sys.js_object_get(item, "script_name")
      } else {
        sn
      }
      let script_name = if @cf_sys.js_is_nullish(sn2) {
        None
      } else {
        Some(@cf_sys.js_as_string(sn2))
      }
      events.push({
        script_name,
        outcome: js_prop_str_or(item, "outcome", ""),
        event_timestamp: js_tail_timestamp_ms(item).to_int64(),
        logs: js_trace_logs_prop(item),
        exceptions: js_trace_exceptions_prop(item),
        raw: item,
      })
    }
    handler(events, env, ctx)
  })
}

///|
extern "js" fn js_email_headers_fallback(
  msg : @cf_sys.JsValue,
  push : (String, String) -> Unit,
) -> Unit =
  #| (m, push) => {
  #|   const h = m && m.headers;
  #|   if (!h) return;
  #|   if (typeof h.entries === "function") {
  #|     for (const [k, v] of h.entries()) push(String(k), String(v));
  #|   } else if (Array.isArray(h)) {
  #|     for (const entry of h) {
  #|       if (Array.isArray(entry) && entry.length >= 2) push(String(entry[0]), String(entry[1]));
  #|       else if (entry && typeof entry === "object") {
  #|         const k = entry.k ?? entry.key ?? entry.name;
  #|         const v = entry.v ?? entry.value;
  #|         if (k !== undefined) push(String(k), String(v ?? ""));
  #|       }
  #|     }
  #|   } else if (typeof h === "object") {
  #|     for (const [k, v] of Object.entries(h)) {
  #|       if (v !== undefined && v !== null) push(String(k), String(v));
  #|     }
  #|   }
  #| }

///|
fn email_headers_from_cf(
  fm : @cf_sys.ForwardableEmailMessage,
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let ok = try {
    let h = fm.headers()
    h.for_each(fn(v, k, _parent) { out.push((k, v)) })
    true
  } catch {
    _ => false
  }
  if !ok {
    js_email_headers_fallback(fm.as_js_value(), fn(k, v) { out.push((k, v)) })
  }
  out
}

///|
async fn email_raw_bytes_from_cf(
  fm : @cf_sys.ForwardableEmailMessage,
) -> Bytes raise @runtime.HostError {
  let raw_val = @cf_sys.js_object_get(fm.as_js_value(), "raw")
  if @cf_sys.js_is_nullish(raw_val) {
    return b""
  }
  let direct : Bytes? = Some(@cf_sys.js_as_bytes(raw_val)) catch { _ => None }
  match direct {
    Some(b) => b
    None => {
      let resp = @cf_sys.Response::new(body=raw_val) catch {
        err => raise to_host_err(err)
      }
      resp.array_buffer() catch {
        err => raise to_host_err(err)
      }
    }
  }
}

///|
pub fn on_email(
  handler : async (EmailMessage, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  register_js_event("email", async fn(raw_msg, env, ctx) {
    let fm = @cf_sys.ForwardableEmailMessage::from_js_value(raw_msg)
    let raw_bytes = email_raw_bytes_from_cf(fm)
    let raw_size = match (Some(fm.raw_size()) catch { _ => None }) {
      Some(n) => n.to_int()
      None => raw_bytes.length()
    }
    let msg : EmailMessage = {
      from: fm.from() catch {
        _ => ""
      },
      to: fm.to() catch {
        _ => ""
      },
      headers: email_headers_from_cf(fm),
      raw: raw_bytes,
      raw_size,
      raw_message: Some(fm),
      reject_reason: None,
      forward_to: None,
    }
    handler(msg, env, ctx)
    match msg.reject_reason {
      Some(reason) =>
        fm.set_reject(reason) catch {
          err => raise to_host_err(err)
        }
      None => ()
    }
    match msg.forward_to {
      Some(rcpt) => {
        let _ = fm.forward(rcpt) catch { err => raise to_host_err(err) }
      }
      None => ()
    }
  })
}
