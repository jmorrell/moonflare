///|
/// Register a high-level async HTTP fetch handler with the runtime.
pub fn on_fetch(
  handler : async (Request, @runtime.Env, @runtime.ExecutionContext) -> Response raise Error,
) -> Unit {
  @runtime.register_raw_fetch(async fn(payload, env, ctx) {
    let req = Request::from_event(payload)
    let resp = handler(req, env, ctx)
    resp.to_event_result()
  })
}
