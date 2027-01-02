///|
/// Conversion trait accepted anywhere HTTP headers can be supplied
/// (`Headers`, `@cf.Headers`, `Array[(String, String)]`, or `Map[String, String]`).
pub(open) trait ToHeaders {
  fn to_header_pairs(Self) -> Array[(String, String)]
}

///|
/// Case-insensitive HTTP header collection preserving insertion order.
struct Headers {
  mut items : Array[(String, String)]
}

///|
pub fn Headers::new() -> Headers {
  let items : Array[(String, String)] = []
  { items, }
}

///|
/// Construct a `Headers` collection from any `ToHeaders` value.
pub fn Headers::from(headers : &ToHeaders) -> Headers {
  let out = Headers::new()
  for pair in headers.to_header_pairs() {
    out.append(pair.0, pair.1)
  }
  out
}

///|
fn headers_from_opt(headers : &ToHeaders?) -> Headers? {
  match headers {
    Some(h) => Some(Headers::from(h))
    None => None
  }
}

///|
pub impl ToHeaders for Headers with fn to_header_pairs(self) {
  self.items.copy()
}

///|
pub impl ToHeaders for @cf_sys.Headers with fn to_header_pairs(self) {
  let out : Array[(String, String)] = []
  let set_cookies = self.get_set_cookie() catch { _ => [] }
  let has_set_cookies = set_cookies.length() > 0
  let _ = self.for_each(fn(value, name, _parent) {
    if !(has_set_cookies && name.equal_ignore_ascii_case("set-cookie")) {
      out.push((name, value))
    }
  }) catch {
    _ => ()
  }
  for cookie in set_cookies {
    out.push(("set-cookie", cookie))
  }
  out
}

///|
extern "js" fn js_headers_from_init(init : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (init) => new Headers(init)

///|
pub impl @cf_sys.HeadersInput for Headers with fn to_js_headers(self) {
  @cf_sys.headers_init_to_js(self.items)
}

///|
/// Pass `@http.Headers` as a native JS `Headers` instance for R2 conditional
/// options (`R2GetOptions::new(only_if=...)`, `R2PutOptions::new(only_if=...)`).
pub impl @cf_sys.R2ConditionalInput for Headers with fn to_js_r2_conditional(
  self,
) {
  js_headers_from_init(@cf_sys.HeadersInput::to_js_headers(self))
}

///|
pub impl ToHeaders for Array[(String, String)] with fn to_header_pairs(self) {
  self.copy()
}

///|
pub impl ToHeaders for Map[String, String] with fn to_header_pairs(self) {
  let out : Array[(String, String)] = Array(capacity=self.length())
  for k, v in self {
    out.push((k, v))
  }
  out
}

///|
/// Return the first value for `name` (case-insensitive), if present.
pub fn Headers::get(self : Headers, name : String) -> String? {
  let target = name.to_lower()
  for pair in self.items {
    if pair.0.to_lower() == target {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Return all values for `name` (case-insensitive) in insertion order.
pub fn Headers::get_all(self : Headers, name : String) -> Array[String] {
  let target = name.to_lower()
  let out : Array[String] = []
  for pair in self.items {
    if pair.0.to_lower() == target {
      out.push(pair.1)
    }
  }
  out
}

///|
/// Replace any existing values for `name` with a single value.
pub fn Headers::set(self : Headers, name : String, value : String) -> Unit {
  let target = name.to_lower()
  let kept : Array[(String, String)] = []
  for pair in self.items {
    if pair.0.to_lower() != target {
      kept.push(pair)
    }
  }
  kept.push((name, value))
  self.items = kept
}

///|
/// Append a value without removing existing values for the same name.
pub fn Headers::append(self : Headers, name : String, value : String) -> Unit {
  self.items.push((name, value))
}

///|
/// Remove all values for `name`.
pub fn Headers::delete(self : Headers, name : String) -> Unit {
  let target = name.to_lower()
  let kept : Array[(String, String)] = []
  for pair in self.items {
    if pair.0.to_lower() != target {
      kept.push(pair)
    }
  }
  self.items = kept
}

///|
/// Check whether any header with `name` exists.
pub fn Headers::has(self : Headers, name : String) -> Bool {
  self.get(name) is Some(_)
}

///|
/// Return a copy of all header entries as `(name, value)` pairs.
pub fn Headers::entries(self : Headers) -> Array[(String, String)] {
  self.items.copy()
}

///|
/// Serialize headers to the wire protocol JSON array of `[name, value]` pairs.
pub impl ToJson for Headers with fn to_json(self) {
  let out : Array[@json.Json] = []
  for pair in self.items {
    out.push([pair.0, pair.1])
  }
  @json.Json::array(out)
}

///|
/// Deserialize headers from the wire protocol JSON array of `[name, value]` pairs.
pub impl @json.FromJson for Headers with fn from_json(value, path) {
  let headers = Headers::new()
  match value {
    Array(entries) =>
      for entry in entries {
        match entry {
          Array([String(name), String(v), ..]) => headers.append(name, v)
          _ =>
            raise @json.JsonDecodeError(
              (path, "Expected [name, value] string pair for Headers entry"),
            )
        }
      }
    _ =>
      raise @json.JsonDecodeError(
        (path, "Expected JSON array of [name, value] pairs for Headers"),
      )
  }
  headers
}
