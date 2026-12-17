///|
pub fn on_scheduled(
  handler : async (ScheduledEvent, @runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit {
  @runtime.register_js_scheduled(async fn(controller, env, ctx) {
    let event : ScheduledEvent = {
      cron: js_prop_str_or(controller, "cron", ""),
      scheduled_time_ms: js_prop_int64_or(controller, "scheduledTime", 0L),
    }
    handler(event, env, ctx)
  })
}
