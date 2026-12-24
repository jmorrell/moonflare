///|
/// Register a high-level async HTTP fetch handler with the runtime.
pub fn on_fetch(
  handler : async (Request, @runtime.Env, @runtime.ExecutionContext) -> Response raise Error,
) -> Unit {
  @transport.register_raw_fetch(async fn(payload, task_id, props) {
    let req = Request::from_event({ meta: payload.meta, body: payload.body })
    let resp = handler(
      req,
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(task_id, props~),
    )
    let res = resp.to_event_result()
    { meta: res.meta, body: res.body }
  })
}
