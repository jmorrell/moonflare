///|
extern "js" fn js_queue_timestamp_ms(msg : @runtime.JsAny) -> Double =
  #| (m) => {
  #|   const ts = m && m.timestamp;
  #|   if (ts instanceof Date) return ts.getTime();
  #|   return typeof ts === "number" ? ts : 0;
  #| }

///|
extern "js" fn js_queue_body_bytes(msg : @runtime.JsAny) -> @runtime.JsAny =
  #| (m) => {
  #|   const b = m && m.body;
  #|   if (b instanceof Uint8Array) return b;
  #|   if (b instanceof ArrayBuffer) return new Uint8Array(b);
  #|   if (ArrayBuffer.isView(b)) {
  #|     return new Uint8Array(b.buffer, b.byteOffset, b.byteLength);
  #|   }
  #|   return null;
  #| }

///|
extern "js" fn js_queue_ack_all(batch : @runtime.JsAny) -> Unit =
  #| (b) => { if (typeof b.ackAll === "function") b.ackAll(); }

///|
extern "js" fn js_queue_retry_all(batch : @runtime.JsAny) -> Unit =
  #| (b) => { if (typeof b.retryAll === "function") b.retryAll(); }

///|
extern "js" fn js_queue_ack_id(batch : @runtime.JsAny, id : String) -> Unit =
  #| (b, id) => {
  #|   const msgs = Array.isArray(b.messages) ? b.messages : [];
  #|   let found = null;
  #|   for (const m of msgs) {
  #|     if (m && String(m.id) === id) { found = m; break; }
  #|   }
  #|   if (found && typeof found.ack === "function") {
  #|     found.ack();
  #|   } else if (typeof b.ack === "function") {
  #|     b.ack(found || id);
  #|   }
  #| }

///|
extern "js" fn js_queue_retry_id(
  batch : @runtime.JsAny,
  id : String,
  delay : @runtime.JsAny,
) -> Unit =
  #| (b, id, delay) => {
  #|   const msgs = Array.isArray(b.messages) ? b.messages : [];
  #|   let found = null;
  #|   for (const m of msgs) {
  #|     if (m && String(m.id) === id) { found = m; break; }
  #|   }
  #|   const opts = delay != null ? { delaySeconds: delay } : undefined;
  #|   if (found && typeof found.retry === "function") {
  #|     if (opts) found.retry(opts);
  #|     else found.retry();
  #|   } else if (typeof b.retry === "function") {
  #|     if (opts) b.retry(found || id, opts);
  #|     else b.retry(found || id);
  #|   }
  #| }

///|
pub fn on_queue(
  handler : async (MessageBatch, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  register_js_queue(async fn(raw_batch, env, ctx) {
    let queue_name = js_prop_str_or(raw_batch, "queue", "")
    let raw_msgs = @js_ffi.js_obj_prop(raw_batch, "messages")
    let messages : Array[QueueMessage] = []
    let len = @js_ffi.js_array_len(raw_msgs)
    for i = 0; i < len; i = i + 1 {
      let item = @js_ffi.js_array_get(raw_msgs, i)
      let raw_body = @js_ffi.js_obj_prop(item, "body")
      let raw_body_bytes = js_queue_body_bytes(item)
      let (body, body_bytes) : (Json, Bytes?) = if @js_ffi.js_is_nullish(
          raw_body_bytes,
        ) {
        (@runtime.js_val_to_json(raw_body), None)
      } else {
        (Json::null(), Some(@js_ffi.js_as_bytes(raw_body_bytes)))
      }
      messages.push({
        id: js_prop_str_or(item, "id", ""),
        timestamp_ms: js_queue_timestamp_ms(item).to_int64(),
        attempts: js_prop_int_or(item, "attempts", 0),
        body,
        body_bytes,
        raw_body,
      })
    }
    let batch = MessageBatch::new(queue_name, messages)
    handler(batch, env, ctx)
    // Match WasmGC (`runtime-js/shim.mjs`) sequential execution: execute
    // batch-level and per-message actions independently in identical order so
    // combining `ack`/`retry` with `ack_all`/`retry_all` behaves identically
    // across JS and WasmGC.
    if batch.ack_all_flag {
      js_queue_ack_all(raw_batch)
    }
    if batch.retry_all_flag {
      js_queue_retry_all(raw_batch)
    }
    for id in batch.acks {
      js_queue_ack_id(raw_batch, id)
    }
    for r in batch.retries {
      let (id, delay_seconds) = r
      let delay_arg = match delay_seconds {
        Some(d) => @js_ffi.js_int(d)
        None => @js_ffi.js_undefined()
      }
      js_queue_retry_id(raw_batch, id, delay_arg)
    }
  })
}
