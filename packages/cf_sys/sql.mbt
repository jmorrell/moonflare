///|
const MAX_SAFE_SQL_INT : Int64 = 9007199254740991L

///|
const MIN_SAFE_SQL_INT : Int64 = -9007199254740991L

///|
/// Convert a typed `SqlValue` into the JS bind value accepted by both
/// Cloudflare D1 and Durable Object `SqlStorage`.
///
/// Raises `CfError` if `SqlValue::Int(n)` falls outside the IEEE-754 safe
/// integer range (`±(2^53 - 1)` = `±9007199254740991`), because Cloudflare's
/// JS SQLite and D1 bindings reject JS `BigInt` (`D1_TYPE_ERROR`) and would
/// silently round unsafe `Number` values. Bind large 64-bit IDs as
/// `SqlValue::Text` instead.
pub fn sql_value_to_js(value : SqlValue) -> JsValue raise CfError {
  match value {
    Null => js_null()
    Int(n) =>
      if n >= MIN_SAFE_SQL_INT && n <= MAX_SAFE_SQL_INT {
        js_from_double(n.to_double())
      } else {
        raise CfError::from_message(
          "SqlValue::Int(\{n}) exceeds IEEE-754 safe integer range (±9007199254740991 / ±(2^53-1)) supported by Cloudflare D1 and Durable Object SQLite JS bindings; bind large 64-bit IDs as SqlValue::Text instead",
        )
      }
    Real(d) => js_from_double(d)
    Text(s) => js_from_string(s)
    Blob(b) => js_from_bytes(b)
    Bool(b) => js_from_double(if b { 1.0 } else { 0.0 })
    Json(j) => js_from_string(stringify_json(j))
  }
}

///|
fn is_safe_exact_int(n : Double) -> Bool {
  !n.is_nan() &&
  !n.is_inf() &&
  n.trunc() == n &&
  n >= -9007199254740991.0 &&
  n <= 9007199254740991.0
}

///|
/// Newtype wrapper around `Int64` whose JSON and SQLite codecs bridge
/// Cloudflare D1 / Durable Object SQLite safe JS integers (`±(2^53 - 1)`) and
/// full 64-bit string-encoded integers without precision loss.
///
/// - `FromJson`: accepts an exact safe-integer `Json::Number` or a decimal
///   `Json::String`.
/// - `ToJson`: emits a `Json::Number` when within `±(2^53 - 1)`, or a decimal
///   `Json::String` outside that range.
/// - `ToSqlValue`: binds `SqlValue::Int(self.0)`.
#derive(Eq, Debug)
pub(all) struct SafeInt64(Int64)

///|
pub impl @json.FromJson for SafeInt64 with fn from_json(json, path) {
  match json {
    Number(n, ..) =>
      if is_safe_exact_int(n) {
        SafeInt64(n.to_int64())
      } else {
        raise path.error(
          "SafeInt64::from_json: expected exact safe integer (±9007199254740991) or string",
        )
      }
    String(s) =>
      SafeInt64(@string.parse_int64(s, radix=10)) catch {
        _ =>
          raise path.error(
            "SafeInt64::from_json: invalid Int64 string \"\{s}\"",
          )
      }
    _ =>
      raise path.error(
        "SafeInt64::from_json: expected safe integer number or string",
      )
  }
}

///|
pub impl @json.ToJson for SafeInt64 with fn to_json(self) {
  if self.0 >= MIN_SAFE_SQL_INT && self.0 <= MAX_SAFE_SQL_INT {
    Json::number(self.0.to_double())
  } else {
    Json::string(self.0.to_string())
  }
}

///|
pub impl ToSqlValue for SafeInt64 with fn to_sql_value(self) {
  SqlValue::Int(self.0)
}

///|
/// Recursively strip `Json::null()` object keys while preserving `null` array
/// elements so nested `#derive(FromJson)` structs with `Option[T]` fields
/// decode SQL `NULL` columns cleanly.
fn strip_json_nulls(value : Json) -> (Json, Bool) {
  match value {
    Object(map) => {
      let filtered : Map[String, Json] = Map([])
      let mut changed = false
      for k, v in map {
        if v is Null {
          changed = true
        } else {
          let (clean, child_changed) = strip_json_nulls(v)
          if child_changed {
            changed = true
          }
          filtered[k] = clean
        }
      }
      if changed {
        (Json::object(filtered), true)
      } else {
        (value, false)
      }
    }
    Array(arr) => {
      let out : Array[Json] = Array(capacity=arr.length())
      let mut changed = false
      for item in arr {
        let (clean, child_changed) = strip_json_nulls(item)
        if child_changed {
          changed = true
        }
        out.push(clean)
      }
      if changed {
        (Json::array(out), true)
      } else {
        (value, false)
      }
    }
    _ => (value, false)
  }
}

///|
/// Count total JSON nodes in `value` to bound path-guided coercion retries.
fn count_json_nodes(value : Json) -> Int32 {
  match value {
    Object(map) => {
      let mut total = 1
      for _, v in map {
        total = total + count_json_nodes(v)
      }
      total
    }
    Array(arr) => {
      let mut total = 1
      for item in arr {
        total = total + count_json_nodes(item)
      }
      total
    }
    _ => 1
  }
}

///|
/// Parse an RFC 6901 JSON Pointer (e.g. `"/user/flags/0"`) into unescaped
/// reference tokens.
fn parse_json_pointer(pointer : String) -> Array[String]? {
  let len = pointer.length()
  if len == 0 {
    return Some([])
  }
  if pointer[0] != '/' {
    return None
  }
  let tokens : Array[String] = []
  let buf = StringBuilder()
  let mut i = 1
  while i < len {
    let ch = pointer[i]
    if ch == '/' {
      tokens.push(buf.to_string())
      buf.reset()
      i = i + 1
    } else if ch == '~' && i + 1 < len {
      let next = pointer[i + 1]
      if next == '1' {
        buf.write_char('/')
        i = i + 2
      } else if next == '0' {
        buf.write_char('~')
        i = i + 2
      } else {
        buf.write_char(Int32::unsafe_to_char(ch.to_int()))
        i = i + 1
      }
    } else {
      buf.write_char(Int32::unsafe_to_char(ch.to_int()))
      i = i + 1
    }
  }
  tokens.push(buf.to_string())
  Some(tokens)
}

///|
fn parse_non_neg_index(token : String) -> Int32? {
  let len = token.length()
  if len == 0 {
    return None
  }
  if len > 1 && token[0] == '0' {
    return None
  }
  let mut i = 0
  let mut acc = 0
  while i < len {
    let code = token[i].to_int()
    if code < '0'.to_int() || code > '9'.to_int() {
      return None
    }
    acc = acc * 10 + (code - '0'.to_int())
    i = i + 1
  }
  Some(acc)
}

///|
fn coerce_sql_node(node : Json, msg : String) -> Json? {
  match node {
    Number(n, ..) => {
      let wants_uint64 = msg.contains("UInt64::from_json") ||
        msg.contains("UInt64")
      let wants_int64 = msg.contains("Int64::from_json") ||
        msg.contains("Int64")
      if (wants_int64 || wants_uint64) && is_safe_exact_int(n) {
        if wants_uint64 && !wants_int64 && n < 0.0 {
          return None
        }
        return Some(Json::string(n.to_int64().to_string()))
      }
      if (msg.contains("Bool::from_json") || msg.contains("expected boolean")) &&
        (n == 0.0 || n == 1.0) {
        return Some(Json::boolean(n != 0.0))
      }
      None
    }
    _ => None
  }
}

///|
fn coerce_at_path(
  node : Json,
  tokens : Array[String],
  depth : Int32,
  msg : String,
) -> Json? {
  if depth == tokens.length() {
    return coerce_sql_node(node, msg)
  }
  let tok = tokens[depth]
  match node {
    Object(map) =>
      match map.get(tok) {
        Some(child) =>
          match coerce_at_path(child, tokens, depth + 1, msg) {
            Some(updated) => {
              let next : Map[String, Json] = Map([])
              for k, v in map {
                next[k] = if k == tok { updated } else { v }
              }
              Some(Json::object(next))
            }
            None => None
          }
        None => None
      }
    Array(arr) =>
      match parse_non_neg_index(tok) {
        Some(idx) if idx < arr.length() =>
          match coerce_at_path(arr[idx], tokens, depth + 1, msg) {
            Some(updated) => {
              let next = arr.copy()
              next[idx] = updated
              Some(Json::array(next))
            }
            None => None
          }
        _ => None
      }
    _ => None
  }
}

///|
/// Decode a single SQL row `Json` object into `T`.
///
/// Adapts SQLite/D1 JS row representations to MoonBit `#derive(FromJson)`:
/// - Recursively strips `Json::null()` object keys so top-level and nested
///   `Option[U]` struct fields decode SQL `NULL` columns cleanly.
/// - On `JsonDecodeError` at a path, coerces exact safe-integer `Json::Number`
///   values (`|n| <= 9007199254740991`) to decimal strings for `Int64`/`UInt64`
///   fields, and `0`/`1` numbers to `Bool`, retrying with a bounded loop so
///   malformed rows still raise `JsonDecodeError`.
pub fn[T : @json.FromJson] decode_sql_row(
  row : Json,
) -> T raise @json.JsonDecodeError {
  let mut current = row
  let mut nulls_stripped = false
  let max_retries = count_json_nodes(row) + 1
  let mut attempt = 0
  while true {
    let res : Result[T, @json.JsonDecodeError] = Ok(@json.from_json(current)) catch {
      err => Err(err)
    }
    match res {
      Ok(val) => return val
      Err(err) => {
        if attempt >= max_retries {
          raise err
        }
        attempt = attempt + 1
        if !nulls_stripped {
          nulls_stripped = true
          let (stripped, dropped_null) = strip_json_nulls(current)
          if dropped_null {
            current = stripped
            continue
          }
        }
        match err {
          @json.JsonDecodeError((path, msg)) =>
            match parse_json_pointer(path.to_string()) {
              Some(tokens) =>
                match coerce_at_path(current, tokens, 0, msg) {
                  Some(updated) => current = updated
                  None => raise err
                }
              None => raise err
            }
        }
      }
    }
  }
  @json.from_json(current)
}

///|
/// Trait implemented by MoonBit values that can be bound as typed SQLite
/// parameters in `SqlQuery`, D1, and Durable Object `SqlStorage`.
pub(open) trait ToSqlValue {
  fn to_sql_value(Self) -> SqlValue
}

///|
pub impl ToSqlValue for SqlValue with fn to_sql_value(self) {
  self
}

///|
pub impl ToSqlValue for String with fn to_sql_value(self) {
  SqlValue::Text(self)
}

///|
pub impl ToSqlValue for StringView with fn to_sql_value(self) {
  SqlValue::Text(self.to_owned())
}

///|
pub impl ToSqlValue for Int32 with fn to_sql_value(self) {
  SqlValue::Int(self.to_int64())
}

///|
pub impl ToSqlValue for UInt32 with fn to_sql_value(self) {
  SqlValue::Int(self.to_uint64().reinterpret_as_int64())
}

///|
pub impl ToSqlValue for Int64 with fn to_sql_value(self) {
  SqlValue::Int(self)
}

///|
pub impl ToSqlValue for Float with fn to_sql_value(self) {
  SqlValue::Real(self.to_double())
}

///|
pub impl ToSqlValue for Double with fn to_sql_value(self) {
  SqlValue::Real(self)
}

///|
pub impl ToSqlValue for Bool with fn to_sql_value(self) {
  SqlValue::from_bool(self)
}

///|
pub impl ToSqlValue for Bytes with fn to_sql_value(self) {
  SqlValue::Blob(self)
}

///|
pub impl ToSqlValue for Json with fn to_sql_value(self) {
  SqlValue::from_json(self)
}

///|
pub impl[T : ToSqlValue] ToSqlValue for T? with fn to_sql_value(self) {
  match self {
    Some(v) => v.to_sql_value()
    None => SqlValue::Null
  }
}

///|
/// Parameterized SQLite query builder supporting MoonBit 1.0 `<+` template
/// syntax. Shared by D1 (`D1Database`) and Durable Object SQLite (`SqlStorage`).
///
/// Every interpolated expression `\{expr}` emits a `?` placeholder and appends
/// `expr.to_sql_value()` to `params`, preventing SQL injection by construction.
///
/// Note on `LIKE` patterns: do not place `\{expr}` inside SQL string quotes
/// (e.g. `'%\{x}%'` produces a literal `'?'`); pass `"%\{x}%"` as the bound
/// parameter (`LIKE \{"%\{x}%"}`) or concatenate in SQL (`LIKE '%' || \{x} || '%'`).
///
/// ```moonbit nocheck
/// let q = @cf.SqlQuery::new()
/// q <+ $|SELECT id, name FROM users
///      $|WHERE active = \{true} AND id IN (\{q => q.write_in(ids)})
/// ```
struct SqlQuery {
  buf : StringBuilder
  params : Array[SqlValue]
  scan_state : JsValue
  mut invalid_reason : String?
}

///|
extern "js" fn js_sql_scan_state_new() -> JsValue =
  #| () => ({ q: 0, e: 0, t: "", d: 0, l: 0, id: 0 })

///|
extern "js" fn js_sql_scan_error(st : JsValue) -> String =
  #| (st) => st.q ? "SqlQuery: interpolation inside SQL single quotes creates literal '?' (use LIKE pattern)"
  #|   : st.t ? "SqlQuery: interpolation inside SQL dollar-quoted string creates literal '?'"
  #|   : st.l ? "SqlQuery: interpolation inside SQL line comment (--)"
  #|   : st.d ? "SqlQuery: interpolation inside SQL block comment (/* */)"
  #|   : ""

///|
extern "js" fn js_sql_scan(s : String, st : JsValue) -> Unit =
  #| (s, st) => {
  #|   for (let i = 0, n = s.length; i < n; ) {
  #|     const c = s.charCodeAt(i), nx = s.charCodeAt(i + 1);
  #|     if (st.l) { if (c === 10) st.l = 0; i++; st.id = 0; continue; }
  #|     if (st.d) { if (c === 47 && nx === 42) { st.d++; i += 2; } else if (c === 42 && nx === 47) { st.d--; i += 2; } else i++; st.id = 0; continue; }
  #|     if (st.q === 2) { if (st.e) { st.e = 0; i++; } else if (c === 92) { i + 1 < n ? i += 2 : (st.e = 1, i++); } else if (c === 39) { nx === 39 ? i += 2 : (st.q = 0, i++); } else i++; st.id = 0; continue; }
  #|     if (st.q === 1) { if (c === 39) { nx === 39 ? i += 2 : (st.q = 0, i++); } else i++; st.id = 0; continue; }
  #|     if (st.t) { if (c === 36 && s.startsWith(st.t, i)) { i += st.t.length; st.t = ""; } else i++; st.id = 0; continue; }
  #|     if (!st.id && (c === 69 || c === 101) && nx === 39) { st.q = 2; i += 2; st.id = 0; }
  #|     else if (c === 39) { st.q = 1; i++; st.id = 0; }
  #|     else if (c === 36) { const m = /^\$(?:[A-Za-z_]\w*)?\$/.exec(s.slice(i)); if (m) { st.t = m[0]; i += m[0].length; st.id = 0; } else { st.id = 1; i++; } }
  #|     else if (c === 45 && nx === 45) { st.l = 1; i += 2; st.id = 0; }
  #|     else if (c === 47 && nx === 42) { st.d = 1; i += 2; st.id = 0; }
  #|     else { st.id = /[\w$]/.test(s[i]) ? 1 : 0; i++; }
  #|   }
  #| }

///|
pub fn SqlQuery::new() -> SqlQuery {
  {
    buf: StringBuilder(),
    params: [],
    scan_state: js_sql_scan_state_new(),
    invalid_reason: None,
  }
}

///|
fn SqlQuery::scan_sql(self : SqlQuery, s : String) -> Unit {
  js_sql_scan(s, self.scan_state)
}

///|
fn SqlQuery::check_interpolation_context(self : SqlQuery) -> Unit {
  if self.invalid_reason is Some(_) {
    return
  }
  let err = js_sql_scan_error(self.scan_state)
  if err.length() > 0 {
    self.invalid_reason = Some(err)
  }
}

///|
/// Validate that no `\{expr}` interpolation occurred inside SQL single quotes
/// or comments. Raises `CfError` with guidance if the query is invalid.
pub fn SqlQuery::validate(self : SqlQuery) -> Unit raise CfError {
  match self.invalid_reason {
    Some(reason) => raise CfError::from_message(reason)
    None => ()
  }
}

///|
/// Return the parameterized SQL text with `?` placeholders.
pub fn SqlQuery::sql(self : SqlQuery) -> String {
  self.buf.to_string()
}

///|
/// Return a copy of the collected typed bind parameters.
pub fn SqlQuery::params(self : SqlQuery) -> Array[SqlValue] {
  self.params.copy()
}

///|
/// Append literal SQL markup (invoked by MoonBit `<+`).
pub fn SqlQuery::write_string(self : SqlQuery, s : String) -> Unit {
  self.scan_sql(s)
  self.buf.write_string(s)
}

///|
/// Emit a `?` placeholder and push `value.to_sql_value()` onto the bind list
/// (invoked by MoonBit `<+` for every `\{expr}` interpolation).
pub fn[T : ToSqlValue] SqlQuery::write_string_interpolation(
  self : SqlQuery,
  value : T,
) -> Unit {
  self.check_interpolation_context()
  self.buf.write_string("?")
  self.params.push(value.to_sql_value())
}

///|
/// Explicit escape hatch for appending dynamic trusted SQL identifiers or
/// clauses verbatim (never pass untrusted user input here).
pub fn SqlQuery::write_raw(self : SqlQuery, sql : String) -> Unit {
  self.scan_sql(sql)
  self.buf.write_string(sql)
}

///|
/// Append another parameterized `SqlQuery` (both its SQL text and bound
/// parameters) onto `self`, allowing dynamic optional clauses (e.g. `WHERE`
/// filters) to be composed safely without `write_raw`.
pub fn SqlQuery::append(self : SqlQuery, other : SqlQuery) -> Unit {
  if self.invalid_reason is None {
    match other.invalid_reason {
      Some(reason) => self.invalid_reason = Some(reason)
      None =>
        if other.params.length() > 0 {
          self.check_interpolation_context()
        }
    }
  }
  let other_sql = other.sql()
  self.scan_sql(other_sql)
  self.buf.write_string(other_sql)
  for p in other.params {
    self.params.push(p)
  }
}

///|
/// Append a parameterized `IN (...)` value list:
/// - Non-empty: emits `?, ?, ...` and pushes each `v.to_sql_value()`.
/// - Empty `[]`: emits `SELECT NULL WHERE 0`, a valid SQLite empty-set subquery
///   that evaluates cleanly for both `col IN (...)` (false) and `col NOT IN (...)` (true).
pub fn[T : ToSqlValue] SqlQuery::write_in(
  self : SqlQuery,
  values : Array[T],
) -> Unit {
  self.check_interpolation_context()
  if values.length() == 0 {
    self.buf.write_string("SELECT NULL WHERE 0")
  } else {
    for i = 0; i < values.length(); i = i + 1 {
      if i > 0 {
        self.buf.write_string(", ")
      }
      self.buf.write_string("?")
      self.params.push(values[i].to_sql_value())
    }
  }
}

///|
/// Bind a heterogeneous array of `ToSqlValue` parameters to a D1 prepared
/// statement (e.g. `stmt.bind_params(["alice", 42, true, (None : String?)])`).
pub fn D1PreparedStatement::bind_params(
  self : D1PreparedStatement,
  values : Array[&ToSqlValue],
) -> D1PreparedStatement raise CfError {
  let typed : Array[SqlValue] = Array(capacity=values.length())
  for v in values {
    typed.push(v.to_sql_value())
  }
  self.bind_typed(typed)
}

///|
/// Prepare a `SqlQuery` on D1 and bind its typed parameters.
pub fn D1Database::prepare_query(
  self : D1Database,
  q : SqlQuery,
) -> D1PreparedStatement raise CfError {
  q.validate()
  let stmt = self.prepare(q.sql())
  if q.params.length() > 0 {
    stmt.bind_typed(q.params)
  } else {
    stmt
  }
}

///|
/// Prepare, bind, and execute a `SqlQuery` on D1, returning all rows (`all()`).
pub async fn D1Database::query(
  self : D1Database,
  q : SqlQuery,
) -> D1Result raise CfError {
  q.validate()
  self.prepare_query(q).all()
}

///|
/// Execute a `SqlQuery` on D1 and decode every row into a typed MoonBit value.
pub async fn[T : @json.FromJson] D1Database::query_as(
  self : D1Database,
  q : SqlQuery,
) -> Array[T] raise Error {
  q.validate()
  self.query(q).rows_as()
}

///|
/// Execute a `SqlQuery` on D1 and decode the first row into a typed MoonBit value.
pub async fn[T : @json.FromJson] D1Database::first_as(
  self : D1Database,
  q : SqlQuery,
) -> T? raise Error {
  q.validate()
  self.prepare_query(q).first_as()
}

///|
/// Prepare, bind, and execute a mutating `SqlQuery` on D1 (`run()`).
pub async fn D1Database::run_query(
  self : D1Database,
  q : SqlQuery,
) -> D1Result raise CfError {
  q.validate()
  self.prepare_query(q).run()
}

///|
/// Prepare a `SqlQuery` on a `D1DatabaseSession` and bind its typed parameters.
pub fn D1DatabaseSession::prepare_query(
  self : D1DatabaseSession,
  q : SqlQuery,
) -> D1PreparedStatement raise CfError {
  q.validate()
  let stmt = self.prepare(q.sql())
  if q.params.length() > 0 {
    stmt.bind_typed(q.params)
  } else {
    stmt
  }
}

///|
/// Prepare, bind, and execute a `SqlQuery` on a `D1DatabaseSession`, returning all rows (`all()`).
pub async fn D1DatabaseSession::query(
  self : D1DatabaseSession,
  q : SqlQuery,
) -> D1Result raise CfError {
  q.validate()
  self.prepare_query(q).all()
}

///|
/// Execute a `SqlQuery` on a `D1DatabaseSession` and decode every row into a typed MoonBit value.
pub async fn[T : @json.FromJson] D1DatabaseSession::query_as(
  self : D1DatabaseSession,
  q : SqlQuery,
) -> Array[T] raise Error {
  q.validate()
  self.query(q).rows_as()
}

///|
/// Execute a `SqlQuery` on a `D1DatabaseSession` and decode the first row into a typed MoonBit value.
pub async fn[T : @json.FromJson] D1DatabaseSession::first_as(
  self : D1DatabaseSession,
  q : SqlQuery,
) -> T? raise Error {
  q.validate()
  self.prepare_query(q).first_as()
}

///|
/// Prepare, bind, and execute a mutating `SqlQuery` on a `D1DatabaseSession` (`run()`).
pub async fn D1DatabaseSession::run_query(
  self : D1DatabaseSession,
  q : SqlQuery,
) -> D1Result raise CfError {
  q.validate()
  self.prepare_query(q).run()
}
