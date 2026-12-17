///|
/// Outgoing HTTP response.
pub struct Response {
  status : Int32
  headers : Headers
  body : Bytes
  priv stream_handle_id : Int32
  priv ws_handle_id : Int32
}

///|
/// Whether an HTTP status forbids a response body (and stream).
fn is_null_body_status(status : Int32) -> Bool {
  status == 204 || status == 205 || status == 304
}

///|
pub fn Response::new(
  body : Bytes,
  status~ : Int32 = 200,
  headers~ : Headers = Headers::new(),
) -> Response {
  { status, headers, body, stream_handle_id: 0, ws_handle_id: 0 }
}

///|
pub fn Response::from_stream_handle(
  stream_handle : Int32,
  status~ : Int32 = 200,
  headers~ : Headers = Headers::new(),
) -> Response {
  { status, headers, body: b"", stream_handle_id: stream_handle, ws_handle_id: 0 }
}

///|
pub fn Response::from_websocket_handle(
  ws_handle : Int32,
  headers~ : Headers = Headers::new(),
) -> Response {
  { status: 101, headers, body: b"", stream_handle_id: 0, ws_handle_id: ws_handle }
}

///|
/// Return the underlying host stream handle (`0` if this is not a streaming
/// response).
pub fn Response::stream_handle(self : Response) -> Int32 {
  self.stream_handle_id
}

///|
/// Return the underlying host WebSocket handle (`0` if this is not a WebSocket
/// upgrade response).
pub fn Response::websocket_handle(self : Response) -> Int32 {
  self.ws_handle_id
}

///|
fn response_with_content_type(
  body : Bytes,
  content_type : String,
  status : Int32,
) -> Response {
  let headers = Headers::new()
  headers.set("content-type", content_type)
  Response::new(body, status~, headers~)
}

///|
pub fn Response::text(text : String, status~ : Int32 = 200) -> Response {
  response_with_content_type(
    @runtime.encode_utf8(text),
    "text/plain; charset=utf-8",
    status,
  )
}

///|
pub fn Response::html(html : String, status~ : Int32 = 200) -> Response {
  response_with_content_type(
    @runtime.encode_utf8(html),
    "text/html; charset=utf-8",
    status,
  )
}

///|
pub fn Response::json(value : @json.Json, status~ : Int32 = 200) -> Response {
  response_with_content_type(
    @runtime.encode_utf8(@runtime.stringify_json(value)),
    "application/json; charset=utf-8",
    status,
  )
}

///|
pub fn Response::json_str(raw : String, status~ : Int32 = 200) -> Response {
  response_with_content_type(
    @runtime.encode_utf8(raw),
    "application/json; charset=utf-8",
    status,
  )
}

///|
pub fn Response::bytes(
  value : Bytes,
  status~ : Int32 = 200,
  content_type~ : String = "application/octet-stream",
) -> Response {
  response_with_content_type(value, content_type, status)
}

///|
pub fn Response::redirect(location : String, status~ : Int32 = 302) -> Response {
  let headers = Headers::new()
  headers.set("location", location)
  Response::new(b"", status~, headers~)
}

///|
pub fn Response::not_found(msg~ : String = "Not Found") -> Response {
  Response::text(msg, status=404)
}

///|
pub fn Response::error(msg : String, status~ : Int32 = 500) -> Response {
  Response::text(msg, status~)
}

///|
/// Return a copy of this response with an added/replaced header.
pub fn Response::with_header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  let headers = Headers::new()
  for pair in self.headers.items {
    headers.append(pair.0, pair.1)
  }
  headers.set(name, value)
  {
    status: self.status,
    headers,
    body: self.body,
    stream_handle_id: self.stream_handle_id,
    ws_handle_id: self.ws_handle_id,
  }
}

///|
/// Return a copy of this response with an appended header value (preserving
/// any existing values for the same name, e.g. multiple `set-cookie` headers).
pub fn Response::with_appended_header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  let headers = Headers::new()
  for pair in self.headers.items {
    headers.append(pair.0, pair.1)
  }
  headers.append(name, value)
  {
    status: self.status,
    headers,
    body: self.body,
    stream_handle_id: self.stream_handle_id,
    ws_handle_id: self.ws_handle_id,
  }
}

///|
/// Return all values for a response header by name (case-insensitive).
pub fn Response::headers_all(self : Response, name : String) -> Array[String] {
  self.headers.get_all(name)
}

///|
/// Look up a response header by name (case-insensitive).
pub fn Response::header(self : Response, name : String) -> String? {
  self.headers.get(name)
}

///|
/// Return the response body as `Bytes`.
pub fn Response::body_bytes(self : Response) -> Bytes {
  self.body
}

///|
/// Return the response body decoded as UTF-8 text.
pub fn Response::body_text(self : Response) -> String {
  @runtime.decode_utf8_lossy(self.body)
}

///|
/// Serialize this response into the runtime's event result wire format.
pub fn Response::to_event_result(self : Response) -> @runtime.EventResult {
  let meta_obj : Map[String, @json.Json] = Map([])
  meta_obj.set("status", @json.Json::number(self.status.to_double()))
  meta_obj.set("headers", self.headers.to_json())
  // Always forward `streamHandle` even for null-body statuses (204/205/304) so
  // the JS shim can cancel/unlock the stream and abort its paired writer cleanly
  // instead of stranding a background producer behind a retained handle scope.
  if self.stream_handle_id != 0 {
    meta_obj.set(
      "streamHandle",
      @json.Json::number(self.stream_handle_id.to_double()),
    )
  }
  if self.ws_handle_id != 0 {
    meta_obj.set(
      "webSocketHandle",
      @json.Json::number(self.ws_handle_id.to_double()),
    )
  }
  {
    meta: @runtime.stringify_json(@json.Json::object(meta_obj)),
    body: if is_null_body_status(self.status) {
      b""
    } else {
      self.body
    },
  }
}
