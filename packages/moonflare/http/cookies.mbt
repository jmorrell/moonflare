///|
/// Unquote a cookie value wrapped in surrounding double quotes.
fn unquote_cookie_value(raw : String) -> String {
  if raw.length() >= 2 && raw.has_prefix("\"") && raw.has_suffix("\"") {
    raw[1:raw.length() - 1].to_owned()
  } else {
    raw
  }
}

///|
/// Parse a `Cookie` header value into a name-to-value map. Duplicate names are
/// resolved first-value-wins (matching browser specificity order), and values
/// surrounded by double quotes are unquoted.
pub fn parse_cookies(header : String) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for raw_seg in header.split(";") {
    let seg = raw_seg.to_owned().trim().to_owned()
    if seg.length() > 0 {
      match seg.split_once("=") {
        Some((raw_name, raw_value)) => {
          let name = raw_name.to_owned().trim().to_owned()
          if name.length() > 0 && !(out.contains(name)) {
            out.set(
              name,
              unquote_cookie_value(raw_value.to_owned().trim().to_owned()),
            )
          }
        }
        None => {
          if seg.length() > 0 && !(out.contains(seg)) {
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
/// `SameSite` cookie attribute (`Strict`, `Lax`, or `None`).
#derive(Eq, Debug)
pub(all) enum SameSite {
  Strict
  Lax
  None
}

///|
pub fn SameSite::to_string(self : SameSite) -> String {
  match self {
    Strict => "Strict"
    Lax => "Lax"
    None => "None"
  }
}

///|
pub impl Show for SameSite with output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// A `Set-Cookie` response header builder.
pub(all) struct SetCookie {
  name : String
  value : String
  path : String?
  domain : String?
  max_age : Int?
  expires : String?
  http_only : Bool
  secure : Bool
  same_site : SameSite?
}

///|
/// Construct a `Set-Cookie` descriptor.
pub fn SetCookie::new(
  name : String,
  value : String,
  path? : String,
  domain? : String,
  max_age? : Int,
  expires? : String,
  http_only~ : Bool = false,
  secure~ : Bool = false,
  same_site? : SameSite,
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
/// Construct a `Set-Cookie` descriptor that clears an existing cookie by
/// setting an empty value, `Max-Age=0`, and `HttpOnly`.
pub fn SetCookie::clear(
  name : String,
  path? : String = "/",
  domain? : String,
  secure? : Bool = true,
  same_site? : SameSite,
) -> SetCookie {
  SetCookie::new(
    name,
    "",
    path~,
    domain?,
    max_age=0,
    http_only=true,
    secure~,
    same_site?,
  )
}

///|
/// RFC 6265 `token` character (no whitespace, separators, or control chars).
fn is_token_char(c : Char) -> Bool {
  if c >= 'a' && c <= 'z' {
    return true
  }
  if c >= 'A' && c <= 'Z' {
    return true
  }
  if c >= '0' && c <= '9' {
    return true
  }
  c == '!' || c == '#' || c == '$' || c == '%' || c == '&' || c == '\'' ||
  c == '*' || c == '+' || c == '-' || c == '.' || c == '^' || c == '_' ||
  c == '`' || c == '|' || c == '~'
}

///|
/// Strip invalid cookie-name characters (keeps only RFC 6265 token chars).
fn sanitize_cookie_name(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if is_token_char(c) {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Whether a character is a valid RFC 6265 `cookie-octet`: printable ASCII
/// (0x21..0x7E) excluding space, `"`, `,`, `;`, and `\`.
fn is_cookie_octet(c : Char) -> Bool {
  let code = c.to_int()
  code >= 0x21 && code <= 0x7E && code != 0x22 && code != 0x2C && code != 0x3B &&
  code != 0x5C
}

///|
/// Whether a character is acceptable inside a cookie attribute value
/// (`path`, `domain`, `expires`): no control chars, CR/LF, or `;`.
fn is_attr_value_char(c : Char) -> Bool {
  let code = c.to_int()
  code >= 0x20 && code <= 0x7E && code != 0x3B
}

///|
/// Strip invalid cookie-value octets (keeps only RFC 6265 `cookie-octet`).
fn sanitize_cookie_value(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if is_cookie_octet(c) {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Strip CR/LF, control chars, and `;` from a cookie attribute value
/// (`path`, `domain`, `expires`).
fn sanitize_cookie_attr(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if is_attr_value_char(c) {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Serialize this cookie into a `Set-Cookie` header value, sanitizing CR/LF,
/// control chars, and `;` from each field so header injection is impossible.
pub fn SetCookie::to_header_value(self : SetCookie) -> String {
  let buf = StringBuilder()
  buf.write_string(sanitize_cookie_name(self.name))
  buf.write_string("=")
  buf.write_string(sanitize_cookie_value(self.value))
  match self.path {
    Some(path) => {
      buf.write_string("; Path=")
      buf.write_string(sanitize_cookie_attr(path))
    }
    None => ()
  }
  match self.domain {
    Some(domain) => {
      buf.write_string("; Domain=")
      buf.write_string(sanitize_cookie_attr(domain))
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
      buf.write_string(sanitize_cookie_attr(expires))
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
      buf.write_string(same_site.to_string())
    }
    None => ()
  }
  buf.to_string()
}

///|
/// Serialize this cookie strictly, raising `CfError` on an invalid name,
/// value, domain, path, or `expires` value instead of sanitizing.
pub fn SetCookie::to_header_value_checked(
  self : SetCookie,
) -> String raise @cf_sys.CfError {
  if self.name.length() == 0 || self.name != sanitize_cookie_name(self.name) {
    raise @cf_sys.CfError::from_message("Invalid cookie name")
  }
  if self.value != sanitize_cookie_value(self.value) {
    raise @cf_sys.CfError::from_message("Invalid cookie value")
  }
  match self.domain {
    Some(d) =>
      if d != sanitize_cookie_attr(d) {
        raise @cf_sys.CfError::from_message("Invalid cookie domain")
      }
    None => ()
  }
  match self.path {
    Some(p) =>
      if p != sanitize_cookie_attr(p) {
        raise @cf_sys.CfError::from_message("Invalid cookie path")
      }
    None => ()
  }
  match self.expires {
    Some(e) =>
      if e != sanitize_cookie_attr(e) {
        raise @cf_sys.CfError::from_message("Invalid cookie expires")
      }
    None => ()
  }
  self.to_header_value()
}

///|
/// Return a copy of this response with an additional `Set-Cookie` header.
pub fn Response::with_cookie(self : Response, cookie : SetCookie) -> Response {
  self.with_appended_header("set-cookie", cookie.to_header_value())
}
