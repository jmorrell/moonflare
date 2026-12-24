///|
/// Case-insensitive HTTP header collection preserving insertion order.
pub(all) struct Headers {
  mut items : Array[(String, String)]
}

///|
pub fn Headers::new() -> Headers {
  let items : Array[(String, String)] = []
  { items, }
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
  match self.get(name) {
    Some(_) => true
    None => false
  }
}

///|
/// Return a copy of all header entries as `(name, value)` pairs.
pub fn Headers::entries(self : Headers) -> Array[(String, String)] {
  self.items.copy()
}

///|
/// Serialize headers to the wire protocol JSON array of `[name, value]` pairs.
pub impl ToJson for Headers with to_json(self) {
  let out : Array[@json.Json] = []
  for pair in self.items {
    out.push([pair.0, pair.1])
  }
  @json.Json::array(out)
}

///|
/// Deserialize headers from the wire protocol JSON array of `[name, value]` pairs.
pub impl @json.FromJson for Headers with from_json(value, path) {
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
