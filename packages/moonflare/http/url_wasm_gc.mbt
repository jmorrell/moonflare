///|
/// Percent-decode a URL query/form component (`+` as space) into a UTF-8 string.
pub fn percent_decode(input : String) -> String {
  @percent.decode_lossy(input.replace_all(old="+", new=" "))
}

///|
/// Parsed URL with query parameters already decoded.
pub struct Url {
  raw : String
  scheme : String
  host : String
  pathname : String
  search : String
  priv query : Array[(String, String)]
}

///|
/// Strictly parse an absolute (e.g. `https://example.com/a?b=1`) or
/// path-relative (e.g. `/a?b=1`) URL, returning `None` for malformed inputs.
pub fn Url::try_parse(raw : String) -> Url? {
  let has_scheme = match validate_url_syntax(raw) {
    Some(v) => v
    None => return None
  }
  let mut scheme = ""
  let mut rest = raw
  if has_scheme {
    match raw.find("://") {
      Some(idx) => {
        scheme = raw[:idx].to_owned().to_lower()
        rest = raw[idx + 3:].to_owned()
      }
      None => return None
    }
  }
  let without_fragment = match rest.find("#") {
    Some(idx) => rest[:idx].to_owned()
    None => rest
  }
  let (before_query, search, query_raw) = match without_fragment.find("?") {
    Some(idx) =>
      (
        without_fragment[:idx].to_owned(),
        without_fragment[idx:].to_owned(),
        without_fragment[idx + 1:].to_owned(),
      )
    None => (without_fragment, "", "")
  }
  let mut host = ""
  let mut pathname = "/"
  if !has_scheme {
    pathname = before_query
  } else {
    match before_query.find("/") {
      Some(idx) => {
        host = before_query[:idx].to_owned()
        pathname = before_query[idx:].to_owned()
      }
      None => {
        host = before_query
        pathname = "/"
      }
    }
  }
  if pathname.length() == 0 {
    pathname = "/"
  }
  let query : Array[(String, String)] = []
  if query_raw.length() > 0 {
    for raw_seg in query_raw.split("&") {
      let seg = raw_seg.to_owned()
      if seg.length() > 0 {
        match seg.split_once("=") {
          Some((k, v)) =>
            query.push(
              (percent_decode(k.to_owned()), percent_decode(v.to_owned())),
            )
          None => query.push((percent_decode(seg), ""))
        }
      }
    }
  }
  Some({ raw, scheme, host, pathname, search, query })
}

///|
/// Parse an absolute (or path-only) URL string, falling back to a safe root
/// URL if `raw` is malformed. Prefer `Url::try_parse` when validating
/// untrusted input.
pub fn Url::parse(raw : String) -> Url {
  match Url::try_parse(raw) {
    Some(u) => u
    None =>
      { raw, scheme: "", host: "", pathname: "/", search: "", query: [] }
  }
}

///|
/// Look up the first decoded value for a query parameter.
pub fn Url::query_get(self : Url, key : String) -> String? {
  for pair in self.query {
    if pair.0 == key {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Look up all decoded values for a query parameter in order.
pub fn Url::query_get_all(self : Url, key : String) -> Array[String] {
  let out : Array[String] = []
  for pair in self.query {
    if pair.0 == key {
      out.push(pair.1)
    }
  }
  out
}

///|
/// Return a copy of all decoded query parameter `(key, value)` pairs in order.
pub fn Url::query_entries(self : Url) -> Array[(String, String)] {
  self.query.copy()
}

///|
/// Look up an integer query parameter, falling back to `default_val`.
pub fn Url::query_int(self : Url, key : String, default_val : Int) -> Int {
  match self.query_get(key) {
    Some(raw) => @runtime.parse_int(raw).unwrap_or(default_val)
    None => default_val
  }
}
