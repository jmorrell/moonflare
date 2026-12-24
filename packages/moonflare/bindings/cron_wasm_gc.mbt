///|
pub fn on_scheduled(
  handler : async (ScheduledEvent, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_scheduled(async fn(payload, task_id, props) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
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
