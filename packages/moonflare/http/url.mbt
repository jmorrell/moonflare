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
/// Percent-decode a URL component into a UTF-8 string.
pub fn percent_decode(input : String) -> String {
  js_percent_decode(input)
}

///|
fn hex_upper(n : Int) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (55 + n).unsafe_to_char()
  }
}

///|
fn is_rfc3986_unreserved(b : Int) -> Bool {
  (b >= 0x41 && b <= 0x5A) ||
  (b >= 0x61 && b <= 0x7A) ||
  (b >= 0x30 && b <= 0x39) ||
  b == 0x2D ||
  b == 0x2E ||
  b == 0x5F ||
  b == 0x7E
}

///|
/// Percent-encode a string using RFC 3986 UTF-8 encoding (`A-Z`, `a-z`, `0-9`,
/// `-`, `.`, `_`, `~` unescaped; all other UTF-8 bytes encoded as uppercase
/// `%XX`).
pub fn percent_encode(input : String) -> String {
  let bytes = @cf_sys.encode_utf8(input)
  let buf = StringBuilder()
  for i = 0; i < bytes.length(); i = i + 1 {
    let b = bytes[i].to_int()
    if is_rfc3986_unreserved(b) {
      buf.write_char(b.unsafe_to_char())
    } else {
      buf.write_char('%')
      buf.write_char(hex_upper(b >> 4))
      buf.write_char(hex_upper(b & 0x0F))
    }
  }
  buf.to_string()
}

///|
fn has_invalid_url_char(s : String) -> Bool {
  for c in s {
    let code = c.to_int()
    if code <= 0x20 || code == 0x7F {
      return true
    }
  }
  false
}

///|
fn is_valid_url_scheme(s : String) -> Bool {
  if s.length() == 0 {
    return false
  }
  let mut idx = 0
  for c in s {
    let code = c.to_int()
    let is_alpha = (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
    if idx == 0 {
      if !is_alpha {
        return false
      }
    } else {
      let is_digit = code >= 48 && code <= 57
      let is_sym = code == 43 || code == 45 || code == 46 // +, -, .
      if !(is_alpha || is_digit || is_sym) {
        return false
      }
    }
    idx = idx + 1
  }
  true
}

///|
fn is_valid_url_port(port : String) -> Bool {
  if port.length() == 0 || port.length() > 5 {
    return false
  }
  let mut acc = 0
  for c in port {
    if c < '0' || c > '9' {
      return false
    }
    acc = acc * 10 + (c.to_int() - 48)
  }
  acc <= 65535
}

///|
fn is_valid_ipv6_inner(s : String) -> Bool {
  if s.length() == 0 || !s.contains(":") {
    return false
  }
  for c in s {
    let is_hex = (c >= '0' && c <= '9') ||
      (c >= 'a' && c <= 'f') ||
      (c >= 'A' && c <= 'F')
    if !(is_hex || c == ':' || c == '.') {
      return false
    }
  }
  true
}

///|
fn is_valid_url_host(authority : String) -> Bool {
  if authority.length() == 0 {
    return false
  }
  let host_port = match authority.rev_find("@") {
    Some(at_idx) => authority[at_idx + 1:].to_owned()
    None => authority
  }
  if host_port.length() == 0 {
    return false
  }
  if host_port.has_prefix("[") {
    match host_port.find("]") {
      None => false
      Some(close_idx) => {
        let inner = host_port[1:close_idx].to_owned()
        if !is_valid_ipv6_inner(inner) {
          return false
        }
        let rest = host_port[close_idx + 1:].to_owned()
        if rest.length() == 0 {
          true
        } else if rest.has_prefix(":") {
          is_valid_url_port(rest[1:].to_owned())
        } else {
          false
        }
      }
    }
  } else {
    let host = match host_port.find(":") {
      Some(colon_idx) => {
        let port = host_port[colon_idx + 1:].to_owned()
        if !is_valid_url_port(port) {
          return false
        }
        host_port[:colon_idx].to_owned()
      }
      None => host_port
    }
    if host.length() == 0 {
      return false
    }
    for c in host {
      let code = c.to_int()
      if code <= 0x20 ||
        code == 0x7F ||
        c == '[' ||
        c == ']' ||
        c == '\\' ||
        c == '<' ||
        c == '>' ||
        c == '"' ||
        c == '^' ||
        c == '{' ||
        c == '}' ||
        c == '|' ||
        c == '/' ||
        c == '?' ||
        c == '#' ||
        c == '@' ||
        c == ':' {
        return false
      }
    }
    true
  }
}

///|
fn extract_authority(after_scheme : String) -> String {
  let mut end = after_scheme.length()
  match after_scheme.find("/") {
    Some(i) if i < end => end = i
    _ => ()
  }
  match after_scheme.find("?") {
    Some(i) if i < end => end = i
    _ => ()
  }
  match after_scheme.find("#") {
    Some(i) if i < end => end = i
    _ => ()
  }
  after_scheme[:end].to_owned()
}

///|
/// Validate `raw` and return `Some(has_scheme)` if valid, or `None` if malformed.
fn validate_url_syntax(raw : String) -> Bool? {
  if raw.length() == 0 || has_invalid_url_char(raw) {
    return None
  }
  if raw.has_prefix("/") {
    if raw.has_prefix("//") {
      return None
    }
    return Some(false)
  }
  match raw.find("://") {
    None => None
    Some(idx) => {
      let scheme = raw[:idx].to_owned()
      if !is_valid_url_scheme(scheme) {
        return None
      }
      let after_scheme = raw[idx + 3:].to_owned()
      let authority = extract_authority(after_scheme)
      if !is_valid_url_host(authority) {
        return None
      }
      Some(true)
    }
  }
}

///|
/// Parsed URL backed by V8's native `URL` / `URLSearchParams` via `@cf_sys.URL`.
pub struct Url {
  raw : String
  scheme : String
  host : String
  pathname : String
  search : String
  priv inner : @cf_sys.URL
}

///|
/// Return the underlying native `@cf_sys.URL` handle.
pub fn Url::raw_url(self : Url) -> @cf_sys.URL {
  self.inner
}

///|
fn url_from_cf(raw : String, inner : @cf_sys.URL, has_scheme : Bool) -> Url {
  let scheme = if has_scheme {
    let proto = inner.protocol() catch { _ => "" }
    match proto.strip_suffix(":") {
      Some(s) => s.to_owned()
      None => proto
    }
  } else {
    ""
  }
  let host = if has_scheme { inner.host() catch { _ => "" } } else { "" }
  let raw_path = inner.pathname() catch { _ => "/" }
  let pathname = if raw_path.length() == 0 { "/" } else { raw_path }
  let search = inner.search() catch { _ => "" }
  { raw, scheme, host, pathname, search, inner, }
}

///|
fn fallback_cf_url() -> @cf_sys.URL {
  @cf_sys.URL::new(@cf_sys.js_from_string("http://mf.local/")) catch {
    _ => abort("unreachable: valid static fallback URL")
  }
}

///|
/// Strictly parse an absolute (e.g. `https://example.com/a?b=1`) or
/// path-relative (e.g. `/a?b=1`) URL using `@cf_sys.URL`, returning `None`
/// for malformed inputs.
pub fn Url::try_parse(raw : String) -> Url? {
  match validate_url_syntax(raw) {
    None => None
    Some(has_scheme) => {
      let parsed : @cf_sys.URL? = if has_scheme {
        Some(@cf_sys.URL::new(@cf_sys.js_from_string(raw))) catch {
          _ => None
        }
      } else {
        Some(
          @cf_sys.URL::new(
            @cf_sys.js_from_string(raw),
            base=@cf_sys.js_from_string("http://mf.local"),
          ),
        ) catch {
          _ => None
        }
      }
      match parsed {
        Some(inner) => Some(url_from_cf(raw, inner, has_scheme))
        None => None
      }
    }
  }
}

///|
/// Parse an absolute (or path-only) URL string using `@cf_sys.URL`,
/// falling back to a safe root URL if `raw` is malformed. Prefer
/// `Url::try_parse` when validating untrusted input.
pub fn Url::parse(raw : String) -> Url {
  match Url::try_parse(raw) {
    Some(u) => u
    None => url_from_cf(raw, fallback_cf_url(), false)
  }
}

///|
/// Look up the first decoded value for a query parameter via `@cf_sys.URLSearchParams::get`.
pub fn Url::query_get(self : Url, key : String) -> String? {
  let sp = self.inner.search_params() catch { _ => return None }
  sp.get(key) catch {
    _ => None
  }
}

///|
/// Look up all decoded values for a query parameter via `@cf_sys.URLSearchParams::get_all`.
pub fn Url::query_get_all(self : Url, key : String) -> Array[String] {
  let sp = self.inner.search_params() catch { _ => return [] }
  sp.get_all(key) catch {
    _ => []
  }
}

///|
/// Return all decoded query parameter `(key, value)` pairs via `@cf_sys.URLSearchParams::for_each`.
pub fn Url::query_entries(self : Url) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let sp = self.inner.search_params() catch { _ => return out }
  let _ = sp.for_each(fn(val, key, _parent) { out.push((key, val)) }) catch {
    _ => ()
  }
  out
}

///|
/// Look up an integer query parameter, falling back to `default_val`.
pub fn Url::query_int(self : Url, key : String, default_val : Int32) -> Int32 {
  match self.query_get(key) {
    Some(raw) => @cf_sys.parse_int(raw).unwrap_or(default_val)
    None => default_val
  }
}
