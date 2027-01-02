///|
priv struct PgConnectConfig {
  host : String
  port : Int32
  user : String
  password : String
  database : String
  ssl : SslMode
  application_name : String
}

///|
fn percent_decode_component(s : String) -> String raise @cf_sys.CfError {
  let len = s.length()
  let mut has_pct = false
  for i = 0; i < len; i = i + 1 {
    if s[i] == '%' {
      has_pct = true
      break
    }
  }
  if !has_pct {
    return s
  }
  let bytes : Array[Byte] = Array(capacity=len)
  let mut i = 0
  while i < len {
    let ch = s[i]
    if ch == '%' {
      if i + 2 >= len {
        raise @cf_sys.CfError::from_message(
          "Invalid percent-encoding in PostgreSQL connection URL",
        )
      }
      match (hex_nibble(s[i + 1]), hex_nibble(s[i + 2])) {
        (Some(hi), Some(lo)) => {
          bytes.push(((hi << 4) | lo).to_byte())
          i = i + 3
        }
        _ =>
          raise @cf_sys.CfError::from_message(
            "Invalid percent-encoding hex digits in PostgreSQL connection URL",
          )
      }
    } else {
      // Flush non-ASCII/ASCII chars via UTF-8
      let utf8 = @cf_sys.encode_utf8(s[i:i + 1].to_owned())
      for b in utf8 {
        bytes.push(b)
      }
      i = i + 1
    }
  }
  @cf_sys.decode_utf8_lossy(Bytes::from_array(bytes))
}

///|
fn find_char(s : String, target : UInt16) -> Int32 {
  for i = 0; i < s.length(); i = i + 1 {
    if s[i] == target {
      return i
    }
  }
  -1
}

///|
fn find_last_char(s : String, target : UInt16) -> Int32 {
  for i = s.length() - 1; i >= 0; i = i - 1 {
    if s[i] == target {
      return i
    }
  }
  -1
}

///|
fn ascii_lower(s : String) -> String {
  let buf = StringBuilder()
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s[i]
    if ch >= 'A' && ch <= 'Z' {
      buf.write_char(Int32::unsafe_to_char(ch.to_int() + 32))
    } else {
      buf.write_char(Int32::unsafe_to_char(ch.to_int()))
    }
  }
  buf.to_string()
}

///|
/// Parse a `postgres://` or `postgresql://` connection URL into structured
/// connection parameters without leaking credentials in error messages.
fn parse_postgres_url(url : String) -> PgConnectConfig raise @cf_sys.CfError {
  let trimmed = url.trim().to_owned()
  let rest = if trimmed.length() >= 11 &&
    ascii_lower(trimmed[0:11].to_owned()) == "postgres://" {
    trimmed[11:trimmed.length()].to_owned()
  } else if trimmed.length() >= 13 &&
    ascii_lower(trimmed[0:13].to_owned()) == "postgresql://" {
    trimmed[13:trimmed.length()].to_owned()
  } else {
    raise @cf_sys.CfError::from_message(
      "Invalid PostgreSQL URL: expected postgres:// or postgresql:// scheme",
    )
  }

  // Split query string (?...)
  let q_idx = find_char(rest, '?')
  let (before_query, query_str) = if q_idx >= 0 {
    (rest[0:q_idx].to_owned(), rest[q_idx + 1:rest.length()].to_owned())
  } else {
    (rest, "")
  }

  // Split authority and /database
  let slash_idx = find_char(before_query, '/')
  let (authority, raw_db) = if slash_idx >= 0 {
    (
      before_query[0:slash_idx].to_owned(),
      before_query[slash_idx + 1:before_query.length()].to_owned(),
    )
  } else {
    (before_query, "")
  }

  // Split optional user[:password]@host[:port] using the LAST '@' so raw '@' in passwords fails cleanly or encoded %40 works
  let at_idx = find_last_char(authority, '@')
  let (userinfo, hostport) = if at_idx >= 0 {
    (
      authority[0:at_idx].to_owned(),
      authority[at_idx + 1:authority.length()].to_owned(),
    )
  } else {
    ("", authority)
  }

  let (user, password) = if userinfo.length() == 0 {
    ("postgres", "")
  } else {
    let colon_idx = find_char(userinfo, ':')
    if colon_idx >= 0 {
      (
        percent_decode_component(userinfo[0:colon_idx].to_owned()),
        percent_decode_component(
          userinfo[colon_idx + 1:userinfo.length()].to_owned(),
        ),
      )
    } else {
      (percent_decode_component(userinfo), "")
    }
  }

  // Parse host[:port], supporting bracketed IPv6 [::1]:5432
  let mut host = ""
  let mut port = 5432
  if hostport.length() == 0 {
    raise @cf_sys.CfError::from_message(
      "Invalid PostgreSQL URL: missing hostname",
    )
  }
  if hostport[0] == '[' {
    let close_idx = find_char(hostport, ']')
    if close_idx < 0 {
      raise @cf_sys.CfError::from_message(
        "Invalid PostgreSQL URL: unclosed IPv6 host bracket",
      )
    }
    host = hostport[1:close_idx].to_owned()
    let after = hostport[close_idx + 1:hostport.length()].to_owned()
    if after.length() > 0 {
      if after[0] != ':' {
        raise @cf_sys.CfError::from_message(
          "Invalid PostgreSQL URL: expected ':' before port after IPv6 host",
        )
      }
      let port_str = after[1:after.length()].to_owned()
      match @cf_sys.parse_int(port_str) {
        Some(p) if p >= 1 && p <= 65535 => port = p
        _ =>
          raise @cf_sys.CfError::from_message(
            "Invalid PostgreSQL URL: invalid port",
          )
      }
    }
  } else {
    let colon_idx = find_last_char(hostport, ':')
    if colon_idx >= 0 {
      host = percent_decode_component(hostport[0:colon_idx].to_owned())
      let port_str = hostport[colon_idx + 1:hostport.length()].to_owned()
      if port_str.length() > 0 {
        match @cf_sys.parse_int(port_str) {
          Some(p) if p >= 1 && p <= 65535 => port = p
          _ =>
            raise @cf_sys.CfError::from_message(
              "Invalid PostgreSQL URL: invalid port",
            )
        }
      }
    } else {
      host = percent_decode_component(hostport)
    }
  }
  if host.length() == 0 {
    raise @cf_sys.CfError::from_message(
      "Invalid PostgreSQL URL: missing hostname",
    )
  }

  let database = if raw_db.length() > 0 {
    percent_decode_component(raw_db)
  } else {
    user
  }

  let mut ssl = SslMode::StartTls
  let mut direct_tls = false
  let mut application_name = "moonflare"

  if query_str.length() > 0 {
    for pair in query_str.split("&") {
      let item = pair.to_owned()
      if item.length() == 0 {
        continue
      }
      let eq_idx = find_char(item, '=')
      let (k, v) = if eq_idx >= 0 {
        (
          ascii_lower(percent_decode_component(item[0:eq_idx].to_owned())),
          percent_decode_component(item[eq_idx + 1:item.length()].to_owned()),
        )
      } else {
        (ascii_lower(percent_decode_component(item)), "")
      }
      match k {
        "sslmode" =>
          match ascii_lower(v) {
            "disable" | "off" | "false" | "0" => ssl = SslMode::Off
            "direct" | "on" => ssl = SslMode::On
            "require"
            | "verify-ca"
            | "verify-full"
            | "prefer"
            | "allow"
            | "starttls" => ssl = SslMode::StartTls
            other =>
              raise @cf_sys.CfError::from_message(
                "Unsupported PostgreSQL sslmode: \{other}",
              )
          }
        "sslnegotiation" => if ascii_lower(v) == "direct" { direct_tls = true }
        "application_name" => application_name = v
        _ => ()
      }
    }
  }
  if direct_tls && ssl == SslMode::StartTls {
    ssl = SslMode::On
  }

  { host, port, user, password, database, ssl, application_name, }
}
