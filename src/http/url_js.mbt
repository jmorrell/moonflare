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
