///|
fn slice_queue_bytes(src : Bytes, offset : Int, length : Int) -> Bytes {
  if length <= 0 || offset < 0 || offset + length > src.length() {
    return b""
  }
  let buf : FixedArray[Byte] = FixedArray::make(length, b'\x00')
  for i = 0; i < length; i = i + 1 {
    buf[i] = src[offset + i]
  }
  Bytes::from_array(buf[:])
}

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
              let (body, body_bytes) : (Json, Bytes?) = match
                (msg.get("bodyOffset"), msg.get("bodyLength")) {
                (Some(Number(off, ..)), Some(Number(len, ..))) => {
                  let offset = off.to_int()
                  let length = len.to_int()
                  (
                    Json::null(),
                    Some(slice_queue_bytes(payload.body, offset, length)),
                  )
                }
                _ => (msg.get("body").unwrap_or(Json::null()), None)
              }
              messages.push({ id, timestamp_ms, attempts, body, body_bytes })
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
      retries.push({ "id": id, "delaySeconds": opt_int_json(delay_seconds) })
    }
    {
      meta: @runtime.stringify_json({
        "ackAll": batch.ack_all_flag,
        "retryAll": batch.retry_all_flag,
        "acks": string_array_to_json(batch.acks),
        "retries": Json::array(retries),
      }),
      body: b"",
    }
  })
}
