///|
extern "js" fn js_tail_timestamp_ms(event : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (e) => {
  #|   if (!e || typeof e !== "object") return null;
  #|   const v = e.eventTimestamp ?? e.event_timestamp ?? e.timestamp;
  #|   if (v === null || v === undefined) return null;
  #|   if (v instanceof Date) {
  #|     const t = v.getTime();
  #|     return Number.isNaN(t) ? null : t;
  #|   }
  #|   if (typeof v === "number") return Number.isFinite(v) ? v : null;
  #|   if (typeof v === "string") {
  #|     const parsed = Date.parse(v);
  #|     if (!Number.isNaN(parsed)) return parsed;
  #|     const num = Number(v);
  #|     return Number.isFinite(num) ? num : null;
  #|   }
  #|   return null;
  #| }

///|
extern "js" fn js_tail_opt_int(
  event : @cf_sys.JsValue,
  camel : String,
  snake : String,
) -> @cf_sys.JsValue =
  #| (e, camel, snake) => {
  #|   if (!e || typeof e !== "object") return null;
  #|   const v = e[camel] ?? e[snake];
  #|   if (typeof v !== "number" || !Number.isFinite(v)) return null;
  #|   return Math.trunc(v);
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
  handler : async (Array[TailEvent], Env, ExecutionContext) -> Unit raise Error,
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
      let raw_sv = @cf_sys.js_object_get(item, "scriptVersion")
      let raw_sv2 = if @cf_sys.js_is_nullish(raw_sv) {
        @cf_sys.js_object_get(item, "script_version")
      } else {
        raw_sv
      }
      let script_version : @cf_sys.ScriptVersion? = if @cf_sys.js_is_nullish(
          raw_sv2,
        ) {
        None
      } else {
        Some(@cf_sys.ScriptVersion::from_js_value(raw_sv2)) catch {
          _ => None
        }
      }
      let raw_ep = @cf_sys.js_object_get(item, "entrypoint")
      let entrypoint = if @cf_sys.js_is_nullish(raw_ep) {
        None
      } else {
        Some(@cf_sys.js_as_string(raw_ep))
      }
      let raw_ts = js_tail_timestamp_ms(item)
      let event_timestamp = if @cf_sys.js_is_nullish(raw_ts) {
        None
      } else {
        Some(@cf_sys.js_as_double(raw_ts).to_int64())
      }
      let raw_cpu = js_tail_opt_int(item, "cpuTime", "cpu_time")
      let cpu_time : Int32? = if @cf_sys.js_is_nullish(raw_cpu) {
        None
      } else {
        Some(@cf_sys.js_as_int(raw_cpu))
      }
      let raw_wall = js_tail_opt_int(item, "wallTime", "wall_time")
      let wall_time : Int32? = if @cf_sys.js_is_nullish(raw_wall) {
        None
      } else {
        Some(@cf_sys.js_as_int(raw_wall))
      }
      let truncated = js_prop_bool_or(item, "truncated", false)
      events.push({
        script_name,
        script_version,
        entrypoint,
        outcome: js_prop_str_or(item, "outcome", ""),
        event_timestamp,
        cpu_time,
        wall_time,
        truncated,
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
extern "js" fn js_email_set_reject(
  msg : @cf_sys.JsValue,
  reason : String,
) -> Unit =
  #| (m, reason) => {
  #|   if (m && typeof m.setReject === "function") {
  #|     m.setReject(reason);
  #|   }
  #| }

///|
extern "js" fn js_email_forward(
  msg : @cf_sys.JsValue,
  rcpt_to : String,
  header_pairs : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (m, rcptTo, headerPairs) => {
  #|   try {
  #|     if (!m || typeof m.forward !== "function") {
  #|       return Promise.reject(new Error("[moonflare] EmailMessage does not implement forward()"));
  #|     }
  #|     if (headerPairs !== undefined) {
  #|       const headers = new Headers();
  #|       for (let i = 0; i < headerPairs.length; i++) {
  #|         headers.append(headerPairs[i][0], headerPairs[i][1]);
  #|       }
  #|       return Promise.resolve(m.forward(rcptTo, headers));
  #|     }
  #|     return Promise.resolve(m.forward(rcptTo));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_email_reply(
  msg : @cf_sys.JsValue,
  reply_msg : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (m, replyMsg) => {
  #|   try {
  #|     if (!m || typeof m.reply !== "function") {
  #|       return Promise.reject(new Error("[moonflare] EmailMessage does not implement reply()"));
  #|     }
  #|     return Promise.resolve(m.reply(replyMsg));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
async fn email_raw_bytes_from_cf(
  fm : @cf_sys.ForwardableEmailMessage,
) -> Bytes raise @cf_sys.CfError {
  let raw_val = @cf_sys.js_object_get(fm.as_js_value(), "raw")
  if @cf_sys.js_is_nullish(raw_val) {
    return b""
  }
  let direct : Bytes? = Some(@cf_sys.js_as_bytes(raw_val)) catch { _ => None }
  match direct {
    Some(b) => b
    None => {
      let resp = @cf_sys.Response::new(body=raw_val)
      resp.array_buffer()
    }
  }
}

///|
/// Return the raw MIME message stream (`message.raw`) lazily without eagerly
/// buffering the body in memory.
pub fn EmailMessage::raw_stream(self : EmailMessage) -> @http.ReadableStream {
  match self.cached_raw_bytes {
    Some(b) => @http.ReadableStream::from_bytes(b)
    None =>
      match self.raw_message {
        Some(fm) => {
          let raw_val = @cf_sys.js_object_get(fm.as_js_value(), "raw")
          if @cf_sys.js_is_nullish(raw_val) {
            @http.ReadableStream::from_bytes(b"")
          } else {
            let direct : Bytes? = Some(@cf_sys.js_as_bytes(raw_val)) catch {
              _ => None
            }
            match direct {
              Some(b) => @http.ReadableStream::from_bytes(b)
              None => @http.ReadableStream::from_js_value(raw_val)
            }
          }
        }
        None =>
          @http.ReadableStream::from_bytes(self.fallback_raw.unwrap_or(b""))
      }
  }
}

///|
/// Lazily read the raw MIME message body (`message.raw`) into `Bytes` and cache
/// the result. Handlers that reject or route purely on `from`/`to`/`headers`
/// never consume `message.raw`.
pub async fn EmailMessage::raw_bytes(
  self : EmailMessage,
) -> Bytes raise @cf_sys.CfError {
  match self.cached_raw_bytes {
    Some(b) => b
    None =>
      match self.raw_message {
        Some(fm) => {
          let bytes = email_raw_bytes_from_cf(fm)
          self.cached_raw_bytes = Some(bytes)
          bytes
        }
        None => {
          let bytes = self.fallback_raw.unwrap_or(b"")
          self.cached_raw_bytes = Some(bytes)
          bytes
        }
      }
  }
}

///|
/// Immediately reject this email message via native `message.setReject(reason)`.
pub fn EmailMessage::set_reject(self : EmailMessage, reason : String) -> Unit {
  match self.raw_message {
    Some(fm) => js_email_set_reject(fm.as_js_value(), reason)
    None => ()
  }
}

///|
/// Forward this email message directly via `await message.forward(rcptTo, headers)`.
/// May be called multiple times to forward to multiple verified recipients.
pub async fn EmailMessage::forward(
  self : EmailMessage,
  rcpt_to : String,
  headers? : &@http.ToHeaders,
) -> Unit raise @cf_sys.CfError {
  match self.raw_message {
    Some(fm) => {
      let pairs_js = match headers {
        Some(h) => @cf_sys.headers_init_to_js(h.to_header_pairs())
        None => @cf_sys.js_undefined()
      }
      let _ = @cf_sys.await_promise(
        js_email_forward(fm.as_js_value(), rcpt_to, pairs_js),
      )
      ()
    }
    None =>
      raise @cf_sys.CfError::from_message(
        "[moonflare] EmailMessage::forward requires a native ForwardableEmailMessage",
      )
  }
}

///|
/// Reply to the sender via `await message.reply(replyMessage)`.
pub async fn EmailMessage::reply(
  self : EmailMessage,
  reply_message : @cf_sys.EmailMessage,
) -> Unit raise @cf_sys.CfError {
  match self.raw_message {
    Some(fm) => {
      let _ = @cf_sys.await_promise(
        js_email_reply(fm.as_js_value(), reply_message.as_js_value()),
      )
      ()
    }
    None =>
      raise @cf_sys.CfError::from_message(
        "[moonflare] EmailMessage::reply requires a native ForwardableEmailMessage",
      )
  }
}

///|
pub fn on_email(
  handler : async (EmailMessage, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  register_js_event("email", async fn(raw_msg, env, ctx) {
    let fm = @cf_sys.ForwardableEmailMessage::from_js_value(raw_msg)
    let raw_size = match (Some(fm.raw_size()) catch { _ => None }) {
      Some(n) => n.to_int()
      None => 0
    }
    let msg : EmailMessage = {
      from: fm.from() catch {
        _ => ""
      },
      to: fm.to() catch {
        _ => ""
      },
      headers: email_headers_from_cf(fm),
      raw_size,
      raw_message: Some(fm),
      fallback_raw: None,
      cached_raw_bytes: None,
    }
    handler(msg, env, ctx)
  })
}
