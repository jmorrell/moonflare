///|
pub fn on_queue(
  handler : async (MessageBatch, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_queue(async fn(payload, task_id, props) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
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
