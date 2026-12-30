///|
/// Incoming HTTP request with parsed URL, headers, body, cf metadata, and route params.
pub struct Request {
  http_method : Method
  url : Url
  priv headers : Headers
  priv mut body : Bytes
  priv mut params : Map[String, String]
  priv locals : Map[Int, TypedBox]
  priv cf_props : CfProperties
  priv mut body_stream_handle : Int
  priv mut body_state : BodyState
}

///|
/// Construct a synthetic `Request` (primarily for unit tests).
pub fn Request::new(
  http_method : Method,
  url : Url,
  headers~ : Headers = Headers::new(),
  body~ : Bytes = b"",
) -> Request {
  {
    http_method,
    url,
    headers,
    body,
    params: Map([]),
    locals: Map([]),
    cf_props: CfProperties::from_json(@json.Json::null()),
    body_stream_handle: 0,
    body_state: Unread,
  }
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
        Some(value) => @json.from_json(value) catch { _ => Headers::new() }
        None => Headers::new()
      }
      let cf_props = match obj.get("cf") {
        Some(value) => CfProperties::from_json(value)
        None => CfProperties::from_json(@json.Json::null())
      }
      let body_stream_handle = match obj.get("bodyStreamHandle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      {
        http_method: Method::parse(method_str),
        url: Url::parse(url_str),
        headers,
        body: payload.body,
        params: Map([]),
        locals: Map([]),
        cf_props,
        body_stream_handle,
        body_state: Unread,
      }
    }
    _ => raise @runtime.HostError("Invalid request metadata JSON")
  }
}

///|
/// Decode the request body as UTF-8 text.
pub async fn Request::text(self : Request) -> String raise @runtime.HostError {
  @runtime.decode_utf8_lossy(self.bytes())
}

///|
/// Parse the request body as JSON.
pub async fn Request::json(
  self : Request,
) -> @json.Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
fn Request::has_buffered_body(self : Request) -> Bool {
  self.body_state == Buffered || self.body_stream_handle == 0
}

///|
fn Request::cache_buffered_body(self : Request, bytes : Bytes) -> Unit {
  self.body = bytes
  self.body_stream_handle = 0
  self.body_state = Buffered
}

///|
/// Return the raw request body bytes. When the runtime supplied a streaming
/// body handle, drain it via the stream host ops. Transitions `Unread ->
/// Reading` before any await so concurrent `bytes()`/`text()`/`body_stream()`
/// calls never race, and marks the body `Failed` on error.
pub async fn Request::bytes(self : Request) -> Bytes raise @runtime.HostError {
  if self.body_state == Streaming || self.body_state == Reading ||
    self.body_state == Failed {
    raise @runtime.HostError("Body already used")
  }
  self.body_state = Reading
  if self.body_stream_handle != 0 {
    let stream = ReadableStream::from_handle(self.body_stream_handle)
    errdefer { self.body_state = Failed }
    let bytes = stream.read_all()
    self.body = bytes
    self.body_stream_handle = 0
  }
  self.body_state = Buffered
  self.body
}

///|
/// Look up a request header by name (case-insensitive, RFC Fetch semantics:
/// repeated values are joined with `", "`, or `"; "` for `cookie`).
pub fn Request::header(self : Request, name : String) -> String? {
  combine_header_values(name, self.headers.get_all(name))
}

///|
/// Return all values for a request header by name (case-insensitive) in
/// insertion order.
pub fn Request::headers_all(self : Request, name : String) -> Array[String] {
  self.headers.get_all(name)
}

///|
/// Return a copy of all request headers preserving insertion order and
/// repeated header entries.
pub fn Request::headers(self : Request) -> Headers {
  let out = Headers::new()
  for pair in self.headers.items {
    out.append(pair.0, pair.1)
  }
  out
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

///|
/// Access Cloudflare's `request.cf` metadata captured from the event payload.
pub fn Request::cf(self : Request) -> CfProperties {
  self.cf_props
}
