///|
extern "js" fn js_headers_new() -> @cf_sys.JsValue =
  #| () => new Headers()

///|
extern "js" fn js_headers_append(
  h : @cf_sys.JsValue,
  k : String,
  v : String,
) -> Unit =
  #| (h, k, v) => { h.append(k, v); }

///|
extern "js" fn js_response_text(
  body : String,
  status : Int32,
  content_type : String,
) -> @cf_sys.JsValue =
  #| (body, status, ct) => new Response(body, { status, headers: { "content-type": ct } })

///|
extern "js" fn js_response_text_headers(
  body : String,
  status : Int32,
  headers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (body, status, headers) => new Response(body, { status, headers })

///|
extern "js" fn js_response_bytes(
  body : Bytes,
  status : Int32,
  content_type : String,
) -> @cf_sys.JsValue =
  #| (body, status, ct) => new Response(body, { status, headers: { "content-type": ct } })

///|
extern "js" fn js_response_bytes_headers(
  body : Bytes,
  status : Int32,
  headers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (body, status, headers) => new Response(body, { status, headers })

///|
extern "js" fn js_response_empty_headers(
  status : Int32,
  headers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (status, headers) => new Response(null, { status, headers })

///|
extern "js" fn js_response_stream_headers(
  stream : @cf_sys.JsValue,
  status : Int32,
  headers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (stream, status, headers) => new Response(stream, { status, headers })

///|
extern "js" fn js_response_websocket_headers(
  ws : @cf_sys.JsValue,
  headers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (ws, headers) => new Response(null, { status: 101, headers, webSocket: ws })

///|
extern "js" fn js_is_native_response(v : @cf_sys.JsValue) -> Bool =
  #| (v) => typeof Response === "function" && v instanceof Response

///|
extern "js" fn js_resp_has_fn(raw : @cf_sys.JsValue, name : String) -> Bool =
  #| (r, name) => Boolean(r && typeof r[name] === "function")

///|
extern "js" fn js_resp_text_promise(raw : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (r) => r.text()

///|
extern "js" fn js_resp_bytes_promise(raw : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (r) => r.arrayBuffer().then((buf) => new Uint8Array(buf))

///|
/// Whether an HTTP status forbids a response body (and stream).
fn is_null_body_status(status : Int32) -> Bool {
  status == 204 || status == 205 || status == 304
}

///|
fn resolve_ct_and_headers(
  default_ct : String,
  headers : &ToHeaders?,
) -> (String?, Headers?) {
  match headers_from_opt(headers) {
    None => (Some(default_ct), None)
    Some(h) =>
      if h.has("content-type") {
        (None, Some(h))
      } else {
        (Some(default_ct), Some(h))
      }
  }
}

///|
/// HTTP response representing both outgoing responses constructed in MoonBit
/// and incoming native V8 `Response` objects (from `fetch`, Durable Objects,
/// and Service bindings) with zero-copy streaming and 101 WebSocket support.
pub struct Response {
  status : Int32
  priv content_type : String?
  priv extra_headers : Headers?
  priv text_body : String?
  priv bytes_body : Bytes?
  priv stream_body : @cf_sys.JsValue?
  priv ws_body : @cf_sys.JsValue?
  priv raw_resp : @cf_sys.JsValue?
  priv url : String
  priv redirected : Bool
}

///|
pub fn Response::new(
  body : Bytes,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  {
    status,
    content_type: None,
    extra_headers: Some(
      match headers {
        Some(h) => Headers::from(h)
        None => Headers::new()
      },
    ),
    text_body: None,
    bytes_body: Some(body),
    stream_body: None,
    ws_body: None,
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
/// Wrap a native V8 `Response` without eagerly buffering its body or copying
/// headers (preserving streaming bodies and 101 WebSocket upgrades).
pub fn Response::from_js(raw : @cf_sys.JsValue) -> Response {
  let status = @cf_sys.js_as_int(@cf_sys.js_object_get(raw, "status"))
  let raw_url = @cf_sys.js_object_get(raw, "url")
  let url = if @cf_sys.js_is_nullish(raw_url) {
    ""
  } else {
    @cf_sys.js_as_string(raw_url)
  }
  let redirected = @cf_sys.js_as_bool(@cf_sys.js_object_get(raw, "redirected"))
  let raw_ws = @cf_sys.js_object_get(raw, "webSocket")
  let ws_body = if @cf_sys.js_is_nullish(raw_ws) { None } else { Some(raw_ws) }
  let raw_body = @cf_sys.js_object_get(raw, "body")
  let stream_body = if is_null_body_status(status) ||
    @cf_sys.js_is_nullish(raw_body) {
    None
  } else {
    Some(raw_body)
  }
  {
    status,
    content_type: None,
    extra_headers: None,
    text_body: None,
    bytes_body: None,
    stream_body,
    ws_body,
    raw_resp: Some(raw),
    url,
    redirected,
  }
}

///|
pub fn Response::from_stream_js(
  stream : @cf_sys.JsValue,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  {
    status,
    content_type: None,
    extra_headers: Some(
      match headers {
        Some(h) => Headers::from(h)
        None => Headers::new()
      },
    ),
    text_body: None,
    bytes_body: None,
    stream_body: Some(stream),
    ws_body: None,
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
pub fn Response::from_websocket_js(
  ws : @cf_sys.JsValue,
  headers? : &ToHeaders,
) -> Response {
  {
    status: 101,
    content_type: None,
    extra_headers: Some(
      match headers {
        Some(h) => Headers::from(h)
        None => Headers::new()
      },
    ),
    text_body: None,
    bytes_body: None,
    stream_body: None,
    ws_body: Some(ws),
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
pub fn Response::text(
  text : String,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  let (content_type, extra_headers) = resolve_ct_and_headers(
    "text/plain; charset=utf-8", headers,
  )
  {
    status,
    content_type,
    extra_headers,
    text_body: Some(text),
    bytes_body: None,
    stream_body: None,
    ws_body: None,
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
pub fn Response::html(
  html : String,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  let (content_type, extra_headers) = resolve_ct_and_headers(
    "text/html; charset=utf-8", headers,
  )
  {
    status,
    content_type,
    extra_headers,
    text_body: Some(html),
    bytes_body: None,
    stream_body: None,
    ws_body: None,
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
pub fn Response::json(
  value : @json.Json,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  Response::json_str(@runtime.stringify_json(value), status~, headers?)
}

///|
pub fn Response::json_str(
  raw : String,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  let (content_type, extra_headers) = resolve_ct_and_headers(
    "application/json; charset=utf-8", headers,
  )
  {
    status,
    content_type,
    extra_headers,
    text_body: Some(raw),
    bytes_body: None,
    stream_body: None,
    ws_body: None,
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
pub fn Response::bytes(
  value : Bytes,
  status~ : Int32 = 200,
  content_type~ : String = "application/octet-stream",
  headers? : &ToHeaders,
) -> Response {
  let (ct, extra_headers) = resolve_ct_and_headers(content_type, headers)
  {
    status,
    content_type: ct,
    extra_headers,
    text_body: None,
    bytes_body: Some(value),
    stream_body: None,
    ws_body: None,
    raw_resp: None,
    url: "",
    redirected: false,
  }
}

///|
pub fn Response::redirect(
  location : String,
  status~ : Int32 = 302,
  headers? : &ToHeaders,
) -> Response {
  let out = match headers {
    Some(h) => Headers::from(h)
    None => Headers::new()
  }
  out.set("location", location)
  Response::new(b"", status~, headers=out)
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
/// Return the HTTP status code.
pub fn Response::status(self : Response) -> Int32 {
  self.status
}

///|
/// Return `true` when the HTTP status is in `200..299`.
pub fn Response::ok(self : Response) -> Bool {
  self.status >= 200 && self.status < 300
}

///|
/// Return the final URL of a fetched response (empty string for constructed responses).
pub fn Response::url(self : Response) -> String {
  self.url
}

///|
/// Return `true` if a fetched response followed at least one redirect.
pub fn Response::redirected(self : Response) -> Bool {
  self.redirected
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
    None =>
      match self.raw_resp {
        Some(raw) => js_obj_headers_for_each(raw, fn(k, v) { out.append(k, v) })
        None => ()
      }
  }
  out
}

///|
/// Return a copy of all response headers.
pub fn Response::headers(self : Response) -> Headers {
  self.materialize_headers()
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
    raw_resp: None,
    url: self.url,
    redirected: self.redirected,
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
    raw_resp: None,
    url: self.url,
    redirected: self.redirected,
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
      match self.raw_resp {
        Some(raw) => {
          let v = js_obj_header_get(raw, name)
          if @cf_sys.js_is_nullish(v) {
            None
          } else {
            Some(@cf_sys.js_as_string(v))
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
}

///|
/// Return all values for a response header by name (case-insensitive).
pub fn Response::headers_all(self : Response, name : String) -> Array[String] {
  match self.extra_headers {
    Some(_) => self.materialize_headers().get_all(name)
    None =>
      match self.raw_resp {
        Some(raw) => {
          let out : Array[String] = []
          js_obj_headers_all(raw, name, fn(v) { out.push(v) })
          out
        }
        None => self.materialize_headers().get_all(name)
      }
  }
}

///|
/// Return the underlying native JS WebSocket, if this is a WebSocket upgrade.
pub fn Response::websocket_js(self : Response) -> @cf_sys.JsValue? {
  self.ws_body
}

///|
/// Return the underlying native JS `ReadableStream`, if this is a streaming
/// response.
pub fn Response::stream_js(self : Response) -> @cf_sys.JsValue? {
  self.stream_body
}

///|
/// Return the response body as a `ReadableStream`, if present.
pub fn Response::body(self : Response) -> ReadableStream? {
  match self.stream_body {
    Some(raw) => Some(ReadableStream::from_js(raw))
    None =>
      match self.bytes_body {
        Some(b) if b.length() > 0 => Some(ReadableStream::from_bytes(b))
        _ =>
          match self.text_body {
            Some(s) if s.length() > 0 =>
              Some(ReadableStream::from_bytes(@runtime.encode_utf8(s)))
            _ => None
          }
      }
  }
}

///|
/// Return the response body as `Bytes` (synchronous, for in-memory responses).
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
/// Return the response body decoded as UTF-8 text (synchronous, for in-memory responses).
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
/// Asynchronously consume the response body as raw `Bytes`.
pub async fn Response::read_bytes(
  self : Response,
) -> Bytes raise @runtime.HostError {
  match self.bytes_body {
    Some(b) => b
    None =>
      match self.text_body {
        Some(s) => @runtime.encode_utf8(s)
        None =>
          match self.raw_resp {
            Some(raw) if js_resp_has_fn(raw, "arrayBuffer") => {
              let v = @runtime.await_js(js_resp_bytes_promise(raw))
              @cf_sys.js_as_bytes(v) catch {
                @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
              }
            }
            _ =>
              match self.stream_body {
                Some(stream) => ReadableStream::from_js(stream).read_all()
                None => b""
              }
          }
      }
  }
}

///|
/// Asynchronously consume the response body as UTF-8 text.
pub async fn Response::read_text(
  self : Response,
) -> String raise @runtime.HostError {
  match self.text_body {
    Some(s) => s
    None =>
      match self.bytes_body {
        Some(b) => @runtime.decode_utf8_lossy(b)
        None =>
          match self.raw_resp {
            Some(raw) if js_resp_has_fn(raw, "text") =>
              @cf_sys.js_as_string(@runtime.await_js(js_resp_text_promise(raw)))
            _ => @runtime.decode_utf8_lossy(self.read_bytes())
          }
      }
  }
}

///|
/// Asynchronously consume the response body and parse it as JSON.
pub async fn Response::read_json(
  self : Response,
) -> @json.Json raise @runtime.HostError {
  @runtime.parse_json(self.read_text())
}

///|
/// Asynchronously cancel any underlying streaming response body.
#warnings("-67-24")
pub async fn Response::cancel(self : Response) -> Unit raise @runtime.HostError {
  match self.stream_body {
    Some(stream) => cancel_js_stream(stream)
    None => ()
  }
}

///|
/// Convert directly into a native Cloudflare Workers JS `Response`.
pub fn Response::to_js_response(self : Response) -> @cf_sys.JsValue {
  // Zero-copy passthrough when forwarding an unmodified native V8 Response.
  match self.raw_resp {
    Some(raw) if self.extra_headers is None &&
      self.content_type is None &&
      js_is_native_response(raw) => return raw
    _ => ()
  }
  // Null-body statuses (204/205/304) must never carry a body or stream.
  if is_null_body_status(self.status) {
    match self.stream_body {
      Some(s) => cancel_js_stream(s)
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
  let meta_json : @json.Json = {
    "status": self.status,
    "headers": ToJson::to_json(headers),
  }
  {
    meta: @runtime.stringify_json(meta_json),
    body: if is_null_body_status(self.status) {
      b""
    } else {
      self.body_bytes()
    },
  }
}
