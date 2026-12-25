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
