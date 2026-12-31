///|
extern "js" fn js_req_method(raw : @runtime.JsAny) -> String =
  #| (r) => (r.method || "GET").toUpperCase()

///|
extern "js" fn js_req_url(raw : @runtime.JsAny) -> String =
  #| (r) => r.url || "https://localhost/"

///|
extern "js" fn js_req_header(
  raw : @runtime.JsAny,
  name : String,
) -> @runtime.JsAny =
  #| (r, name) => r.headers ? r.headers.get(name) : null

///|
extern "js" fn js_req_headers_all(
  raw : @runtime.JsAny,
  name : String,
  push : (String) -> Unit,
) -> Unit =
  #| (r, name, push) => {
  #|   const h = r && r.headers;
  #|   if (!h) return;
  #|   const target = name.toLowerCase();
  #|   if (target === "set-cookie" && typeof h.getSetCookie === "function") {
  #|     for (const v of h.getSetCookie()) push(String(v));
  #|     return;
  #|   }
  #|   let found = false;
  #|   if (typeof h.entries === "function") {
  #|     for (const [k, v] of h.entries()) {
  #|       if (String(k).toLowerCase() === target) {
  #|         push(String(v));
  #|         found = true;
  #|       }
  #|     }
  #|     if (found) return;
  #|   } else if (typeof h.forEach === "function") {
  #|     h.forEach((v, k) => {
  #|       if (String(k).toLowerCase() === target) {
  #|         push(String(v));
  #|         found = true;
  #|       }
  #|     });
  #|     if (found) return;
  #|   }
  #|   if (typeof h.get === "function") {
  #|     const v = h.get(name);
  #|     if (v !== null && v !== undefined) push(String(v));
  #|   }
  #| }

///|
extern "js" fn js_req_headers_for_each(
  raw : @runtime.JsAny,
  push : (String, String) -> Unit,
) -> Unit =
  #| (r, push) => {
  #|   const h = r && r.headers;
  #|   if (!h) return;
  #|   const hasGetSetCookie = typeof h.getSetCookie === "function";
  #|   if (typeof h.entries === "function") {
  #|     for (const [k, v] of h.entries()) {
  #|       const key = String(k);
  #|       if (hasGetSetCookie && key.toLowerCase() === "set-cookie") continue;
  #|       push(key, String(v));
  #|     }
  #|   } else if (typeof h.forEach === "function") {
  #|     h.forEach((v, k) => {
  #|       const key = String(k);
  #|       if (hasGetSetCookie && key.toLowerCase() === "set-cookie") return;
  #|       push(key, String(v));
  #|     });
  #|   }
  #|   if (hasGetSetCookie) {
  #|     for (const v of h.getSetCookie()) {
  #|       push("set-cookie", String(v));
  #|     }
  #|   }
  #| }

///|
extern "js" fn js_req_bytes_promise(raw : @runtime.JsAny) -> @runtime.JsAny =
  #| (r) => r.arrayBuffer().then((buf) => new Uint8Array(buf))

///|
fn parse_upper_method(m : String) -> Method {
  match m {
    "GET" => Method::Get
    "POST" => Method::Post
    "PUT" => Method::Put
    "PATCH" => Method::Patch
    "DELETE" => Method::Delete
    "HEAD" => Method::Head
    "OPTIONS" => Method::Options
    other => Method::Other(other)
  }
}

///|
/// Incoming HTTP request backed directly by V8's native `Request` on the `js` target.
pub struct Request {
  http_method : Method
  url : Url
  priv mut params : Map[String, String]?
  priv locals : Map[Int, TypedBox]
  priv raw_req : @runtime.JsAny?
  priv fallback_headers : Headers?
  priv mut cached_text : String?
  priv mut cached_bytes : Bytes?
  priv fallback_cf : @cf_sys.JsValue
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
    params: None,
    locals: Map([]),
    raw_req: None,
    fallback_headers: Some(headers),
    cached_text: None,
    cached_bytes: Some(body),
    fallback_cf: @cf_sys.js_null(),
    body_state: Unread,
  }
}

///|
/// Wrap a native Cloudflare Workers JS `Request` without reading headers or body eagerly.
pub fn Request::from_js(raw : @runtime.JsAny) -> Request {
  {
    http_method: parse_upper_method(js_req_method(raw)),
    url: Url::parse(js_req_url(raw)),
    params: None,
    locals: Map([]),
    raw_req: Some(raw),
    fallback_headers: None,
    cached_text: None,
    cached_bytes: None,
    fallback_cf: @cf_sys.js_null(),
    body_state: Unread,
  }
}

///|
/// Build a `Request` from a serialized fetch event payload (compatibility helper).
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
      let cf = match obj.get("cf") {
        Some(value) => @runtime.json_to_js_val(value)
        None => @cf_sys.js_null()
      }
      let req = Request::new(
        Method::parse(method_str),
        Url::parse(url_str),
        headers~,
        body=payload.body,
      )
      { ..req, fallback_cf: cf }
    }
    _ => raise @runtime.HostError("Invalid request metadata JSON")
  }
}

///|
/// Lazily read the request body as UTF-8 text (cached after first read).
pub async fn Request::text(self : Request) -> String raise @runtime.HostError {
  if self.body_state == Streaming || self.body_state == Reading ||
    self.body_state == Failed {
    raise @runtime.HostError("Body already used")
  }
  match self.cached_text {
    Some(s) => {
      self.body_state = Buffered
      s
    }
    None =>
      match self.cached_bytes {
        Some(b) => {
          let s = @runtime.decode_utf8_lossy(b)
          self.cached_text = Some(s)
          self.body_state = Buffered
          s
        }
        None => {
          self.body_state = Reading
          let b = self.read_raw_bytes()
          self.cached_bytes = Some(b)
          let s = @runtime.decode_utf8_lossy(b)
          self.cached_text = Some(s)
          self.body_state = Buffered
          s
        }
      }
  }
}

///|
/// Lazily parse the request body as JSON.
pub async fn Request::json(
  self : Request,
) -> @json.Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
/// Read the raw request body bytes once, caching them so a later `text()` call
/// decodes the ORIGINAL bytes rather than re-encoding a lossy string. On error
/// the body state is marked `Failed` (never left `Unread`).
async fn Request::read_raw_bytes(
  self : Request,
) -> Bytes raise @runtime.HostError {
  match self.raw_req {
    Some(raw) => {
      errdefer { self.body_state = Failed }
      @js_ffi.js_as_bytes(@runtime.await_js(js_req_bytes_promise(raw)))
    }
    None => b""
  }
}

///|
fn Request::has_buffered_body(self : Request) -> Bool {
  self.body_state == Buffered ||
    (self.raw_req is None && self.cached_bytes is Some(_))
}

///|
fn Request::cache_buffered_body(self : Request, bytes : Bytes) -> Unit {
  self.cached_bytes = Some(bytes)
  self.body_state = Buffered
}

///|
/// Lazily read the raw request body bytes (cached after first read).
pub async fn Request::bytes(self : Request) -> Bytes raise @runtime.HostError {
  if self.body_state == Streaming || self.body_state == Reading ||
    self.body_state == Failed {
    raise @runtime.HostError("Body already used")
  }
  match self.cached_bytes {
    Some(b) => {
      self.body_state = Buffered
      b
    }
    None =>
      match self.cached_text {
        Some(s) => {
          let b = @runtime.encode_utf8(s)
          self.cached_bytes = Some(b)
          self.body_state = Buffered
          b
        }
        None => {
          self.body_state = Reading
          let b = self.read_raw_bytes()
          self.cached_bytes = Some(b)
          self.body_state = Buffered
          b
        }
      }
  }
}

///|
/// Look up a request header by name (case-insensitive, RFC Fetch semantics:
/// repeated values are joined with `", "`, or `"; "` for `cookie`).
pub fn Request::header(self : Request, name : String) -> String? {
  match self.raw_req {
    Some(raw) => {
      let v = js_req_header(raw, name)
      if @js_ffi.js_is_nullish(v) {
        None
      } else {
        Some(@js_ffi.js_as_string(v))
      }
    }
    None =>
      match self.fallback_headers {
        Some(h) => combine_header_values(name, h.get_all(name))
        None => None
      }
  }
}

///|
/// Return all values for a request header by name (case-insensitive).
///
/// For native JS `Request::from_js`, `set-cookie` values are read individually
/// via `Headers.getSetCookie()`; other repeated headers reflect the entries
/// exposed by the underlying `Headers` object (note that Web Fetch `Headers`
/// combines non-`set-cookie` duplicates on insertion).
pub fn Request::headers_all(self : Request, name : String) -> Array[String] {
  match self.raw_req {
    Some(raw) => {
      let out : Array[String] = []
      js_req_headers_all(raw, name, fn(v) { out.push(v) })
      out
    }
    None =>
      match self.fallback_headers {
        Some(h) => h.get_all(name)
        None => []
      }
  }
}

///|
/// Return a copy of all request headers preserving insertion order and
/// individual `set-cookie` entries.
pub fn Request::headers(self : Request) -> Headers {
  let out = Headers::new()
  match self.raw_req {
    Some(raw) => js_req_headers_for_each(raw, fn(k, v) { out.append(k, v) })
    None =>
      match self.fallback_headers {
        Some(h) =>
          for pair in h.items {
            out.append(pair.0, pair.1)
          }
        None => ()
      }
  }
  out
}

///|
/// Set route parameters captured by the router.
pub fn Request::set_params(self : Request, params : Map[String, String]) -> Unit {
  self.params = Some(params)
}

///|
/// Look up a route parameter captured by the router.
pub fn Request::param(self : Request, name : String) -> String? {
  match self.params {
    Some(p) => p.get(name)
    None => None
  }
}

///|
/// Look up a query parameter from the request URL.
pub fn Request::query(self : Request, name : String) -> String? {
  self.url.query_get(name)
}

///|
extern "js" fn js_req_cf(raw : @runtime.JsAny) -> @runtime.JsAny =
  #| (raw) => (raw && raw.cf) ? raw.cf : null

///|
/// Access Cloudflare's `request.cf` metadata directly from the native request
/// with zero `JSON.stringify` overhead.
pub fn Request::cf(self : Request) -> CfProperties {
  match self.raw_req {
    Some(raw) => CfProperties::from_js_value(js_req_cf(raw))
    None => CfProperties::from_js_value(self.fallback_cf)
  }
}
