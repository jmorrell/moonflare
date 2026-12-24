///|
fn has_invalid_url_char(s : String) -> Bool {
  for c in s {
    let code = c.to_int()
    if code <= 0x20 || code == 0x7F {
      return true
    }
  }
  false
}

///|
fn is_valid_url_scheme(s : String) -> Bool {
  if s.length() == 0 {
    return false
  }
  let mut idx = 0
  for c in s {
    let code = c.to_int()
    let is_alpha = (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
    if idx == 0 {
      if !is_alpha {
        return false
      }
    } else {
      let is_digit = code >= 48 && code <= 57
      let is_sym = code == 43 || code == 45 || code == 46 // +, -, .
      if !(is_alpha || is_digit || is_sym) {
        return false
      }
    }
    idx = idx + 1
  }
  true
}

///|
fn is_valid_url_port(port : String) -> Bool {
  if port.length() == 0 || port.length() > 5 {
    return false
  }
  let mut acc = 0
  for c in port {
    if c < '0' || c > '9' {
      return false
    }
    acc = acc * 10 + (c.to_int() - 48)
  }
  acc <= 65535
}

///|
fn is_valid_ipv6_inner(s : String) -> Bool {
  if s.length() == 0 || !s.contains(":") {
    return false
  }
  for c in s {
    let is_hex = (c >= '0' && c <= '9') ||
      (c >= 'a' && c <= 'f') ||
      (c >= 'A' && c <= 'F')
    if !(is_hex || c == ':' || c == '.') {
      return false
    }
  }
  true
}

///|
fn is_valid_url_host(authority : String) -> Bool {
  if authority.length() == 0 {
    return false
  }
  // Strip optional userinfo (`user[:pass]@host`).
  let host_port = match authority.rev_find("@") {
    Some(at_idx) => authority[at_idx + 1:].to_owned()
    None => authority
  }
  if host_port.length() == 0 {
    return false
  }
  if host_port.has_prefix("[") {
    match host_port.find("]") {
      None => false
      Some(close_idx) => {
        let inner = host_port[1:close_idx].to_owned()
        if !is_valid_ipv6_inner(inner) {
          return false
        }
        let rest = host_port[close_idx + 1:].to_owned()
        if rest.length() == 0 {
          true
        } else if rest.has_prefix(":") {
          is_valid_url_port(rest[1:].to_owned())
        } else {
          false
        }
      }
    }
  } else {
    let host = match host_port.find(":") {
      Some(colon_idx) => {
        let port = host_port[colon_idx + 1:].to_owned()
        if !is_valid_url_port(port) {
          return false
        }
        host_port[:colon_idx].to_owned()
      }
      None => host_port
    }
    if host.length() == 0 {
      return false
    }
    for c in host {
      let code = c.to_int()
      if code <= 0x20 ||
        code == 0x7F ||
        c == '[' ||
        c == ']' ||
        c == '\\' ||
        c == '<' ||
        c == '>' ||
        c == '"' ||
        c == '^' ||
        c == '{' ||
        c == '}' ||
        c == '|' ||
        c == '/' ||
        c == '?' ||
        c == '#' ||
        c == '@' ||
        c == ':' {
        return false
      }
    }
    true
  }
}

///|
fn extract_authority(after_scheme : String) -> String {
  let mut end = after_scheme.length()
  match after_scheme.find("/") {
    Some(i) if i < end => end = i
    _ => ()
  }
  match after_scheme.find("?") {
    Some(i) if i < end => end = i
    _ => ()
  }
  match after_scheme.find("#") {
    Some(i) if i < end => end = i
    _ => ()
  }
  after_scheme[:end].to_owned()
}

///|
/// Validate `raw` and return `Some(has_scheme)` if valid, or `None` if malformed.
fn validate_url_syntax(raw : String) -> Bool? {
  if raw.length() == 0 || has_invalid_url_char(raw) {
    return None
  }
  if raw.has_prefix("/") {
    if raw.has_prefix("//") {
      return None
    }
    return Some(false)
  }
  match raw.find("://") {
    None => None
    Some(idx) => {
      let scheme = raw[:idx].to_owned()
      if !is_valid_url_scheme(scheme) {
        return None
      }
      let after_scheme = raw[idx + 3:].to_owned()
      let authority = extract_authority(after_scheme)
      if !is_valid_url_host(authority) {
        return None
      }
      Some(true)
    }
  }
}
