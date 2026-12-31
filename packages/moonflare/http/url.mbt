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
  { raw, scheme, host, pathname, search, inner }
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
pub fn Url::query_int(self : Url, key : String, default_val : Int) -> Int {
  match self.query_get(key) {
    Some(raw) => @runtime.parse_int(raw).unwrap_or(default_val)
    None => default_val
  }
}
