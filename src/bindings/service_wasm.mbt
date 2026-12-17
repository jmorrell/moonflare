///|
pub async fn ServiceFetcher::fetch(
  self : ServiceFetcher,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> FetchResponse raise @runtime.HostError {
  let _ = self.env
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("url", Json::string(url))
  m.set("method", Json::string(http_method))
  m.set("headers", pairs_to_json(headers))
  let resp = @runtime.host_call("service.fetch", Json::object(m), body~)
  let obj = parse_meta_object(resp.meta)
  let response_headers = match obj.get("headers") {
    Some(j) => pairs_from_json(j)
    None => []
  }
  {
    status: obj_get_int_or(obj, "status", 200),
    headers: response_headers,
    body: resp.body,
  }
}

///|
pub async fn ServiceFetcher::rpc(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[Json] = [],
) -> Json raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("method", Json::string(method_name))
  m.set("args", Json::array(args))
  let resp = @runtime.host_call("service.rpc", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  match obj.get("result") {
    Some(v) => v
    None => Json::null()
  }
}

///|
pub fn on_service_rpc(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    String,
    Array[Json],
  ) -> Json raise Error,
) -> Unit {
  @runtime.register_raw_service_rpc(class_name, async fn(payload, env, ctx) {
    let obj = decode_event_meta(payload.meta)
    let method_name = obj_get_string_or(obj, "method", "")
    let args : Array[Json] = match obj.get("args") {
      Some(Array(arr)) => arr
      _ => []
    }
    let result = handler(ctx, env, method_name, args)
    let out = meta_map()
    out.set("result", result)
    { meta: @runtime.stringify_json(Json::object(out)), body: b"" }
  })
}
