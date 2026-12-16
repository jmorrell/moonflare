///|
extern "js" fn js_queue_send(
  q : @runtime.JsAny,
  body : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (q, body, opts) => q.send(body, opts)

///|
extern "js" fn js_queue_send_batch(
  q : @runtime.JsAny,
  msgs : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (q, msgs) => q.sendBatch(msgs)

///|
extern "js" fn js_queue_timestamp_ms(msg : @runtime.JsAny) -> Double =
  #| (m) => {
  #|   const ts = m && m.timestamp;
  #|   if (ts instanceof Date) return ts.getTime();
  #|   return typeof ts === "number" ? ts : 0;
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
  #|   for (const m of msgs) {
  #|     if (String(m.id) === id && typeof m.ack === "function") { m.ack(); return; }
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
  #|   for (const m of msgs) {
  #|     if (String(m.id) === id && typeof m.retry === "function") {
  #|       if (delay != null) m.retry({ delaySeconds: delay });
  #|       else m.retry();
  #|       return;
  #|     }
  #|   }
  #| }

///|
pub struct QueueProducer {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn queue(env : @runtime.Env, binding : String) -> QueueProducer {
  { binding, env, }
}

///|
pub async fn QueueProducer::send(
  self : QueueProducer,
  body : Json,
  content_type~ : String = "json",
  delay_seconds? : Int32,
) -> Unit raise @runtime.HostError {
  let q = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  js_obj_set(opts, "contentType", js_from_string(content_type))
  match delay_seconds {
    Some(d) => js_obj_set(opts, "delaySeconds", js_from_int(d))
    None => ()
  }
  let _ = @runtime.await_js(
    js_queue_send(q, @runtime.json_to_js_val(body), opts),
  )
  ()
}

///|
pub async fn QueueProducer::send_batch(
  self : QueueProducer,
  messages : Array[(Json, String, Int32?)],
) -> Unit raise @runtime.HostError {
  let q = self.env.js_binding(self.binding)
  let arr = js_array_new()
  for message in messages {
    let (body, content_type, delay_seconds) = message
    let item = js_obj_new()
    js_obj_set(item, "body", @runtime.json_to_js_val(body))
    js_obj_set(item, "contentType", js_from_string(content_type))
    match delay_seconds {
      Some(d) => js_obj_set(item, "delaySeconds", js_from_int(d))
      None => ()
    }
    js_array_push(arr, item)
  }
  let _ = @runtime.await_js(js_queue_send_batch(q, arr))
  ()
}

///|
pub fn on_queue(
  handler : async (MessageBatch, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @runtime.register_js_queue(async fn(raw_batch, env, ctx) {
    let queue_name = js_prop_str_or(raw_batch, "queue", "")
    let raw_msgs = js_obj_prop(raw_batch, "messages")
    let messages : Array[QueueMessage] = []
    let len = js_array_len(raw_msgs)
    for i = 0; i < len; i = i + 1 {
      let item = js_array_get(raw_msgs, i)
      messages.push({
        id: js_prop_str_or(item, "id", ""),
        timestamp_ms: js_queue_timestamp_ms(item).to_int64(),
        attempts: js_prop_int_or(item, "attempts", 0),
        body: @runtime.js_val_to_json(js_obj_prop(item, "body")),
      })
    }
    let batch = MessageBatch::new(queue_name, messages)
    handler(batch, env, ctx)
    if batch.ack_all_flag {
      js_queue_ack_all(raw_batch)
    } else if batch.retry_all_flag {
      js_queue_retry_all(raw_batch)
    } else {
      for id in batch.acks {
        js_queue_ack_id(raw_batch, id)
      }
      for r in batch.retries {
        let (id, delay_seconds) = r
        let delay_arg = match delay_seconds {
          Some(d) => js_from_int(d)
          None => @runtime.js_undefined()
        }
        js_queue_retry_id(raw_batch, id, delay_arg)
      }
    }
  })
}
