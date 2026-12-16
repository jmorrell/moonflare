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
/// Construct a synthetic `Request` (primarily for unit tests).
pub fn Request::new(
  http_method : Method,
  url : Url,
  headers~ : Headers = Headers::new(),
  body~ : Bytes = b"",
) -> Request {
  let params : Map[String, String] = Map([])
  { http_method, url, headers, body, params, }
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
      Request::new(
        Method::parse(method_str),
        Url::parse(url_str),
        headers~,
        body=payload.body,
      )
    }
    _ => raise @runtime.HostError("Invalid request metadata JSON")
  }
}

///|
/// Decode the request body as UTF-8 text.
pub async fn Request::text(self : Request) -> String raise @runtime.HostError {
  @runtime.decode_utf8_lossy(self.body)
}

///|
/// Parse the request body as JSON.
pub async fn Request::json(
  self : Request,
) -> @json.Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
/// Return the raw request body bytes.
pub async fn Request::bytes(self : Request) -> Bytes raise @runtime.HostError {
  self.body
}

///|
/// Look up a request header by name (case-insensitive).
pub fn Request::header(self : Request, name : String) -> String? {
  self.headers.get(name)
}

///|
/// Set route parameters captured by the router.
pub fn Request::set_params(self : Request, params : Map[String, String]) -> Unit {
  self.params = params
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
