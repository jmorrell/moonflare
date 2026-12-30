///|
extern "js" fn js_percent_decode(input : String) -> String =
  #| (s) => {
  #|   const bytes = new TextEncoder().encode(s);
  #|   const out = [];
  #|   const hex = (c) => {
  #|     if (c >= 48 && c <= 57) return c - 48;
  #|     if (c >= 65 && c <= 70) return c - 55;
  #|     if (c >= 97 && c <= 102) return c - 87;
  #|     return -1;
  #|   };
  #|   let i = 0;
  #|   while (i < bytes.length) {
  #|     const b = bytes[i];
  #|     if (b === 37 && i + 2 < bytes.length) {
  #|       const hi = hex(bytes[i + 1]);
  #|       const lo = hex(bytes[i + 2]);
  #|       if (hi >= 0 && lo >= 0) {
  #|         out.push(hi * 16 + lo);
  #|         i += 3;
  #|       } else {
  #|         out.push(b);
  #|         i += 1;
  #|       }
  #|     } else if (b === 43) {
  #|       out.push(32);
  #|       i += 1;
  #|     } else {
  #|       out.push(b);
  #|       i += 1;
  #|     }
  #|   }
  #|   return new TextDecoder().decode(new Uint8Array(out));
  #| }

///|
extern "js" fn js_try_parse_url(raw : String, has_scheme : Bool) -> @runtime.JsAny =
  #| (raw, hasScheme) => {
  #|   try {
  #|     const u = hasScheme ? new URL(raw) : new URL(raw, "http://mf.local");
  #|     return { u, hasScheme };
  #|   } catch (_) {
  #|     return null;
  #|   }
  #| }

///|
extern "js" fn js_fallback_url() -> @runtime.JsAny =
  #| () => ({ u: new URL("http://mf.local/"), hasScheme: false })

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
extern "js" fn js_url_query_get_all(
  parsed : @runtime.JsAny,
  key : String,
  push : (String) -> Unit,
) -> Unit =
  #| (p, key, push) => {
  #|   for (const v of p.u.searchParams.getAll(key)) push(v);
  #| }

///|
extern "js" fn js_url_query_entries(
  parsed : @runtime.JsAny,
  push : (String, String) -> Unit,
) -> Unit =
  #| (p, push) => {
  #|   for (const [k, v] of p.u.searchParams.entries()) push(k, v);
  #| }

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
fn url_from_js_parsed(raw : String, js_parsed : @runtime.JsAny) -> Url {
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
/// Strictly parse an absolute (e.g. `https://example.com/a?b=1`) or
/// path-relative (e.g. `/a?b=1`) URL, returning `None` for malformed inputs.
pub fn Url::try_parse(raw : String) -> Url? {
  match validate_url_syntax(raw) {
    None => None
    Some(has_scheme) => {
      let js_parsed = js_try_parse_url(raw, has_scheme)
      if @js_ffi.js_is_nullish(js_parsed) {
        None
      } else {
        Some(url_from_js_parsed(raw, js_parsed))
      }
    }
  }
}

///|
/// Parse an absolute (or path-only) URL string using V8's native `URL`,
/// falling back to a safe root URL if `raw` is malformed. Prefer
/// `Url::try_parse` when validating untrusted input.
pub fn Url::parse(raw : String) -> Url {
  match Url::try_parse(raw) {
    Some(u) => u
    None => url_from_js_parsed(raw, js_fallback_url())
  }
}

///|
/// Look up the first decoded value for a query parameter via V8's
/// `URLSearchParams.get`.
pub fn Url::query_get(self : Url, key : String) -> String? {
  let v = js_url_query_get(self.js_parsed, key)
  if @js_ffi.js_is_nullish(v) {
    None
  } else {
    Some(@js_ffi.js_as_string(v))
  }
}

///|
/// Look up all decoded values for a query parameter via V8's
/// `URLSearchParams.getAll`.
pub fn Url::query_get_all(self : Url, key : String) -> Array[String] {
  let out : Array[String] = []
  js_url_query_get_all(self.js_parsed, key, fn(v) { out.push(v) })
  out
}

///|
/// Return all decoded query parameter `(key, value)` pairs via V8's
/// `URLSearchParams.entries`.
pub fn Url::query_entries(self : Url) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  js_url_query_entries(self.js_parsed, fn(k, v) { out.push((k, v)) })
  out
}

///|
/// Look up an integer query parameter, falling back to `default_val`.
pub fn Url::query_int(self : Url, key : String, default_val : Int) -> Int {
  match self.query_get(key) {
    Some(raw) => @runtime.parse_int(raw).unwrap_or(default_val)
    None => default_val
  }
}
