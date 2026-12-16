///|
/// Incoming HTTP request with parsed URL, headers, body, and route params.
pub(all) struct Request {
  http_method : Method
  url : Url
  headers : Headers
  body : Bytes
  mut params : Map[String, String]
}

///|
/// Build a `Request` from the runtime's fetch event payload.
pub fn Request::from_event(
  payload : @runtime.EventPayload,
) -> Request raise @runtime.HostError {
  let parsed = @runtime.parse_json(payload.meta)
  match parsed {
    @json.Json::Object(obj) => {
      let method_str = match obj.get("method") {
        Some(@json.Json::String(s)) => s
        _ => "GET"
      }
      let url_str = match obj.get("url") {
        Some(@json.Json::String(s)) => s
        _ => "https://localhost/"
      }
      let headers = match obj.get("headers") {
        Some(value) => Headers::from_json(value)
        None => Headers::new()
      }
      let params : Map[String, String] = Map([])
      {
        http_method: Method::parse(method_str),
        url: Url::parse(url_str),
        headers,
        body: payload.body,
        params,
      }
    }
    _ => raise @runtime.HostError("Invalid request metadata JSON")
  }
}

///|
/// Decode the request body as UTF-8 text.
pub fn Request::text(self : Request) -> String {
  @utf8.decode(self.body) catch {
    _ => ""
  }
}

///|
/// Parse the request body as JSON.
pub fn Request::json(self : Request) -> @json.Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
/// Return the raw request body bytes.
pub fn Request::bytes(self : Request) -> Bytes {
  self.body
}

///|
/// Look up a request header by name (case-insensitive).
pub fn Request::header(self : Request, name : String) -> String? {
  self.headers.get(name)
}

///|
/// Look up a route parameter captured by the router.
pub fn Request::param(self : Request, name : String) -> String? {
  self.params.get(name)
}

///|
/// Look up a query parameter from the request URL.
pub fn Request::query(self : Request, name : String) -> String? {
  self.url.query_get(name)
}
