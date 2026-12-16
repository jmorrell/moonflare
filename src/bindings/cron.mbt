///|
pub(all) struct ScheduledEvent {
  cron : String
  scheduled_time_ms : Int64
}

///|
pub fn on_scheduled(
  handler : async (ScheduledEvent, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @runtime.register_raw_scheduled(async fn(payload, env, ctx) {
    let obj = decode_event_meta(payload.meta)
    let event : ScheduledEvent = {
      cron: obj_get_string_or(obj, "cron", ""),
      scheduled_time_ms: obj_get_int64_or(obj, "scheduledTime", 0L),
    }
    handler(event, env, ctx)
    let out = meta_map()
    out.set("ok", Json::boolean(true))
    { meta: @runtime.stringify_json(Json::object(out)), body: b"", }
  })
}
