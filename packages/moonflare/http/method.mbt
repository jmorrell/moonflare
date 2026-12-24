///|
#derive(Eq, Debug)
pub(all) enum Method {
  Get
  Post
  Put
  Patch
  Delete
  Head
  Options
  Other(String)
}

///|
/// Parse an HTTP method string (case-insensitive for standard methods).
pub fn Method::parse(raw : String) -> Method {
  match raw.to_upper() {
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
/// Serialize a method to its canonical uppercase HTTP name.
pub fn Method::to_string(self : Method) -> String {
  match self {
    Method::Get => "GET"
    Method::Post => "POST"
    Method::Put => "PUT"
    Method::Patch => "PATCH"
    Method::Delete => "DELETE"
    Method::Head => "HEAD"
    Method::Options => "OPTIONS"
    Method::Other(name) => name
  }
}

///|
pub impl Show for Method with output(self, logger) {
  logger.write_string(self.to_string())
}
