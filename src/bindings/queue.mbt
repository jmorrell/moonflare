///|
#derive(Eq)
pub(all) struct QueueProducer {
  binding : String
}

///|
pub fn queue(env : @runtime.Env, binding : String) -> QueueProducer {
  let _ = env
  { binding, }
}

///|
pub async fn QueueProducer::send(
  self : QueueProducer,
  body : Json,
  content_type~ : String = "json",
  delay_seconds? : Int32,
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("body", body)
  m.set("contentType", Json::string(content_type))
  m.set("delaySeconds", opt_int_json(delay_seconds))
  let _ = @runtime.host_call("queue.send", Json::object(m))
  ()
}

///|
pub async fn QueueProducer::send_batch(
  self : QueueProducer,
  messages : Array[(Json, String, Int32?)],
) -> Unit raise @runtime.HostError {
  let arr : Array[Json] = []
  for message in messages {
    let (body, content_type, delay_seconds) = message
    let item = meta_map()
    item.set("body", body)
    item.set("contentType", Json::string(content_type))
    item.set("delaySeconds", opt_int_json(delay_seconds))
    arr.push(Json::object(item))
  }
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("messages", Json::array(arr))
  let _ = @runtime.host_call("queue.send_batch", Json::object(m))
  ()
}

///|
pub(all) struct QueueMessage {
  id : String
  timestamp_ms : Int64
  attempts : Int32
  body : Json
}

///|
pub(all) struct MessageBatch {
  queue_name : String
  messages : Array[QueueMessage]
  priv mut ack_all_flag : Bool
  priv mut retry_all_flag : Bool
  priv acks : Array[String]
  priv retries : Array[(String, Int32?)]
}

///|
fn MessageBatch::new(
  queue_name : String,
  messages : Array[QueueMessage],
) -> MessageBatch {
  {
    queue_name,
    messages,
    ack_all_flag: false,
    retry_all_flag: false,
    acks: [],
    retries: [],
  }
}

///|
pub fn MessageBatch::ack(self : MessageBatch, id : String) -> Unit {
  self.acks.push(id)
}

///|
pub fn MessageBatch::retry(
  self : MessageBatch,
  id : String,
  delay_seconds? : Int32,
) -> Unit {
  self.retries.push((id, delay_seconds))
}

///|
pub fn MessageBatch::ack_all(self : MessageBatch) -> Unit {
  self.ack_all_flag = true
}

///|
pub fn MessageBatch::retry_all(self : MessageBatch) -> Unit {
  self.retry_all_flag = true
}

///|
pub fn on_queue(
  handler : async (MessageBatch, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @runtime.register_raw_queue(async fn(payload, env, ctx) {
    let obj = decode_event_meta(payload.meta)
    let queue_name = obj_get_string_or(obj, "queue", "")
    let messages : Array[QueueMessage] = []
    match obj.get("messages") {
      Some(Array(arr)) =>
        for item in arr {
          match item {
            Object(msg) => {
              let id = obj_get_string_or(msg, "id", "")
              let timestamp_ms = obj_get_int64_or(msg, "timestamp", 0L)
              let attempts = obj_get_int_or(msg, "attempts", 0)
              let body = match msg.get("body") {
                Some(v) => v
                None => Json::null()
              }
              messages.push({ id, timestamp_ms, attempts, body, })
            }
            _ => ()
          }
        }
      _ => ()
    }
    let batch = MessageBatch::new(queue_name, messages)
    handler(batch, env, ctx)
    let retries : Array[Json] = []
    for r in batch.retries {
      let (id, delay_seconds) = r
      let rm = meta_map()
      rm.set("id", Json::string(id))
      rm.set("delaySeconds", opt_int_json(delay_seconds))
      retries.push(Json::object(rm))
    }
    let out = meta_map()
    out.set("ackAll", Json::boolean(batch.ack_all_flag))
    out.set("retryAll", Json::boolean(batch.retry_all_flag))
    out.set("acks", string_array_to_json(batch.acks))
    out.set("retries", Json::array(retries))
    { meta: @runtime.stringify_json(Json::object(out)), body: b"", }
  })
}
