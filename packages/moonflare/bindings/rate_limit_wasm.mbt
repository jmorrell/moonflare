///|
pub async fn RateLimiter::limit(
  self : RateLimiter,
  key : String,
) -> Bool raise @runtime.HostError {
  let _ = self.env
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  let resp = @runtime.host_call("rate_limit.limit", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  obj_get_bool_or(obj, "success", false)
}
