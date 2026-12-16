///|
extern "js" fn js_percent_decode(input : String) -> String =
  #| (s) => {
  #|   const spaced = s.replace(/\+/g, " ");
  #|   try {
  #|     return decodeURIComponent(spaced);
  #|   } catch (_) {
  #|     return spaced;
  #|   }
  #| }

///|
extern "js" fn js_parse_url(raw : String) -> @runtime.JsAny =
  #| (raw) => {
  #|   const hasScheme = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(raw);
  #|   try {
  #|     const u = hasScheme ? new URL(raw) : new URL(raw, "http://mf.local");
  #|     return { u, hasScheme };
  #|   } catch (_) {
  #|     return { u: new URL("http://mf.local/"), hasScheme: false };
  #|   }
  #| }

///|
extern "js" fn js_url_scheme(parsed : @runtime.JsAny) -> String =
  #| (p) => p.hasScheme ? p.u.protocol.replace(/:$/, "") : ""

///|
extern "js" fn js_url_host(parsed : @runtime.JsAny) -> String =
  #| (p) => p.hasScheme ? p.u.host : ""

///|
extern "js" fn js_url_pathname(parsed : @runtime.JsAny) -> String =
  #| (p) => p.u.pathname || "/"

///|
extern "js" fn js_url_search(parsed : @runtime.JsAny) -> String =
  #| (p) => p.u.search || ""

///|
extern "js" fn js_url_query_get(
  parsed : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (p, key) => p.u.searchParams.get(key)

///|
/// Percent-decode a URL component into a UTF-8 string using V8's `decodeURIComponent`.
pub fn percent_decode(input : String) -> String {
  js_percent_decode(input)
}

///|
/// Parsed URL backed by V8's native `URL` / `URLSearchParams` on the `js` target.
pub struct Url {
  raw : String
  scheme : String
  host : String
  pathname : String
  search : String
  priv js_parsed : @runtime.JsAny
}

///|
/// Parse an absolute (or path-only) URL string using V8's native `URL`.
pub fn Url::parse(raw : String) -> Url {
  let js_parsed = js_parse_url(raw)
  {
    raw,
    scheme: js_url_scheme(js_parsed),
    host: js_url_host(js_parsed),
    pathname: js_url_pathname(js_parsed),
    search: js_url_search(js_parsed),
    js_parsed,
  }
}

///|
/// Look up a decoded query parameter via V8's `URLSearchParams.get`.
pub fn Url::query_get(self : Url, key : String) -> String? {
  let v = js_url_query_get(self.js_parsed, key)
  if @runtime.js_is_nullish(v) {
    None
  } else {
    Some(@runtime.js_as_string(v))
  }
}

///|
/// Look up an integer query parameter, falling back to `default_val`.
pub fn Url::query_int(self : Url, key : String, default_val : Int32) -> Int32 {
  match self.query_get(key) {
    Some(raw) =>
      match @runtime.parse_int(raw) {
        Some(v) => v
        None => default_val
      }
    None => default_val
  }
}
