///|
fn hex_value(b : Int) -> Int {
  if b >= 48 && b <= 57 {
    b - 48
  } else if b >= 65 && b <= 70 {
    b - 55
  } else if b >= 97 && b <= 102 {
    b - 87
  } else {
    -1
  }
}

///|
/// Percent-decode a URL component into a UTF-8 string.
pub fn percent_decode(input : String) -> String {
  let bytes = @runtime.encode_utf8(input)
  let out : Array[Byte] = []
  let mut i = 0
  let len = bytes.length()
  while i < len {
    let b = bytes[i].to_int()
    if b == 37 && i + 2 < len {
      let hi = hex_value(bytes[i + 1].to_int())
      let lo = hex_value(bytes[i + 2].to_int())
      if hi >= 0 && lo >= 0 {
        out.push((hi * 16 + lo).to_byte())
        i = i + 3
      } else {
        out.push(bytes[i])
        i = i + 1
      }
    } else if b == 43 {
      out.push((32).to_byte())
      i = i + 1
    } else {
      out.push(bytes[i])
      i = i + 1
    }
  }
  let decoded = Bytes::from_array(out[:])
  @runtime.decode_utf8_lossy(decoded)
}

///|
/// Parsed URL with query parameters already decoded.
pub struct Url {
  raw : String
  scheme : String
  host : String
  pathname : String
  search : String
  priv query : Map[String, String]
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
  let query : Map[String, String] = Map([])
  if query_raw.length() > 0 {
    for raw_seg in query_raw.split("&") {
      let seg = raw_seg.to_owned()
      if seg.length() > 0 {
        match seg.split_once("=") {
          Some((k, v)) => {
            let key = percent_decode(k.to_owned())
            if !(query.contains(key)) {
              query.set(key, percent_decode(v.to_owned()))
            }
          }
          None => {
            let key = percent_decode(seg)
            if !(query.contains(key)) {
              query.set(key, "")
            }
          }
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
      { raw, scheme: "", host: "", pathname: "/", search: "", query: Map([]) }
  }
}

///|
/// Look up a decoded query parameter.
pub fn Url::query_get(self : Url, key : String) -> String? {
  self.query.get(key)
}

///|
/// Look up an integer query parameter, falling back to `default_val`.
pub fn Url::query_int(self : Url, key : String, default_val : Int) -> Int {
  match self.query.get(key) {
    Some(raw) => @runtime.parse_int(raw).unwrap_or(default_val)
    None => default_val
  }
}
