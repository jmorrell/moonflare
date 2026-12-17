///|
/// Parse a `Cookie` header value into a name-to-value map.
pub fn parse_cookies(header : String) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for raw_seg in header.split(";") {
    let seg = raw_seg.to_owned().trim().to_owned()
    if seg.length() > 0 {
      match seg.split_once("=") {
        Some((raw_name, raw_value)) => {
          let name = raw_name.to_owned().trim().to_owned()
          if name.length() > 0 {
            out.set(name, raw_value.to_owned().trim().to_owned())
          }
        }
        None => {
          if seg.length() > 0 {
            out.set(seg, "")
          }
        }
      }
    }
  }
  out
}

///|
/// Parse all cookies from the request's `Cookie` header.
pub fn Request::cookies(self : Request) -> Map[String, String] {
  match self.header("cookie") {
    Some(raw) => parse_cookies(raw)
    None => Map([])
  }
}

///|
/// Look up a single cookie value by name.
pub fn Request::cookie(self : Request, name : String) -> String? {
  self.cookies().get(name)
}

///|
/// A `Set-Cookie` response header builder.
pub(all) struct SetCookie {
  name : String
  value : String
  path : String?
  domain : String?
  max_age : Int32?
  expires : String?
  http_only : Bool
  secure : Bool
  same_site : String?
}

///|
/// Construct a `Set-Cookie` descriptor.
pub fn SetCookie::new(
  name : String,
  value : String,
  path? : String,
  domain? : String,
  max_age? : Int32,
  expires? : String,
  http_only~ : Bool = false,
  secure~ : Bool = false,
  same_site? : String,
) -> SetCookie {
  {
    name,
    value,
    path,
    domain,
    max_age,
    expires,
    http_only,
    secure,
    same_site,
  }
}

///|
/// Serialize this cookie into a `Set-Cookie` header value.
pub fn SetCookie::to_header_value(self : SetCookie) -> String {
  let buf = StringBuilder()
  buf.write_string(self.name)
  buf.write_string("=")
  buf.write_string(self.value)
  match self.path {
    Some(path) => {
      buf.write_string("; Path=")
      buf.write_string(path)
    }
    None => ()
  }
  match self.domain {
    Some(domain) => {
      buf.write_string("; Domain=")
      buf.write_string(domain)
    }
    None => ()
  }
  match self.max_age {
    Some(max_age) => {
      buf.write_string("; Max-Age=")
      buf.write_string(max_age.to_string())
    }
    None => ()
  }
  match self.expires {
    Some(expires) => {
      buf.write_string("; Expires=")
      buf.write_string(expires)
    }
    None => ()
  }
  if self.http_only {
    buf.write_string("; HttpOnly")
  }
  if self.secure {
    buf.write_string("; Secure")
  }
  match self.same_site {
    Some(same_site) => {
      buf.write_string("; SameSite=")
      buf.write_string(same_site)
    }
    None => ()
  }
  buf.to_string()
}

///|
/// Return a copy of this response with an additional `Set-Cookie` header.
pub fn Response::with_cookie(self : Response, cookie : SetCookie) -> Response {
  self.with_appended_header("set-cookie", cookie.to_header_value())
}
