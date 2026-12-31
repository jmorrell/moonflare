///|
extern "js" fn js_set_sink_fetch(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.fetch = h;
  #| }

///|
/// Register a high-level async HTTP fetch handler directly on the native JS entrypoint.
pub fn on_fetch(
  handler : async (Request, @runtime.Env, @runtime.ExecutionContext) -> Response raise Error,
) -> Unit {
  js_set_sink_fetch(fn(raw_req, env, ctx) {
    @runtime.run_js_promise(async fn() {
      let req = Request::from_js(raw_req)
      let resp = handler(
        req,
        @runtime.Env::from_js(env),
        @runtime.ExecutionContext::from_js(ctx),
      )
      resp.to_js_response()
    })
  })
}
