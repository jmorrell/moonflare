///|
/// Register a high-level async HTTP fetch handler directly on the native JS entrypoint.
pub fn on_fetch(
  handler : async (Request, @runtime.Env, @runtime.ExecutionContext) -> Response raise Error,
) -> Unit {
  @runtime.register_js_fetch(async fn(raw_req, env, ctx) {
    let req = Request::from_js(raw_req)
    let resp = handler(req, env, ctx)
    resp.to_js_response()
  })
}
