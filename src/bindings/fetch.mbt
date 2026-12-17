///|
pub async fn fetch(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
  cf? : Json,
) -> FetchResponse raise @runtime.HostError {
  let m = meta_map()
  m.set("url", Json::string(url))
  m.set("method", Json::string(http_method))
  m.set("headers", pairs_to_json(headers))
  m.set("cf", opt_json(cf))
  let resp = @runtime.host_call("fetch", Json::object(m), body~)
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
