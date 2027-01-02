///|
/// Body consumption state tracked on `Request` to prevent double-consumption
/// and to make `bytes()` → `body_stream()` replay consistent.
#derive(Eq)
priv enum BodyState {
  Unread
  Reading
  Buffered
  Streaming
  Failed
}

///|
/// Shared mutable body state cell so `Request::with_pathname` views (used by
/// mounted sub-routers) share consumption state and buffered caches with the
/// parent `Request`.
priv struct BodyCell {
  mut cached_text : String?
  mut cached_bytes : Bytes?
  mut state : BodyState
}

///|
extern "js" fn js_req_method(raw : @cf_sys.JsValue) -> String =
  #| (r) => (r.method || "GET").toUpperCase()

///|
extern "js" fn js_req_url(raw : @cf_sys.JsValue) -> String =
  #| (r) => r.url || "https://localhost/"

///|
extern "js" fn js_obj_header_get(
  raw : @cf_sys.JsValue,
  name : String,
) -> @cf_sys.JsValue =
  #| (r, name) => r && r.headers && typeof r.headers.get === "function" ? r.headers.get(name) : null

///|
extern "js" fn js_obj_headers_all(
  raw : @cf_sys.JsValue,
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
extern "js" fn js_obj_headers_for_each(
  raw : @cf_sys.JsValue,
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
extern "js" fn js_req_bytes_promise(raw : @cf_sys.JsValue) -> @cf_sys.JsPromise =
  #| (r) => {
  #|   try { return r.arrayBuffer().then((buf) => new Uint8Array(buf)); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_is_cf_object(v : @cf_sys.JsValue) -> Bool =
  #| (v) => v !== null && v !== undefined && typeof v === "object" && !Array.isArray(v)

///|
extern "js" fn js_is_native_request(v : @cf_sys.JsValue) -> Bool =
  #| (v) => typeof Request === "function" && v instanceof Request

///|
extern "js" fn js_req_url_matches(
  raw : @cf_sys.JsValue,
  pathname : String,
  search : String,
) -> Bool =
  #| (r, pathname, search) => {
  #|   try {
  #|     const u = new URL(r.url || "https://localhost/");
  #|     return u.pathname === pathname && u.search === search;
  #|   } catch (_) {
  #|     return false;
  #|   }
  #| }

///|
extern "js" fn js_clone_native_request(
  raw : @cf_sys.JsValue,
  pathname : String,
  search : String,
  buffered_body : @cf_sys.JsValue,
  override_headers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (raw, pathname, search, bufferedBody, overrideHeaders) => {
  #|   try {
  #|     const u = new URL(raw.url || "https://localhost/");
  #|     u.pathname = pathname;
  #|     u.search = search;
  #|     const headers = overrideHeaders !== undefined ? new Headers(overrideHeaders) : raw.headers;
  #|     if (bufferedBody !== undefined) {
  #|       const method = (raw.method || "GET").toUpperCase();
  #|       const init = { method, headers };
  #|       if (method !== "GET" && method !== "HEAD" && bufferedBody.byteLength > 0) {
  #|         init.body = bufferedBody;
  #|       }
  #|       const req = new Request(u.toString(), init);
  #|       if (init.body !== undefined) {
  #|         Object.defineProperty(req, "__mf_body_bytes", {
  #|           value: bufferedBody instanceof Uint8Array ? bufferedBody.slice() : new Uint8Array(bufferedBody),
  #|           enumerable: false,
  #|           configurable: true,
  #|         });
  #|       }
  #|       return { ok: true, value: req };
  #|     }
  #|     if (overrideHeaders !== undefined) {
  #|       const method = (raw.method || "GET").toUpperCase();
  #|       const init = { method, headers };
  #|       if (method !== "GET" && method !== "HEAD" && raw.body != null) {
  #|         init.body = raw.body;
  #|         init.duplex = "half";
  #|       }
  #|       return { ok: true, value: new Request(u.toString(), init) };
  #|     }
  #|     return { ok: true, value: new Request(u.toString(), raw) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_build_request(
  url : String,
  http_method : String,
  header_pairs : @cf_sys.JsValue,
  body : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (url, method, headerPairs, body) => {
  #|   try {
  #|     const m = method.toUpperCase();
  #|     const headers = new Headers();
  #|     for (let i = 0; i < headerPairs.length; i++) {
  #|       headers.append(headerPairs[i][0], headerPairs[i][1]);
  #|     }
  #|     const init = { method: m, headers };
  #|     if (m !== "GET" && m !== "HEAD" && body !== undefined && body.byteLength > 0) {
  #|       init.body = body;
  #|     }
  #|     const req = new Request(url, init);
  #|     if (init.body !== undefined) {
  #|       Object.defineProperty(req, "__mf_body_bytes", {
  #|         value: body instanceof Uint8Array ? body.slice() : new Uint8Array(body),
  #|         enumerable: false,
  #|         configurable: true,
  #|       });
  #|     }
  #|     return { ok: true, value: req };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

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
/// Combine repeated header values according to RFC Fetch `Headers.get`
/// semantics: `cookie` joins with `"; "`, all other headers join with `", "`.
fn combine_header_values(name : String, values : Array[String]) -> String? {
  if values.length() == 0 {
    None
  } else if values.length() == 1 {
    Some(values[0])
  } else if name.equal_ignore_ascii_case("cookie") {
    Some(values.join("; "))
  } else {
    Some(values.join(", "))
  }
}

///|
/// Incoming HTTP request backed directly by V8's native `Request`.
pub struct Request {
  http_method : Method
  url : Url
  priv mut params : Map[String, String]?
  priv locals : Map[Int, () -> Unit]
  priv raw_req : @cf_sys.JsValue?
  priv fallback_headers : Headers?
  priv body_cell : BodyCell
}

///|
/// Construct a synthetic `Request` (primarily for unit tests).
pub fn Request::new(
  http_method : Method,
  url : Url,
  headers? : &ToHeaders,
  body~ : Bytes = b"",
) -> Request {
  let resolved_headers = match headers {
    Some(h) => Headers::from(h)
    None => Headers::new()
  }
  {
    http_method,
    url,
    params: None,
    locals: Map([]),
    raw_req: None,
    fallback_headers: Some(resolved_headers),
    body_cell: { cached_text: None, cached_bytes: Some(body), state: Unread },
  }
}

///|
/// Wrap a native Cloudflare Workers JS `Request` without reading headers or body eagerly.
pub fn Request::from_js(raw : @cf_sys.JsValue) -> Request {
  {
    http_method: parse_upper_method(js_req_method(raw)),
    url: Url::parse(js_req_url(raw)),
    params: None,
    locals: Map([]),
    raw_req: Some(raw),
    fallback_headers: None,
    body_cell: { cached_text: None, cached_bytes: None, state: Unread },
  }
}

///|
/// Convert this `Request` into a native V8 `Request` suitable for forwarding
/// directly to `fetch`, a Service binding, or a Durable Object stub (preserving
/// method, headers, streaming body, and WebSocket upgrade headers).
pub fn Request::to_js_request(
  self : Request,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  if self.body_cell.state == Streaming ||
    self.body_cell.state == Reading ||
    self.body_cell.state == Failed {
    raise @cf_sys.CfError::from_message("Body already used")
  }
  match self.raw_req {
    Some(raw) => {
      let override_headers_js = match self.fallback_headers {
        Some(h) => @cf_sys.headers_init_to_js(h.entries())
        None => @cf_sys.js_undefined()
      }
      if self.body_cell.state == Buffered {
        let bytes = match self.body_cell.cached_bytes {
          Some(b) => b
          None =>
            match self.body_cell.cached_text {
              Some(s) => @cf_sys.encode_utf8(s)
              None => b""
            }
        }
        unwrap_http_envelope(
          js_clone_native_request(
            raw,
            self.url.pathname,
            self.url.search,
            @cf_sys.js_from_bytes(bytes),
            override_headers_js,
          ),
        )
      } else if self.fallback_headers is None &&
        js_is_native_request(raw) &&
        js_req_url_matches(raw, self.url.pathname, self.url.search) {
        if !@cf_sys.js_is_nullish(@cf_sys.js_object_get(raw, "body")) {
          self.body_cell.state = Streaming
        }
        raw
      } else {
        let cloned = unwrap_http_envelope(
          js_clone_native_request(
            raw,
            self.url.pathname,
            self.url.search,
            @cf_sys.js_undefined(),
            override_headers_js,
          ),
        )
        if !@cf_sys.js_is_nullish(@cf_sys.js_object_get(raw, "body")) {
          self.body_cell.state = Streaming
        }
        cloned
      }
    }
    None => {
      let full_url = if self.url.scheme.length() > 0 &&
        self.url.host.length() > 0 {
        "\{self.url.scheme}://\{self.url.host}\{self.url.pathname}\{self.url.search}"
      } else {
        "https://localhost\{self.url.pathname}\{self.url.search}"
      }
      let body_js = match self.body_cell.cached_bytes {
        Some(b) => @cf_sys.js_from_bytes(b)
        None =>
          match self.body_cell.cached_text {
            Some(s) => @cf_sys.js_from_bytes(@cf_sys.encode_utf8(s))
            None => @cf_sys.js_undefined()
          }
      }
      unwrap_http_envelope(
        js_build_request(
          full_url,
          self.http_method.to_string(),
          @cf_sys.headers_init_to_js(self.headers().entries()),
          body_js,
        ),
      )
    }
  }
}

///|
/// Lazily read the request body as UTF-8 text (cached after first read).
pub async fn Request::text(self : Request) -> String raise @cf_sys.CfError {
  if self.body_cell.state == Streaming ||
    self.body_cell.state == Reading ||
    self.body_cell.state == Failed {
    raise @cf_sys.CfError::from_message("Body already used")
  }
  match self.body_cell.cached_text {
    Some(s) => {
      self.body_cell.state = Buffered
      s
    }
    None =>
      match self.body_cell.cached_bytes {
        Some(b) => {
          let s = @cf_sys.decode_utf8_lossy(b)
          self.body_cell.cached_text = Some(s)
          self.body_cell.state = Buffered
          s
        }
        None => {
          self.body_cell.state = Reading
          let b = self.read_raw_bytes()
          self.body_cell.cached_bytes = Some(b)
          let s = @cf_sys.decode_utf8_lossy(b)
          self.body_cell.cached_text = Some(s)
          self.body_cell.state = Buffered
          s
        }
      }
  }
}

///|
/// Lazily parse the request body as JSON.
pub async fn Request::json(
  self : Request,
) -> @json.Json raise @cf_sys.CfError {
  @cf_sys.parse_json(self.text())
}

///|
/// Read the raw request body bytes once, caching them so a later `text()` call
/// decodes the ORIGINAL bytes rather than re-encoding a lossy string. On error
/// the body state is marked `Failed` (never left `Unread`).
async fn Request::read_raw_bytes(
  self : Request,
) -> Bytes raise @cf_sys.CfError {
  match self.raw_req {
    Some(raw) => {
      errdefer {
        self.body_cell.state = Failed
      }
      let v = @cf_sys.await_promise(js_req_bytes_promise(raw))
      @cf_sys.js_as_bytes(v)
    }
    None => b""
  }
}

///|
/// Lazily read the raw request body bytes (cached after first read).
pub async fn Request::bytes(self : Request) -> Bytes raise @cf_sys.CfError {
  if self.body_cell.state == Streaming ||
    self.body_cell.state == Reading ||
    self.body_cell.state == Failed {
    raise @cf_sys.CfError::from_message("Body already used")
  }
  match self.body_cell.cached_bytes {
    Some(b) => {
      self.body_cell.state = Buffered
      b
    }
    None =>
      match self.body_cell.cached_text {
        Some(s) => {
          let b = @cf_sys.encode_utf8(s)
          self.body_cell.cached_bytes = Some(b)
          self.body_cell.state = Buffered
          b
        }
        None => {
          self.body_cell.state = Reading
          let b = self.read_raw_bytes()
          self.body_cell.cached_bytes = Some(b)
          self.body_cell.state = Buffered
          b
        }
      }
  }
}

///|
/// Look up a request header by name (case-insensitive, RFC Fetch semantics:
/// repeated values are joined with `", "`, or `"; "` for `cookie`).
pub fn Request::header(self : Request, name : String) -> String? {
  match self.fallback_headers {
    Some(h) => combine_header_values(name, h.get_all(name))
    None =>
      match self.raw_req {
        Some(raw) => {
          let v = js_obj_header_get(raw, name)
          if @cf_sys.js_is_nullish(v) {
            None
          } else {
            Some(@cf_sys.js_as_string(v))
          }
        }
        None => None
      }
  }
}

///|
/// Return all values for a request header by name (case-insensitive).
pub fn Request::headers_all(self : Request, name : String) -> Array[String] {
  match self.fallback_headers {
    Some(h) => h.get_all(name)
    None =>
      match self.raw_req {
        Some(raw) => {
          let out : Array[String] = []
          js_obj_headers_all(raw, name, fn(v) { out.push(v) })
          out
        }
        None => []
      }
  }
}

///|
/// Return a copy of all request headers preserving insertion order and
/// individual `set-cookie` entries.
pub fn Request::headers(self : Request) -> Headers {
  let out = Headers::new()
  match self.fallback_headers {
    Some(h) =>
      for pair in h.items {
        out.append(pair.0, pair.1)
      }
    None =>
      match self.raw_req {
        Some(raw) => js_obj_headers_for_each(raw, fn(k, v) { out.append(k, v) })
        None => ()
      }
  }
  out
}

///|
/// Extract a Bearer token from the `Authorization` header (case-insensitive
/// `Bearer` scheme prefix), trimming surrounding whitespace and returning
/// `None` when absent, non-Bearer, or empty.
pub fn Request::bearer_token(self : Request) -> String? {
  match self.header("authorization") {
    None => None
    Some(raw) => {
      let trimmed = raw.trim().to_owned()
      if trimmed.length() < 7 {
        return None
      }
      let prefix = trimmed[:6].to_owned()
      let sep = trimmed[6:7]
      if !prefix.equal_ignore_ascii_case("bearer") ||
        (sep != " " && sep != "\t") {
        return None
      }
      let token = trimmed[7:].to_owned().trim().to_owned()
      if token.length() == 0 {
        None
      } else {
        Some(token)
      }
    }
  }
}

///|
/// Set route parameters captured by the router.
pub fn Request::set_params(
  self : Request,
  params : Map[String, String],
) -> Unit {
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
/// Look up a required route parameter, raising `HttpError::json(400, ...)` if
/// missing or empty.
pub fn Request::param_required(
  self : Request,
  name : String,
) -> String raise HttpError {
  match self.param(name) {
    Some(v) if v.length() > 0 => v
    _ =>
      raise HttpError::json(400, {
        "error": "missing_param",
        "message": "Missing required parameter: \{name}",
      })
  }
}

///|
/// Look up a query parameter from the request URL.
pub fn Request::query(self : Request, name : String) -> String? {
  self.url.query_get(name)
}

///|
/// Look up all decoded values for a query parameter from the request URL.
pub fn Request::query_all(self : Request, name : String) -> Array[String] {
  self.url.query_get_all(name)
}

///|
/// Look up an integer query parameter from the request URL, falling back to
/// `default` and optionally clamping to `[min, max]`.
pub fn Request::query_int(
  self : Request,
  name : String,
  default : Int32,
  min? : Int32,
  max? : Int32,
) -> Int32 {
  let mut val = self.url.query_int(name, default)
  match min {
    Some(lo) if val < lo => val = lo
    _ => ()
  }
  match max {
    Some(hi) if val > hi => val = hi
    _ => ()
  }
  val
}

///|
/// Look up a 64-bit integer query parameter from the request URL using
/// `@cf_sys.parse_int64`, falling back to `default`.
pub fn Request::query_int64(
  self : Request,
  name : String,
  default : Int64,
) -> Int64 {
  match self.query(name) {
    Some(raw) => @cf_sys.parse_int64(raw).unwrap_or(default)
    None => default
  }
}

///|
/// Store a typed value in this request's per-request locals map.
pub fn[T] Request::set_local(
  self : Request,
  key : TypedKey[T],
  value : T,
) -> Unit {
  self.locals.set(key.id, fn() { key.slot.val = Some(value) })
}

///|
/// Look up a typed value from this request's per-request locals map.
pub fn[T] Request::get_local(self : Request, key : TypedKey[T]) -> T? {
  match self.locals.get(key.id) {
    Some(load) => {
      key.slot.val = None
      load()
      let val = key.slot.val
      key.slot.val = None
      val
    }
    None => None
  }
}

///|
/// Look up a required typed value from this request's locals, raising
/// `HttpError::new(status)` (default `401`) if absent.
pub fn[T] Request::require_local(
  self : Request,
  key : TypedKey[T],
  status? : Int32 = 401,
) -> T raise HttpError {
  match self.get_local(key) {
    Some(val) => val
    None => raise HttpError::new(status)
  }
}

///|
/// Remove a typed value from this request's per-request locals map.
pub fn[T] Request::remove_local(self : Request, key : TypedKey[T]) -> Unit {
  self.locals.remove(key.id)
}

///|
/// Return a request view with `url.pathname` replaced while preserving
/// method, query, headers, shared body consumption state/caches, and shared
/// per-request locals.
pub fn Request::with_pathname(self : Request, pathname : String) -> Request {
  { ..self, url: { ..self.url, pathname, }, }
}

///|
/// Return a request view with header `name` set to `value` while preserving
/// method, URL, other headers, shared body consumption state/caches, and
/// shared per-request locals.
pub fn Request::with_header(
  self : Request,
  name : String,
  value : String,
) -> Request {
  let headers = self.headers()
  headers.set(name, value)
  { ..self, fallback_headers: Some(headers) }
}

///|
/// Return a request view with its query string replaced by `params`
/// (RFC 3986 percent-encoded) while preserving method, scheme, host, pathname,
/// headers, shared body consumption state/caches, and shared per-request locals.
pub fn Request::with_query(
  self : Request,
  params : Array[(String, String)],
) -> Request {
  let search = if params.length() == 0 {
    ""
  } else {
    let buf = StringBuilder()
    buf.write_char('?')
    for i = 0; i < params.length(); i = i + 1 {
      if i > 0 {
        buf.write_char('&')
      }
      buf.write_string(percent_encode(params[i].0))
      buf.write_char('=')
      buf.write_string(percent_encode(params[i].1))
    }
    buf.to_string()
  }
  let raw_url = if self.url.scheme.length() > 0 && self.url.host.length() > 0 {
    "\{self.url.scheme}://\{self.url.host}\{self.url.pathname}\{search}"
  } else {
    "\{self.url.pathname}\{search}"
  }
  { ..self, url: Url::parse(raw_url) }
}

///|
fn empty_incoming_cf() -> @cf_sys.IncomingRequestCfProperties {
  @cf_sys.IncomingRequestCfProperties::from_js_value(@cf_sys.js_object_new()) catch {
    _ => abort("empty object must decode partial IncomingRequestCfProperties")
  }
}

///|
/// Access Cloudflare's typed `request.cf` metadata (`@cf_sys.IncomingRequestCfProperties`)
/// directly from the native request with zero `JSON.stringify` overhead.
/// Returns an all-`None` `IncomingRequestCfProperties` when `request.cf` is absent
/// (for example, on synthetic `Request::new` values or local tests).
pub fn Request::cf(self : Request) -> @cf_sys.IncomingRequestCfProperties {
  match self.raw_req {
    Some(raw) => {
      let v = @cf_sys.js_object_get(raw, "cf")
      if !js_is_cf_object(v) {
        empty_incoming_cf()
      } else {
        @cf_sys.IncomingRequestCfProperties::from_js_value(v) catch {
          _ => empty_incoming_cf()
        }
      }
    }
    None => empty_incoming_cf()
  }
}
