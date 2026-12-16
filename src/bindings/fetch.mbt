///|
pub(all) struct FetchResponse {
  status : Int32
  headers : Array[(String, String)]
  body : Bytes
}

///|
pub fn FetchResponse::text(self : FetchResponse) -> String {
  decode_utf8(self.body)
}

///|
pub fn FetchResponse::json(
  self : FetchResponse,
) -> Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
pub fn FetchResponse::ok(self : FetchResponse) -> Bool {
  self.status >= 200 && self.status < 300
}

///|
pub fn FetchResponse::header(self : FetchResponse, name : String) -> String? {
  for pair in self.headers {
    let (k, v) = pair
    if k.equal_ignore_ascii_case(name) {
      return Some(v)
    }
  }
  None
}

///|
pub async fn fetch(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> FetchResponse raise @runtime.HostError {
  let m = meta_map()
  m.set("url", Json::string(url))
  m.set("method", Json::string(http_method))
  m.set("headers", pairs_to_json(headers))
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
