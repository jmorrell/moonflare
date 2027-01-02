///|
fn unwrap_http_envelope(
  envelope : @cf_sys.JsValue,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  if !@cf_sys.js_as_bool(@cf_sys.js_object_get(envelope, "ok")) {
    let err = @cf_sys.js_object_get(envelope, "error")
    if @cf_sys.js_is_nullish(err) {
      raise @cf_sys.CfError::from_message("HTTP host call failed")
    } else {
      raise @cf_sys.CfError::from_js(err)
    }
  }
  @cf_sys.js_object_get(envelope, "value")
}

///|
extern "js" fn js_build_response(
  body : @cf_sys.JsValue,
  status : Int32,
  status_text : String,
  content_type : @cf_sys.JsValue,
  header_pairs : @cf_sys.JsValue,
  ws : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (body, status, statusText, contentType, headerPairs, ws) => {
  #|   try {
  #|     let headers;
  #|     if (headerPairs !== undefined) {
  #|       headers = new Headers();
  #|       if (contentType !== undefined) headers.append("content-type", contentType);
  #|       for (let i = 0; i < headerPairs.length; i++) {
  #|         headers.append(headerPairs[i][0], headerPairs[i][1]);
  #|       }
  #|     } else if (contentType !== undefined) {
  #|       headers = { "content-type": contentType };
  #|     }
  #|     if (ws !== undefined) {
  #|       const init = { status: 101, webSocket: ws };
  #|       if (headers !== undefined) init.headers = headers;
  #|       return { ok: true, value: new Response(null, init) };
  #|     }
  #|     const init = { status };
  #|     if (statusText) init.statusText = statusText;
  #|     if (headers !== undefined) init.headers = headers;
  #|     return { ok: true, value: new Response(body, init) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_is_native_response(v : @cf_sys.JsValue) -> Bool =
  #| (v) => typeof Response === "function" && v instanceof Response

///|
extern "js" fn js_resp_has_fn(raw : @cf_sys.JsValue, name : String) -> Bool =
  #| (r, name) => Boolean(r && typeof r[name] === "function")

///|
extern "js" fn js_resp_body_used(raw : @cf_sys.JsValue) -> Bool =
  #| (r) => Boolean(r && r.bodyUsed)

///|
extern "js" fn js_resp_body_locked(raw : @cf_sys.JsValue) -> Bool =
  #| (r) => Boolean(r && r.body && r.body.locked)

///|
extern "js" fn js_resp_clone(raw : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (r) => {
  #|   try { return { ok: true, value: r.clone() }; }
  #|   catch (err) { return { ok: false, error: err }; }
  #| }

///|
extern "js" fn js_stream_tee(stream : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (s) => {
  #|   try { return { ok: true, value: s.tee() }; }
  #|   catch (err) { return { ok: false, error: err }; }
  #| }

///|
extern "js" fn js_resp_text_promise(
  raw : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (r) => {
  #|   try { return r.text(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_resp_bytes_promise(
  raw : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (r) => {
  #|   try { return r.arrayBuffer().then((buf) => new Uint8Array(buf)); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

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
priv enum Body {
  Empty
  Text(String)
  Bytes(Bytes)
  Stream(ReadableStream)
  WebSocket(@cf_sys.JsValue)
  Native(@cf_sys.JsValue)
}

///|
/// HTTP response representing both outgoing responses constructed in MoonBit
/// and incoming native V8 `Response` objects (from `fetch`, Durable Objects,
/// and Service bindings) with zero-copy streaming and 101 WebSocket support.
pub struct Response {
  status : Int32
  priv status_text : String
  priv mut content_type : String?
  priv mut extra_headers : Headers?
  priv mut body : Body
  priv url : String
  priv redirected : Bool
}

///|
fn Response::make(
  body : Body,
  status~ : Int32 = 200,
  status_text~ : String = "",
  content_type~ : String? = None,
  extra_headers~ : Headers? = None,
  url~ : String = "",
  redirected~ : Bool = false,
) -> Response {
  { status, status_text, content_type, extra_headers, body, url, redirected }
}

///|
pub fn Response::new(
  body : Bytes,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  let resolved_body = if body.length() == 0 {
    Body::Empty
  } else {
    Body::Bytes(body)
  }
  let extra_headers = Some(
    match headers {
      Some(h) => Headers::from(h)
      None => Headers::new()
    },
  )
  Response::make(resolved_body, status~, extra_headers~)
}

///|
/// Wrap a native V8 `Response` without eagerly buffering its body or copying
/// headers (preserving streaming bodies, `statusText`, and 101 WebSocket upgrades).
pub fn Response::from_js(raw : @cf_sys.JsValue) -> Response {
  let status = @cf_sys.js_as_int(@cf_sys.js_object_get(raw, "status"))
  let raw_st = @cf_sys.js_object_get(raw, "statusText")
  let status_text = if @cf_sys.js_is_nullish(raw_st) {
    ""
  } else {
    @cf_sys.js_as_string(raw_st)
  }
  let raw_url = @cf_sys.js_object_get(raw, "url")
  let url = if @cf_sys.js_is_nullish(raw_url) {
    ""
  } else {
    @cf_sys.js_as_string(raw_url)
  }
  let redirected = @cf_sys.js_as_bool(@cf_sys.js_object_get(raw, "redirected"))
  Response::make(Body::Native(raw), status~, status_text~, url~, redirected~)
}

///|
/// Wrap a `@cf_sys.Response` (for example from `@cf.caches()` or `@cf.fetch`)
/// as a streaming `@http.Response` without buffering its body.
pub fn Response::from_cf(resp : @cf_sys.Response) -> Response {
  Response::from_js(resp.as_js_value())
}

///|
/// Convert this `@http.Response` into a native `@cf_sys.Response` (for example
/// to store in `@cf.caches()` via `cache.put_url(...)`).
pub fn Response::to_cf(self : Response) -> @cf_sys.Response raise @cf_sys.CfError {
  @cf_sys.Response::from_js_value(self.to_js_response())
}

///|
pub fn Response::from_stream_js(
  stream : @cf_sys.JsValue,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  let extra_headers = Some(
    match headers {
      Some(h) => Headers::from(h)
      None => Headers::new()
    },
  )
  Response::make(
    Body::Stream(ReadableStream::from_js_value(stream)),
    status~,
    extra_headers~,
  )
}

///|
pub fn Response::from_websocket_js(
  ws : @cf_sys.JsValue,
  headers? : &ToHeaders,
) -> Response {
  let extra_headers = Some(
    match headers {
      Some(h) => Headers::from(h)
      None => Headers::new()
    },
  )
  Response::make(Body::WebSocket(ws), status=101, extra_headers~)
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
  Response::make(Body::Text(text), status~, content_type~, extra_headers~)
}

///|
///|
/// Build an HTML response from a pre-rendered trusted HTML string without
/// escaping (`text/html; charset=utf-8`). Prefer `Response::html(doc)` with the
/// auto-escaping `Html` builder for any HTML containing dynamic values.
pub fn Response::html_raw(
  html : String,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  let (content_type, extra_headers) = resolve_ct_and_headers(
    "text/html; charset=utf-8", headers,
  )
  Response::make(Body::Text(html), status~, content_type~, extra_headers~)
}

///|
pub fn Response::json(
  value : @json.Json,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  Response::json_str(@cf_sys.stringify_json(value), status~, headers?)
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
  Response::make(Body::Text(raw), status~, content_type~, extra_headers~)
}

///|
pub fn Response::bytes(
  value : Bytes,
  status~ : Int32 = 200,
  content_type~ : String = "application/octet-stream",
  headers? : &ToHeaders,
) -> Response {
  let (ct, extra_headers) = resolve_ct_and_headers(content_type, headers)
  Response::make(Body::Bytes(value), status~, content_type=ct, extra_headers~)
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
  Response::make(Body::Empty, status~, extra_headers=Some(out))
}

///|
pub fn Response::not_found(
  msg~ : String = "Not Found",
  headers? : &ToHeaders,
) -> Response {
  Response::text(msg, status=404, headers?)
}

///|
pub fn Response::error(
  msg : String,
  status~ : Int32 = 500,
  headers? : &ToHeaders,
) -> Response {
  Response::text(msg, status~, headers?)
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
/// Return `true` if this response's body is buffered in memory (empty, text,
/// or bytes) and therefore readable synchronously via `body_text()` /
/// `body_bytes()`. Returns `false` for streamed, WebSocket, and fetched/native
/// responses — use `async` `read_text()`, `read_bytes()`, or `read_json()` for
/// those.
pub fn Response::is_buffered(self : Response) -> Bool {
  match self.body {
    Empty | Text(_) | Bytes(_) => true
    Stream(_) | WebSocket(_) | Native(_) => false
  }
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
      match self.body {
        Native(raw) => js_obj_headers_for_each(raw, fn(k, v) { out.append(k, v) })
        _ => ()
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
/// Return a copy of this response with an added/replaced header, preserving
/// `statusText` and the underlying body/stream/native handle.
pub fn Response::with_header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  let headers = self.materialize_headers()
  headers.set(name, value)
  { ..self, content_type: None, extra_headers: Some(headers) }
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
  { ..self, content_type: None, extra_headers: Some(headers) }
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
      match self.body {
        Native(raw) => {
          let v = js_obj_header_get(raw, name)
          if @cf_sys.js_is_nullish(v) {
            None
          } else {
            Some(@cf_sys.js_as_string(v))
          }
        }
        _ =>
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
      match self.body {
        Native(raw) => {
          let out : Array[String] = []
          js_obj_headers_all(raw, name, fn(v) { out.push(v) })
          out
        }
        _ => self.materialize_headers().get_all(name)
      }
  }
}

///|
/// Return the underlying native JS WebSocket, if this is a WebSocket upgrade.
pub fn Response::websocket_js(self : Response) -> @cf_sys.JsValue? {
  match self.body {
    WebSocket(ws) => Some(ws)
    Native(raw) => {
      let ws = @cf_sys.js_object_get(raw, "webSocket")
      if @cf_sys.js_is_nullish(ws) {
        None
      } else {
        Some(ws)
      }
    }
    _ => None
  }
}

///|
/// Return the underlying native JS `ReadableStream`, if this is a streaming
/// response.
pub fn Response::stream_js(self : Response) -> @cf_sys.JsValue? {
  match self.body {
    Stream(s) => Some(s.as_js_value())
    Native(raw) =>
      if is_null_body_status(self.status) {
        None
      } else {
        let b = @cf_sys.js_object_get(raw, "body")
        if @cf_sys.js_is_nullish(b) {
          None
        } else {
          Some(b)
        }
      }
    _ => None
  }
}

///|
/// Return the response body as a `ReadableStream`, if present.
pub fn Response::body(self : Response) -> ReadableStream? {
  match self.body {
    Stream(s) => Some(s)
    Native(raw) =>
      if is_null_body_status(self.status) {
        None
      } else {
        let b = @cf_sys.js_object_get(raw, "body")
        if @cf_sys.js_is_nullish(b) {
          None
        } else {
          Some(ReadableStream::from_js_value(b))
        }
      }
    Bytes(b) if b.length() > 0 => Some(ReadableStream::from_bytes(b))
    Text(s) if s.length() > 0 =>
      Some(ReadableStream::from_bytes(@cf_sys.encode_utf8(s)))
    _ => None
  }
}

///|
/// Return the response body as `Bytes` synchronously for in-memory responses
/// (`Response::text`, `Response::bytes`, `Response::json`, `Response::new`).
///
/// NOTE: Returns empty `b""` for streamed (`Response::stream` / `Response::sse`)
/// and fetched/native (`fetch`, `ServiceFetcher::fetch`,
/// `DurableObjectStub::fetch`) responses because their bodies live in an async
/// `ReadableStream`. Use `async` `Response::read_bytes()` to read those bodies,
/// or check `Response::is_buffered()`.
pub fn Response::body_bytes(self : Response) -> Bytes {
  match self.body {
    Bytes(b) => b
    Text(s) => @cf_sys.encode_utf8(s)
    Empty | Stream(_) | WebSocket(_) | Native(_) => b""
  }
}

///|
/// Return the response body decoded as UTF-8 text synchronously for in-memory
/// responses (`Response::text`, `Response::bytes`, `Response::json`,
/// `Response::new`).
///
/// NOTE: Returns `""` for streamed (`Response::stream` / `Response::sse`) and
/// fetched/native (`fetch`, `ServiceFetcher::fetch`,
/// `DurableObjectStub::fetch`) responses because their bodies live in an async
/// `ReadableStream`. Use `async` `Response::read_text()` to read those bodies,
/// or check `Response::is_buffered()`.
pub fn Response::body_text(self : Response) -> String {
  match self.body {
    Text(s) => s
    Bytes(b) => @cf_sys.decode_utf8_lossy(b)
    Empty | Stream(_) | WebSocket(_) | Native(_) => ""
  }
}

///|
/// Asynchronously consume the response body as raw `Bytes`.
pub async fn Response::read_bytes(
  self : Response,
) -> Bytes raise @cf_sys.CfError {
  match self.body {
    Empty | WebSocket(_) => b""
    Bytes(b) => b
    Text(s) => @cf_sys.encode_utf8(s)
    Stream(s) => s.read_all()
    Native(raw) =>
      if js_resp_has_fn(raw, "arrayBuffer") {
        let v = @cf_sys.await_promise(js_resp_bytes_promise(raw))
        @cf_sys.js_as_bytes(v)
      } else {
        let b = @cf_sys.js_object_get(raw, "body")
        if @cf_sys.js_is_nullish(b) {
          b""
        } else {
          ReadableStream::from_js_value(b).read_all()
        }
      }
  }
}

///|
/// Asynchronously consume the response body as UTF-8 text.
pub async fn Response::read_text(
  self : Response,
) -> String raise @cf_sys.CfError {
  match self.body {
    Empty | WebSocket(_) => ""
    Text(s) => s
    Bytes(b) => @cf_sys.decode_utf8_lossy(b)
    Stream(s) => @cf_sys.decode_utf8_lossy(s.read_all())
    Native(raw) =>
      if js_resp_has_fn(raw, "text") {
        @cf_sys.js_as_string(@cf_sys.await_promise(js_resp_text_promise(raw)))
      } else {
        @cf_sys.decode_utf8_lossy(self.read_bytes())
      }
  }
}

///|
/// Asynchronously consume the response body and parse it as JSON.
pub async fn Response::read_json(
  self : Response,
) -> @json.Json raise @cf_sys.CfError {
  @cf_sys.parse_json(self.read_text())
}

///|
/// Clone this response so both `self` and the returned copy can be consumed
/// independently (for example, caching one copy while returning the other).
///
/// Buffered responses (`Empty`, `Text`, `Bytes`) clone directly with copied
/// headers. Stream responses are teed via `ReadableStream.tee()`, and native
/// JS `Response` handles are cloned via `response.clone()` (falling back to
/// stream teeing when a mock lacks `.clone()`).
pub fn Response::clone(self : Response) -> Response raise @cf_sys.CfError {
  let cloned_headers = match self.extra_headers {
    Some(h) => Some(Headers::from(h))
    None => None
  }
  match self.body {
    Empty | Text(_) | Bytes(_) =>
      { ..self, extra_headers: cloned_headers }
    WebSocket(_) =>
      raise @cf_sys.CfError::from_message(
        "Cannot clone a WebSocket upgrade response",
      )
    Stream(s) => {
      let pair = unwrap_http_envelope(js_stream_tee(s.as_js_value()))
      let left = ReadableStream::from_js_value(@cf_sys.js_array_get(pair, 0))
      let right = ReadableStream::from_js_value(@cf_sys.js_array_get(pair, 1))
      self.body = Body::Stream(left)
      { ..self, body: Body::Stream(right), extra_headers: cloned_headers }
    }
    Native(raw) => {
      let ws = @cf_sys.js_object_get(raw, "webSocket")
      if !@cf_sys.js_is_nullish(ws) {
        raise @cf_sys.CfError::from_message(
          "Cannot clone a WebSocket upgrade response",
        )
      }
      if js_resp_body_used(raw) {
        raise @cf_sys.CfError::from_message(
          "Response body has already been consumed",
        )
      }
      if js_resp_body_locked(raw) {
        raise @cf_sys.CfError::from_message("Response body is locked")
      }
      if js_resp_has_fn(raw, "clone") {
        let cloned_raw = unwrap_http_envelope(js_resp_clone(raw))
        {
          ..self,
          body: Body::Native(cloned_raw),
          extra_headers: cloned_headers,
        }
      } else {
        let raw_body = @cf_sys.js_object_get(raw, "body")
        if is_null_body_status(self.status) || @cf_sys.js_is_nullish(raw_body) {
          { ..self, extra_headers: cloned_headers }
        } else {
          let pair = unwrap_http_envelope(js_stream_tee(raw_body))
          let left = ReadableStream::from_js_value(
            @cf_sys.js_array_get(pair, 0),
          )
          let right = ReadableStream::from_js_value(
            @cf_sys.js_array_get(pair, 1),
          )
          let headers = self.materialize_headers()
          self.content_type = None
          self.extra_headers = Some(headers)
          self.body = Body::Stream(left)
          {
            ..self,
            content_type: None,
            extra_headers: Some(Headers::from(headers)),
            body: Body::Stream(right),
          }
        }
      }
    }
  }
}

///|
/// Asynchronously cancel any underlying streaming response body.
pub async fn Response::cancel(self : Response) -> Unit raise @cf_sys.CfError {
  match self.body {
    Stream(s) => s.cancel()
    Native(raw) => {
      let b = @cf_sys.js_object_get(raw, "body")
      if !@cf_sys.js_is_nullish(b) {
        ReadableStream::from_js_value(b).cancel()
      }
    }
    Empty | Text(_) | Bytes(_) | WebSocket(_) => ()
  }
}

///|
/// Convert directly into a native Cloudflare Workers JS `Response`.
///
/// Raises `CfError` if header names/values, HTTP status, or stream state are
/// invalid (e.g., CRLF in a header value or wrapping an already-consumed body).
pub fn Response::to_js_response(
  self : Response,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  // Zero-copy passthrough when forwarding an unmodified native V8 Response.
  match self.body {
    Native(raw) if self.extra_headers is None &&
      self.content_type is None &&
      js_is_native_response(raw) => return raw
    _ => ()
  }
  let ct_js = match self.content_type {
    Some(ct) => @cf_sys.js_from_string(ct)
    None => @cf_sys.js_undefined()
  }
  let pairs_js = match self.extra_headers {
    Some(h) => @cf_sys.headers_init_to_js(h.items)
    None => @cf_sys.js_undefined()
  }
  let null_body = is_null_body_status(self.status)
  let (js_body, js_ws) : (@cf_sys.JsValue, @cf_sys.JsValue) = match self.body {
    Empty => (@cf_sys.js_null(), @cf_sys.js_undefined())
    Text(s) =>
      if null_body {
        (@cf_sys.js_null(), @cf_sys.js_undefined())
      } else {
        (@cf_sys.js_from_string(s), @cf_sys.js_undefined())
      }
    Bytes(b) =>
      if null_body {
        (@cf_sys.js_null(), @cf_sys.js_undefined())
      } else {
        (@cf_sys.js_from_bytes(b), @cf_sys.js_undefined())
      }
    Stream(s) =>
      if null_body {
        cancel_js_stream(s.as_js_value())
        (@cf_sys.js_null(), @cf_sys.js_undefined())
      } else {
        (s.as_js_value(), @cf_sys.js_undefined())
      }
    WebSocket(ws) => (@cf_sys.js_null(), ws)
    Native(raw) => {
      let raw_ws = @cf_sys.js_object_get(raw, "webSocket")
      if !@cf_sys.js_is_nullish(raw_ws) {
        (@cf_sys.js_null(), raw_ws)
      } else {
        let raw_body = @cf_sys.js_object_get(raw, "body")
        if null_body {
          if !@cf_sys.js_is_nullish(raw_body) {
            cancel_js_stream(raw_body)
          }
          (@cf_sys.js_null(), @cf_sys.js_undefined())
        } else if js_resp_body_used(raw) {
          raise @cf_sys.CfError::from_message(
            "Response body has already been consumed",
          )
        } else if @cf_sys.js_is_nullish(raw_body) {
          (@cf_sys.js_null(), @cf_sys.js_undefined())
        } else {
          (raw_body, @cf_sys.js_undefined())
        }
      }
    }
  }
  unwrap_http_envelope(
    js_build_response(
      js_body,
      self.status,
      self.status_text,
      ct_js,
      pairs_js,
      js_ws,
    ),
  )
}
