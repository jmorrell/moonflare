///|
pub fn ServiceFetcher::from_exports(
  ctx : @runtime.ExecutionContext,
  export_name : String,
  props? : Json,
) -> ServiceFetcher {
  let _ = ctx
  {
    binding: "",
    env: @runtime.Env::new(),
    export_ctx: None,
    export_name: Some(export_name),
    props,
  }
}

///|
fn set_service_target_meta(
  m : Map[String, Json],
  self : ServiceFetcher,
) -> Unit {
  let _ = self.export_ctx
  match self.export_name {
    Some(name) => m.set("exportName", Json::string(name))
    None => m.set("binding", Json::string(self.binding))
  }
  match self.props {
    Some(p) => m.set("props", p)
    None => ()
  }
}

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
  set_service_target_meta(m, self)
  m.set("url", Json::string(url))
  m.set("method", Json::string(http_method))
  m.set("headers", pairs_to_json(headers))
  let resp = host_call("service.fetch", Json::object(m), body~)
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
  set_service_target_meta(m, self)
  m.set("method", Json::string(method_name))
  m.set("args", Json::array(args))
  let resp = host_call("service.rpc", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  match obj.get("result") {
    Some(v) => v
    None => Json::null()
  }
}

///|
pub fn on_service_fetch(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    @http.Request,
  ) -> @http.Response raise Error,
) -> Unit {
  @transport.register_raw_service_fetch(class_name, async fn(
    payload,
    task_id,
    props,
  ) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
    let req = @http.Request::from_event({
      meta: payload.meta,
      body: payload.body,
    })
    let resp = handler(ctx, env, req)
    let res = resp.to_event_result()
    { meta: res.meta, body: res.body }
  })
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
  @transport.register_raw_service_rpc(class_name, async fn(
    payload,
    task_id,
    props,
  ) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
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
