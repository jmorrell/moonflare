///|
extern "js" fn js_headers_new() -> @runtime.JsAny =
  #| () => new Headers()

///|
extern "js" fn js_headers_append(
  h : @runtime.JsAny,
  k : String,
  v : String,
) -> Unit =
  #| (h, k, v) => { h.append(k, v); }

///|
extern "js" fn js_response_text(
  body : String,
  status : Int32,
  content_type : String,
) -> @runtime.JsAny =
  #| (body, status, ct) => new Response(body, { status, headers: { "content-type": ct } })

///|
extern "js" fn js_response_text_headers(
  body : String,
  status : Int32,
  headers : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (body, status, headers) => new Response(body, { status, headers })

///|
extern "js" fn js_response_bytes(
  body : Bytes,
  status : Int32,
  content_type : String,
) -> @runtime.JsAny =
  #| (body, status, ct) => new Response(body, { status, headers: { "content-type": ct } })

///|
extern "js" fn js_response_bytes_headers(
  body : Bytes,
  status : Int32,
  headers : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (body, status, headers) => new Response(body, { status, headers })

///|
extern "js" fn js_response_empty_headers(
  status : Int32,
  headers : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (status, headers) => new Response(null, { status, headers })

///|
extern "js" fn js_response_stream_headers(
  stream : @runtime.JsAny,
  status : Int32,
  headers : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (stream, status, headers) => new Response(stream, { status, headers })

///|
extern "js" fn js_response_websocket_headers(
  ws : @runtime.JsAny,
  headers : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ws, headers) => new Response(null, { status: 101, headers, webSocket: ws })

///|
/// Whether an HTTP status forbids a response body (and stream).
fn is_null_body_status(status : Int32) -> Bool {
  status == 204 || status == 205 || status == 304
}

///|
/// Outgoing HTTP response optimized for zero-overhead native JS `Response` construction.
pub struct Response {
  status : Int32
  priv content_type : String?
  priv extra_headers : Headers?
  priv text_body : String?
  priv bytes_body : Bytes?
  priv stream_body : @runtime.JsAny?
  priv ws_body : @runtime.JsAny?
}

///|
pub fn Response::new(
  body : Bytes,
  status~ : Int32 = 200,
  headers~ : Headers = Headers::new(),
) -> Response {
  {
    status,
    content_type: None,
    extra_headers: Some(headers),
    text_body: None,
    bytes_body: Some(body),
    stream_body: None,
    ws_body: None,
  }
}

///|
pub fn Response::from_stream_js(
  stream : @runtime.JsAny,
  status~ : Int32 = 200,
  headers~ : Headers = Headers::new(),
) -> Response {
  {
    status,
    content_type: None,
    extra_headers: Some(headers),
    text_body: None,
    bytes_body: None,
    stream_body: Some(stream),
    ws_body: None,
  }
}

///|
pub fn Response::from_websocket_js(
  ws : @runtime.JsAny,
  headers~ : Headers = Headers::new(),
) -> Response {
  {
    status: 101,
    content_type: None,
    extra_headers: Some(headers),
    text_body: None,
    bytes_body: None,
    stream_body: None,
    ws_body: Some(ws),
  }
}

///|
pub fn Response::text(text : String, status~ : Int32 = 200) -> Response {
  {
    status,
    content_type: Some("text/plain; charset=utf-8"),
    extra_headers: None,
    text_body: Some(text),
    bytes_body: None,
    stream_body: None,
    ws_body: None,
  }
}

///|
pub fn Response::html(html : String, status~ : Int32 = 200) -> Response {
  {
    status,
    content_type: Some("text/html; charset=utf-8"),
    extra_headers: None,
    text_body: Some(html),
    bytes_body: None,
    stream_body: None,
    ws_body: None,
  }
}

///|
pub fn Response::json(value : @json.Json, status~ : Int32 = 200) -> Response {
  Response::json_str(@runtime.stringify_json(value), status~)
}

///|
pub fn Response::json_str(raw : String, status~ : Int32 = 200) -> Response {
  {
    status,
    content_type: Some("application/json; charset=utf-8"),
    extra_headers: None,
    text_body: Some(raw),
    bytes_body: None,
    stream_body: None,
    ws_body: None,
  }
}

///|
pub fn Response::bytes(
  value : Bytes,
  status~ : Int32 = 200,
  content_type~ : String = "application/octet-stream",
) -> Response {
  {
    status,
    content_type: Some(content_type),
    extra_headers: None,
    text_body: None,
    bytes_body: Some(value),
    stream_body: None,
    ws_body: None,
  }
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
fn Response::materialize_headers(self : Response) -> Headers {
  let out = Headers::new()
  match self.content_type {
    Some(ct) => out.set("content-type", ct)
    None => ()
  }
  match self.extra_headers {
    Some(h) =>
      for pair in h.items {
        out.append(pair.0, pair.1)
      }
    None => ()
  }
  out
}

///|
/// Return a copy of this response with an added/replaced header.
pub fn Response::with_header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  let headers = self.materialize_headers()
  headers.set(name, value)
  {
    status: self.status,
    content_type: None,
    extra_headers: Some(headers),
    text_body: self.text_body,
    bytes_body: self.bytes_body,
    stream_body: self.stream_body,
    ws_body: self.ws_body,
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
  let headers = self.materialize_headers()
  headers.append(name, value)
  {
    status: self.status,
    content_type: None,
    extra_headers: Some(headers),
    text_body: self.text_body,
    bytes_body: self.bytes_body,
    stream_body: self.stream_body,
    ws_body: self.ws_body,
  }
}

///|
/// Look up a response header by name (case-insensitive).
pub fn Response::header(self : Response, name : String) -> String? {
  match self.extra_headers {
    Some(h) =>
      match h.get(name) {
        Some(v) => Some(v)
        None =>
          if name.equal_ignore_ascii_case("content-type") {
            self.content_type
          } else {
            None
          }
      }
    None =>
      if name.equal_ignore_ascii_case("content-type") {
        self.content_type
      } else {
        None
      }
  }
}

///|
/// Return all values for a response header by name (case-insensitive).
pub fn Response::headers_all(self : Response, name : String) -> Array[String] {
  self.materialize_headers().get_all(name)
}

///|
/// Return the underlying native JS WebSocket, if this is a WebSocket upgrade.
pub fn Response::websocket_js(self : Response) -> @runtime.JsAny? {
  self.ws_body
}

///|
/// Return the underlying native JS `ReadableStream`, if this is a streaming
/// response.
pub fn Response::stream_js(self : Response) -> @runtime.JsAny? {
  self.stream_body
}

///|
/// Return the response body as `Bytes`.
pub fn Response::body_bytes(self : Response) -> Bytes {
  match self.bytes_body {
    Some(b) => b
    None =>
      match self.text_body {
        Some(s) => @runtime.encode_utf8(s)
        None => b""
      }
  }
}

///|
/// Return the response body decoded as UTF-8 text.
pub fn Response::body_text(self : Response) -> String {
  match self.text_body {
    Some(s) => s
    None =>
      match self.bytes_body {
        Some(b) => @runtime.decode_utf8_lossy(b)
        None => ""
      }
  }
}

///|
extern "js" fn js_cancel_stream_quiet(stream : @runtime.JsAny) -> Unit =
  #| (stream) => {
  #|   try {
  #|     if (stream && typeof stream.cancel === "function") {
  #|       stream.cancel().catch(() => {});
  #|     }
  #|   } catch (_) {}
  #| }

///|
/// Convert directly into a native Cloudflare Workers JS `Response`.
pub fn Response::to_js_response(self : Response) -> @runtime.JsAny {
  // Null-body statuses (204/205/304) must never carry a body or stream.
  if is_null_body_status(self.status) {
    match self.stream_body {
      Some(s) => js_cancel_stream_quiet(s)
      None => ()
    }
    let js_h = js_headers_new()
    match self.content_type {
      Some(ct) => js_headers_append(js_h, "content-type", ct)
      None => ()
    }
    match self.extra_headers {
      Some(h) =>
        for pair in h.items {
          js_headers_append(js_h, pair.0, pair.1)
        }
      None => ()
    }
    return js_response_empty_headers(self.status, js_h)
  }
  // Fast path: single content-type header, no extra_headers allocation!
  match (self.extra_headers, self.content_type) {
    (None, Some(ct)) =>
      match self.text_body {
        Some(s) => return js_response_text(s, self.status, ct)
        None =>
          match self.bytes_body {
            Some(b) => return js_response_bytes(b, self.status, ct)
            None => ()
          }
      }
    _ => ()
  }
  let js_h = js_headers_new()
  match self.content_type {
    Some(ct) => js_headers_append(js_h, "content-type", ct)
    None => ()
  }
  match self.extra_headers {
    Some(h) =>
      for pair in h.items {
        js_headers_append(js_h, pair.0, pair.1)
      }
    None => ()
  }
  match self.ws_body {
    Some(ws) => return js_response_websocket_headers(ws, js_h)
    None => ()
  }
  match self.stream_body {
    Some(stream) => return js_response_stream_headers(stream, self.status, js_h)
    None => ()
  }
  match self.text_body {
    Some(s) => js_response_text_headers(s, self.status, js_h)
    None =>
      match self.bytes_body {
        Some(b) => js_response_bytes_headers(b, self.status, js_h)
        None => js_response_empty_headers(self.status, js_h)
      }
  }
}

///|
/// Serialize this response into the runtime's event result wire format.
pub fn Response::to_event_result(self : Response) -> @runtime.EventResult {
  let headers = self.materialize_headers()
  let meta_obj : Map[String, @json.Json] = Map([])
  meta_obj.set("status", @json.Json::number(self.status.to_double()))
  meta_obj.set("headers", headers.to_json())
  {
    meta: @runtime.stringify_json(@json.Json::object(meta_obj)),
    body: if is_null_body_status(self.status) {
      b""
    } else {
      self.body_bytes()
    },
  }
}
