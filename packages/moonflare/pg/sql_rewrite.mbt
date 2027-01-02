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
/// Try to skip a single SQL literal, quoted identifier, comment, or
/// dollar-quoted string starting at `start`. Returns `Some(next_index)` if a
/// token was skipped, or `None` otherwise.
fn skip_quoted_or_comment(sql : String, start : Int32) -> Int32? {
  let len = sql.length()
  let ch = sql[start]
  if (ch == 'E' || ch == 'e') &&
    start + 1 < len &&
    sql[start + 1] == '\'' &&
    (start == 0 || !is_ident_char(sql[start - 1])) {
    let mut i = start + 2
    while i < len {
      let c = sql[i]
      if c == '\\' && i + 1 < len {
        i = i + 2
      } else if c == '\'' {
        if i + 1 < len && sql[i + 1] == '\'' {
          i = i + 2
        } else {
          return Some(i + 1)
        }
      } else {
        i = i + 1
      }
    }
    return Some(i)
  }
  if ch == '\'' {
    let mut i = start + 1
    while i < len {
      if sql[i] == '\'' {
        if i + 1 < len && sql[i + 1] == '\'' {
          i = i + 2
        } else {
          return Some(i + 1)
        }
      } else {
        i = i + 1
      }
    }
    return Some(i)
  }
  if ch == '"' {
    let mut i = start + 1
    while i < len {
      if sql[i] == '"' {
        if i + 1 < len && sql[i + 1] == '"' {
          i = i + 2
        } else {
          return Some(i + 1)
        }
      } else {
        i = i + 1
      }
    }
    return Some(i)
  }
  if ch == '-' && start + 1 < len && sql[start + 1] == '-' {
    let mut i = start + 2
    while i < len && sql[i] != '\n' {
      i = i + 1
    }
    return Some(i)
  }
  if ch == '/' && start + 1 < len && sql[start + 1] == '*' {
    let mut i = start + 2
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
    return Some(i)
  }
  if ch == '$' {
    let tag_end = match_dollar_quote_tag(sql, start)
    if tag_end > start {
      let tag = sql[start:tag_end].to_owned()
      let mut i = tag_end
      while i < len {
        if sql[i] == '$' && matches_at(sql, i, tag) {
          return Some(i + tag.length())
        }
        i = i + 1
      }
      return Some(i)
    }
  }
  None
}

///|
const EMPTY_IN_MARKER : String = "SELECT NULL WHERE 0"

///|
/// Match `[NOT] IN (SELECT NULL WHERE 0)` starting at `start` (must sit at a
/// word boundary on `N`/`n`/`I`/`i`). Returns `(end_index_exclusive, is_not)`.
fn match_empty_in_clause(sql : String, start : Int32) -> (Int32, Bool)? {
  let len = sql.length()
  if start >= len || (start > 0 && is_ident_char(sql[start - 1])) {
    return None
  }
  let (after_in, is_not) = match match_keyword(sql, start, "NOT") {
    Some(after_not) =>
      match match_keyword(sql, after_not, "IN") {
        Some(p) => (p, true)
        None => return None
      }
    None =>
      match match_keyword(sql, start, "IN") {
        Some(p) => (p, false)
        None => return None
      }
  }
  let lparen = skip_ws_and_comments(sql, after_in)
  if lparen >= len || sql[lparen] != '(' {
    return None
  }
  let inner = skip_ws_and_comments(sql, lparen + 1)
  if !matches_at(sql, inner, EMPTY_IN_MARKER) {
    return None
  }
  let rparen = skip_ws_and_comments(sql, inner + EMPTY_IN_MARKER.length())
  if rparen >= len || sql[rparen] != ')' {
    return None
  }
  Some((rparen + 1, is_not))
}

///|
/// Rewrite SQLite-style `?` placeholders into PostgreSQL `$1, $2, ...`
/// positional parameters while safely skipping string literals, escape strings,
/// double-quoted identifiers, comments, and dollar-quoted strings.
///
/// Also rewrites `SqlQuery::write_in([])`'s empty-set subquery so it works
/// against every PostgreSQL column type (`INT`, `BIGINT`, `UUID`, `TEXT`,
/// `JSONB`, etc.) instead of failing with `42883: operator does not exist:
/// integer = text`:
/// - `IN (SELECT NULL WHERE 0)` -> `= ANY('{}')`
/// - `NOT IN (SELECT NULL WHERE 0)` -> `<> ALL('{}')`
/// - Standalone `(SELECT NULL WHERE 0)` fallback -> `(SELECT NULL WHERE FALSE)`
fn rewrite_sql_placeholders(sql : String) -> (String, Int32) {
  let len = sql.length()
  let buf = StringBuilder()
  let mut i = 0
  let mut seg_start = 0
  let mut param_count = 0
  let marker_len = EMPTY_IN_MARKER.length()

  while i < len {
    match skip_quoted_or_comment(sql, i) {
      Some(next) => {
        i = next
        continue
      }
      None => ()
    }
    let ch = sql[i]
    // Empty write_in([]) in IN / NOT IN clause -> polymorphic empty-array
    // comparison (`= ANY('{}')` / `<> ALL('{}')`). In PostgreSQL,
    // `id IN (SELECT NULL WHERE FALSE)` fails with SQLSTATE 42883 because an
    // untyped NULL subquery column resolves to `text`.
    if ch == 'N' || ch == 'n' || ch == 'I' || ch == 'i' {
      match match_empty_in_clause(sql, i) {
        Some((end_idx, is_not)) => {
          if i > seg_start {
            buf.write_stringview(sql[seg_start:i])
          }
          buf.write_string(if is_not { "<> ALL('{}')" } else { "= ANY('{}')" })
          i = end_idx
          seg_start = i
          continue
        }
        None => ()
      }
    }
    // Standalone empty write_in([]) subquery fallback:
    // (SELECT NULL WHERE 0) -> (SELECT NULL WHERE FALSE)
    if ch == 'S' &&
      matches_at(sql, i, EMPTY_IN_MARKER) &&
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
    // Unquoted ? placeholder -> $1, $2, ...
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
    match skip_quoted_or_comment(sql, i) {
      Some(next) => {
        i = next
        continue
      }
      None => ()
    }
    if sql[i] == '$' && i + 1 < len && sql[i + 1] >= '1' && sql[i + 1] <= '9' {
      return true
    }
    i = i + 1
  }
  false
}

///|
fn skip_ws_and_comments(sql : String, start : Int32) -> Int32 {
  let len = sql.length()
  let mut i = start
  while i < len {
    let ch = sql[i]
    if is_sql_whitespace(ch) {
      i = i + 1
    } else if (ch == '-' && i + 1 < len && sql[i + 1] == '-') ||
      (ch == '/' && i + 1 < len && sql[i + 1] == '*') {
      match skip_quoted_or_comment(sql, i) {
        Some(next) => i = next
        None => break
      }
    } else {
      break
    }
  }
  i
}

///|
fn read_upper_word(sql : String, start : Int32) -> (String, Int32) {
  let len = sql.length()
  let mut i = start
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
  (buf.to_string(), i)
}

///|
/// Extract the leading SQL operation verb (uppercased, e.g. `"SELECT"`,
/// `"INSERT"`, `"UPDATE"`, `"DELETE"`, `"WITH"`, `"BEGIN"`, `"COMMIT"`,
/// `"ROLLBACK"`) after skipping leading whitespace and SQL comments.
fn extract_sql_operation(sql : String) -> String {
  let i = skip_ws_and_comments(sql, 0)
  if i >= sql.length() {
    return "QUERY"
  }
  let (op, _) = read_upper_word(sql, i)
  if op.length() == 0 {
    "QUERY"
  } else {
    op
  }
}

///|
fn read_sql_ident_segment(sql : String, start : Int32) -> (String, Int32)? {
  let len = sql.length()
  let i0 = skip_ws_and_comments(sql, start)
  if i0 >= len {
    return None
  }
  let ch = sql[i0]
  if ch == '(' || ch == ')' || ch == ',' || ch == ';' || ch == '.' {
    return None
  }
  if ch == '"' {
    let mut i = i0 + 1
    let mut has_esc = false
    while i < len {
      if sql[i] == '"' {
        if i + 1 < len && sql[i + 1] == '"' {
          has_esc = true
          i = i + 2
        } else {
          if i == i0 + 1 {
            return None
          }
          if !has_esc {
            return Some((sql[i0 + 1:i].to_owned(), i + 1))
          }
          let mut out = ""
          let mut j = i0 + 1
          let mut seg = j
          while j < i {
            if sql[j] == '"' && j + 1 < i && sql[j + 1] == '"' {
              out = out + sql[seg:j + 1].to_owned()
              j = j + 2
              seg = j
            } else {
              j = j + 1
            }
          }
          if seg < i {
            out = out + sql[seg:i].to_owned()
          }
          return Some((out, i + 1))
        }
      } else {
        i = i + 1
      }
    }
    return None
  }
  let mut i = i0
  while i < len {
    let c = sql[i]
    if is_sql_whitespace(c) ||
      c == ',' ||
      c == '(' ||
      c == ')' ||
      c == ';' ||
      c == '.' ||
      (c == '-' && i + 1 < len && sql[i + 1] == '-') ||
      (c == '/' && i + 1 < len && sql[i + 1] == '*') {
      break
    }
    i = i + 1
  }
  if i == i0 {
    None
  } else {
    Some((sql[i0:i].to_owned(), i))
  }
}

///|
fn read_sql_table_name(sql : String, start : Int32) -> String? {
  let len = sql.length()
  let (first, first_end) = match read_sql_ident_segment(sql, start) {
    Some(pair) => pair
    None => return None
  }
  let mut name = first
  let mut pos = first_end
  while true {
    let next = skip_ws_and_comments(sql, pos)
    if next < len && sql[next] == '.' {
      match read_sql_ident_segment(sql, next + 1) {
        Some((part, after)) => {
          name = name + "." + part
          pos = after
        }
        None => return None
      }
    } else {
      break
    }
  }
  Some(name)
}

///|
fn match_keyword(sql : String, start : Int32, keyword : String) -> Int32? {
  let pos = skip_ws_and_comments(sql, start)
  let (word, end) = read_upper_word(sql, pos)
  if word == keyword && (end >= sql.length() || !is_ident_char(sql[end])) {
    Some(end)
  } else {
    None
  }
}

///|
/// Extract the primary target table/collection name for `db.collection.name`
/// telemetry from standard DML/DDL SQL statements (`SELECT ... FROM`,
/// `INSERT INTO`, `UPDATE`, `DELETE FROM`, `TRUNCATE [TABLE]`).
///
/// Preserves schema qualification (e.g. `public.bookmarks`), strips double
/// quotes (`"bookmarks"` -> `bookmarks`), handles leading/inline SQL comments
/// and `ONLY`, stops at whitespace/`,`/`(`/`;`/`)`, and returns `None` when not
/// cleanly extractable (`SELECT 1`, subquery `FROM (`, `BEGIN`, CTEs, etc.).
fn extract_sql_collection(sql : String) -> String? {
  let len = sql.length()
  let start = skip_ws_and_comments(sql, 0)
  if start >= len {
    return None
  }
  let (op, after_op) = read_upper_word(sql, start)
  if op.length() == 0 || (after_op < len && is_ident_char(sql[after_op])) {
    return None
  }
  let read_after_only = fn(p : Int32) -> String? {
    read_sql_table_name(sql, match_keyword(sql, p, "ONLY").unwrap_or(p))
  }
  match op {
    "INSERT" =>
      match match_keyword(sql, after_op, "INTO") {
        Some(p) => read_sql_table_name(sql, p)
        None => None
      }
    "UPDATE" => read_after_only(after_op)
    "DELETE" =>
      match match_keyword(sql, after_op, "FROM") {
        Some(p) => read_after_only(p)
        None => None
      }
    "TRUNCATE" =>
      read_after_only(match_keyword(sql, after_op, "TABLE").unwrap_or(after_op))
    "SELECT" => {
      let mut i = after_op
      let mut depth = 0
      let mut prev_was_as = false
      while i < len {
        match skip_quoted_or_comment(sql, i) {
          Some(next) => {
            i = next
            continue
          }
          None => ()
        }
        let ch = sql[i]
        if ch == '(' {
          depth = depth + 1
          prev_was_as = false
          i = i + 1
        } else if ch == ')' {
          if depth == 0 {
            return None
          }
          depth = depth - 1
          prev_was_as = false
          i = i + 1
        } else if ch == ';' && depth == 0 {
          return None
        } else if is_ident_char(ch) &&
          !(ch >= '0' && ch <= '9') &&
          (i == 0 || !is_ident_char(sql[i - 1])) {
          let (word, end) = read_upper_word(sql, i)
          if depth == 0 && (end >= len || !is_ident_char(sql[end])) {
            if word == "FROM" && !prev_was_as {
              return read_after_only(end)
            }
            prev_was_as = word == "AS"
          } else {
            prev_was_as = false
          }
          i = end
        } else {
          if !is_sql_whitespace(ch) {
            prev_was_as = false
          }
          i = i + 1
        }
      }
      None
    }
    _ => None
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
