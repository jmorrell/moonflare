///|
extern "js" fn js_queue_timestamp_ms(msg : @cf_sys.JsValue) -> Double =
  #| (m) => {
  #|   const ts = m && m.timestamp;
  #|   if (ts instanceof Date) return ts.getTime();
  #|   return typeof ts === "number" ? ts : 0;
  #| }

///|
extern "js" fn js_queue_ack_all(batch : @cf_sys.JsValue) -> Unit =
  #| (b) => { if (b && typeof b.ackAll === "function") b.ackAll(); }

///|
extern "js" fn js_queue_retry_all(
  batch : @cf_sys.JsValue,
  delay : @cf_sys.JsValue,
) -> Unit =
  #| (b, delay) => {
  #|   if (!b || typeof b.retryAll !== "function") return;
  #|   if (delay != null) b.retryAll({ delaySeconds: delay });
  #|   else b.retryAll();
  #| }

///|
extern "js" fn js_queue_ack_msg(
  batch : @cf_sys.JsValue,
  msg : @cf_sys.JsValue,
  id : String,
) -> Unit =
  #| (b, msg, id) => {
  #|   if (msg && typeof msg.ack === "function") msg.ack();
  #|   else if (b && typeof b.ack === "function") b.ack(msg || id);
  #| }

///|
extern "js" fn js_queue_retry_msg(
  batch : @cf_sys.JsValue,
  msg : @cf_sys.JsValue,
  id : String,
  delay : @cf_sys.JsValue,
) -> Unit =
  #| (b, msg, id, delay) => {
  #|   const opts = delay != null ? { delaySeconds: delay } : undefined;
  #|   if (msg && typeof msg.retry === "function") {
  #|     if (opts) msg.retry(opts); else msg.retry();
  #|   } else if (b && typeof b.retry === "function") {
  #|     if (opts) b.retry(msg || id, opts); else b.retry(msg || id);
  #|   }
  #| }

///|
pub fn on_queue(
  handler : async (MessageBatch, Env, ExecutionContext) -> Unit raise Error,
) -> Unit {
  register_js_event("queue", async fn(raw_batch, env, ctx) {
    let queue_name = js_prop_str_or(raw_batch, "queue", "")
    let raw_msgs = @cf_sys.js_object_get(raw_batch, "messages")
    let len = @cf_sys.js_array_length(raw_msgs)
    let messages : Array[QueueMessage] = Array(capacity=len)
    let msg_map : Map[String, @cf_sys.JsValue] = Map([], capacity=len)
    for i = 0; i < len; i = i + 1 {
      let item = @cf_sys.js_array_get(raw_msgs, i)
      let id = js_prop_str_or(item, "id", "")
      let raw_body = @cf_sys.js_object_get(item, "body")
      let binary_body : Bytes? = Some(@cf_sys.js_as_bytes(raw_body)) catch {
        _ => None
      }
      let (body, body_bytes) : (Json, Bytes?) = match binary_body {
        Some(b) => (Json::null(), Some(b))
        None => (@cf_sys.js_to_json_lossy(raw_body), None)
      }
      msg_map.set(id, item)
      messages.push({
        id,
        timestamp_ms: js_queue_timestamp_ms(item).to_int64(),
        attempts: js_prop_int_or(item, "attempts", 0),
        body,
        body_bytes,
        raw_body,
      })
    }
    let batch = MessageBatch::new(queue_name, messages, raw_batch, msg_map)
    handler(batch, env, ctx)
  })
}
