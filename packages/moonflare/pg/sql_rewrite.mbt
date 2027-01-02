///|
fn is_dollar_tag_start(ch : UInt16) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  ch == '_' ||
  ch.to_int() >= 0x80
}

///|
fn is_dollar_tag_char(ch : UInt16) -> Bool {
  is_dollar_tag_start(ch) || (ch >= '0' && ch <= '9')
}

///|
fn is_ident_char(ch : UInt16) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_'
}

///|
fn is_sql_whitespace(ch : UInt16) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'
}

///|
/// Try to match a PostgreSQL dollar-quote opening tag starting at `pos`
/// (`$$` or `$tag$`), returning the end index (exclusive, right after the
/// second `$`) or `-1` if `sql[pos]` does not start a dollar-quote tag.
fn match_dollar_quote_tag(sql : String, pos : Int32) -> Int32 {
  let len = sql.length()
  if pos + 1 >= len || sql[pos] != '$' {
    return -1
  }
  if sql[pos + 1] == '$' {
    return pos + 2
  }
  if !is_dollar_tag_start(sql[pos + 1]) {
    return -1
  }
  let mut j = pos + 2
  while j < len && is_dollar_tag_char(sql[j]) {
    j = j + 1
  }
  if j < len && sql[j] == '$' {
    j + 1
  } else {
    -1
  }
}

///|
fn matches_at(sql : String, pos : Int32, target : String) -> Bool {
  let tlen = target.length()
  if pos + tlen > sql.length() {
    return false
  }
  for k = 0; k < tlen; k = k + 1 {
    if sql[pos + k] != target[k] {
      return false
    }
  }
  true
}

///|
/// Rewrite SQLite-style `?` placeholders into PostgreSQL `$1, $2, ...`
/// positional parameters while safely skipping:
/// - Single-quoted string literals `'...'` (with `''` escapes) and PostgreSQL
///   escape strings `E'...'` (with `\'` and `\\` escapes)
/// - Double-quoted identifiers `"..."` (with `""` escapes)
/// - Line comments `-- ...\n`
/// - Nested block comments `/* ... /* ... */ ... */`
/// - PostgreSQL dollar-quoted strings `$$...$$` and `$tag$...$tag$`
///
/// Also rewrites `SqlQuery::write_in([])`'s empty-set subquery
/// `SELECT NULL WHERE 0` (when bounded by `(...)`) to PostgreSQL-valid
/// `SELECT NULL WHERE FALSE`.
fn rewrite_sql_placeholders(sql : String) -> (String, Int32) {
  let len = sql.length()
  let buf = StringBuilder()
  let mut i = 0
  let mut seg_start = 0
  let mut param_count = 0
  let empty_in_marker = "SELECT NULL WHERE 0"
  let marker_len = empty_in_marker.length()

  while i < len {
    let ch = sql[i]
    // 1. Escape string literal E'...' or e'...'
    if (ch == 'E' || ch == 'e') &&
      i + 1 < len &&
      sql[i + 1] == '\'' &&
      (i == 0 || !is_ident_char(sql[i - 1])) {
      i = i + 2
      while i < len {
        let c = sql[i]
        if c == '\\' && i + 1 < len {
          i = i + 2
        } else if c == '\'' {
          if i + 1 < len && sql[i + 1] == '\'' {
            i = i + 2
          } else {
            i = i + 1
            break
          }
        } else {
          i = i + 1
        }
      }
      continue
    }
    // 2. Single-quoted string literal '...'
    if ch == '\'' {
      i = i + 1
      while i < len {
        if sql[i] == '\'' {
          if i + 1 < len && sql[i + 1] == '\'' {
            i = i + 2
          } else {
            i = i + 1
            break
          }
        } else {
          i = i + 1
        }
      }
      continue
    }
    // 3. Double-quoted identifier "..."
    if ch == '"' {
      i = i + 1
      while i < len {
        if sql[i] == '"' {
          if i + 1 < len && sql[i + 1] == '"' {
            i = i + 2
          } else {
            i = i + 1
            break
          }
        } else {
          i = i + 1
        }
      }
      continue
    }
    // 4. Line comment -- ...
    if ch == '-' && i + 1 < len && sql[i + 1] == '-' {
      i = i + 2
      while i < len && sql[i] != '\n' {
        i = i + 1
      }
      continue
    }
    // 5. Block comment /* ... */ (supports PostgreSQL nesting)
    if ch == '/' && i + 1 < len && sql[i + 1] == '*' {
      i = i + 2
      let mut depth = 1
      while i < len && depth > 0 {
        if sql[i] == '/' && i + 1 < len && sql[i + 1] == '*' {
          depth = depth + 1
          i = i + 2
        } else if sql[i] == '*' && i + 1 < len && sql[i + 1] == '/' {
          depth = depth - 1
          i = i + 2
        } else {
          i = i + 1
        }
      }
      continue
    }
    // 6. Dollar-quoted string $$...$$ or $tag$...$tag$
    if ch == '$' {
      let tag_end = match_dollar_quote_tag(sql, i)
      if tag_end > i {
        let tag = sql[i:tag_end].to_owned()
        i = tag_end
        while i < len {
          if sql[i] == '$' && matches_at(sql, i, tag) {
            i = i + tag.length()
            break
          }
          i = i + 1
        }
        continue
      }
    }
    // 7. Empty write_in([]) subquery: (SELECT NULL WHERE 0) -> (SELECT NULL WHERE FALSE)
    if ch == 'S' &&
      matches_at(sql, i, empty_in_marker) &&
      (i == 0 || sql[i - 1] == '(' || is_sql_whitespace(sql[i - 1])) &&
      (i + marker_len == len || sql[i + marker_len] == ')') {
      if i > seg_start {
        buf.write_stringview(sql[seg_start:i])
      }
      buf.write_string("SELECT NULL WHERE FALSE")
      i = i + marker_len
      seg_start = i
      continue
    }
    // 8. Unquoted ? placeholder -> $1, $2, ...
    if ch == '?' {
      if i > seg_start {
        buf.write_stringview(sql[seg_start:i])
      }
      param_count = param_count + 1
      buf.write_char('$')
      buf.write_string(param_count.to_string())
      i = i + 1
      seg_start = i
      continue
    }
    i = i + 1
  }

  if seg_start == 0 {
    (sql, param_count)
  } else {
    if seg_start < len {
      buf.write_stringview(sql[seg_start:len])
    }
    (buf.to_string(), param_count)
  }
}

///|
/// Return `true` if `sql` contains an unquoted PostgreSQL positional parameter
/// such as `$1`, `$2`, etc.
fn has_pg_positional_param(sql : String) -> Bool {
  let len = sql.length()
  let mut i = 0
  while i < len {
    let ch = sql[i]
    if (ch == 'E' || ch == 'e') &&
      i + 1 < len &&
      sql[i + 1] == '\'' &&
      (i == 0 || !is_ident_char(sql[i - 1])) {
      i = i + 2
      while i < len {
        let c = sql[i]
        if c == '\\' && i + 1 < len {
          i = i + 2
        } else if c == '\'' {
          if i + 1 < len && sql[i + 1] == '\'' {
            i = i + 2
          } else {
            i = i + 1
            break
          }
        } else {
          i = i + 1
        }
      }
      continue
    }
    if ch == '\'' {
      i = i + 1
      while i < len {
        if sql[i] == '\'' {
          if i + 1 < len && sql[i + 1] == '\'' {
            i = i + 2
          } else {
            i = i + 1
            break
          }
        } else {
          i = i + 1
        }
      }
      continue
    }
    if ch == '"' {
      i = i + 1
      while i < len {
        if sql[i] == '"' {
          if i + 1 < len && sql[i + 1] == '"' {
            i = i + 2
          } else {
            i = i + 1
            break
          }
        } else {
          i = i + 1
        }
      }
      continue
    }
    if ch == '-' && i + 1 < len && sql[i + 1] == '-' {
      i = i + 2
      while i < len && sql[i] != '\n' {
        i = i + 1
      }
      continue
    }
    if ch == '/' && i + 1 < len && sql[i + 1] == '*' {
      i = i + 2
      let mut depth = 1
      while i < len && depth > 0 {
        if sql[i] == '/' && i + 1 < len && sql[i + 1] == '*' {
          depth = depth + 1
          i = i + 2
        } else if sql[i] == '*' && i + 1 < len && sql[i + 1] == '/' {
          depth = depth - 1
          i = i + 2
        } else {
          i = i + 1
        }
      }
      continue
    }
    if ch == '$' {
      let tag_end = match_dollar_quote_tag(sql, i)
      if tag_end > i {
        let tag = sql[i:tag_end].to_owned()
        i = tag_end
        while i < len {
          if sql[i] == '$' && matches_at(sql, i, tag) {
            i = i + tag.length()
            break
          }
          i = i + 1
        }
        continue
      }
      if i + 1 < len && sql[i + 1] >= '1' && sql[i + 1] <= '9' {
        return true
      }
    }
    i = i + 1
  }
  false
}

///|
/// Extract the leading SQL operation verb (uppercased, e.g. `"SELECT"`,
/// `"INSERT"`, `"UPDATE"`, `"DELETE"`, `"WITH"`, `"BEGIN"`, `"COMMIT"`,
/// `"ROLLBACK"`) after skipping leading whitespace and SQL comments.
fn extract_sql_operation(sql : String) -> String {
  let len = sql.length()
  let mut i = 0
  while i < len {
    let ch = sql[i]
    if is_sql_whitespace(ch) {
      i = i + 1
    } else if ch == '-' && i + 1 < len && sql[i + 1] == '-' {
      i = i + 2
      while i < len && sql[i] != '\n' {
        i = i + 1
      }
    } else if ch == '/' && i + 1 < len && sql[i + 1] == '*' {
      i = i + 2
      let mut depth = 1
      while i < len && depth > 0 {
        if sql[i] == '/' && i + 1 < len && sql[i + 1] == '*' {
          depth = depth + 1
          i = i + 2
        } else if sql[i] == '*' && i + 1 < len && sql[i + 1] == '/' {
          depth = depth - 1
          i = i + 2
        } else {
          i = i + 1
        }
      }
    } else {
      break
    }
  }
  if i >= len {
    return "QUERY"
  }
  let buf = StringBuilder()
  while i < len {
    let ch = sql[i]
    if ch >= 'a' && ch <= 'z' {
      buf.write_char(Int32::unsafe_to_char(ch.to_int() - 32))
      i = i + 1
    } else if (ch >= 'A' && ch <= 'Z') || ch == '_' {
      buf.write_char(Int32::unsafe_to_char(ch.to_int()))
      i = i + 1
    } else {
      break
    }
  }
  let op = buf.to_string()
  if op.length() == 0 {
    "QUERY"
  } else {
    op
  }
}

///|
/// Truncate SQL text cleanly for `db.query.text` telemetry without splitting a
/// UTF-16 surrogate pair.
fn truncate_sql(sql : String, max_len : Int32) -> String {
  if sql.length() <= max_len {
    return sql
  }
  let mut cut = max_len
  // Avoid leaving an unmatched UTF-16 high surrogate at the end of the slice.
  if cut > 0 {
    let last = sql[cut - 1].to_int()
    if last >= 0xd800 && last <= 0xdbff {
      cut = cut - 1
    }
  }
  sql[0:cut].to_owned()
}
