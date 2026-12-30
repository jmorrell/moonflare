///|
/// Body consumption state tracked on `Request` to prevent double-consumption
/// and to make `bytes()` → `body_stream()` replay consistent across targets.
#derive(Eq)
priv enum BodyState {
  Unread
  Reading
  Buffered
  Streaming
  Failed
}

///|
/// Store a typed value in this request's per-request locals map.
pub fn[T] Request::set_local(
  self : Request,
  key : TypedKey[T],
  value : T,
) -> Unit {
  self.locals.set(key.id, (key.box)(value))
}

///|
/// Look up a typed value from this request's per-request locals map.
pub fn[T] Request::get_local(self : Request, key : TypedKey[T]) -> T? {
  match self.locals.get(key.id) {
    Some(boxed) => (key.unbox)(boxed)
    None => None
  }
}

///|
/// Remove a typed value from this request's per-request locals map.
pub fn[T] Request::remove_local(self : Request, key : TypedKey[T]) -> Unit {
  self.locals.remove(key.id)
}

///|
/// Return a request view with `url.pathname` replaced while preserving
/// method, query, headers, body, and shared per-request locals.
pub fn Request::with_pathname(self : Request, pathname : String) -> Request {
  { ..self, url: { ..self.url, pathname } }
}

///|
/// Combine repeated header values according to RFC Fetch `Headers.get`
/// semantics: `cookie` joins with `"; "`, all other headers join with `", "`.
fn combine_header_values(name : String, values : Array[String]) -> String? {
  if values.length() == 0 {
    None
  } else if values.length() == 1 {
    Some(values[0])
  } else if name.equal_ignore_ascii_case("cookie") {
    Some(values.join("; "))
  } else {
    Some(values.join(", "))
  }
}

///|
/// Look up all decoded values for a query parameter from the request URL.
pub fn Request::query_all(self : Request, name : String) -> Array[String] {
  self.url.query_get_all(name)
}
