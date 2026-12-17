///|
extern "js" fn js_rate_limit_limit(
  rl : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (rl, key) => {
  #|   return Promise.resolve()
  #|     .then(() => rl.limit({ key }))
  #|     .then((res) =>
  #|       res && typeof res === "object" ? Boolean(res.success) : Boolean(res),
  #|     );
  #| }

///|
pub async fn RateLimiter::limit(
  self : RateLimiter,
  key : String,
) -> Bool raise @runtime.HostError {
  let rl = self.env.js_binding(self.binding)
  let res = @runtime.await_js(js_rate_limit_limit(rl, key))
  @runtime.js_as_bool(res)
}
