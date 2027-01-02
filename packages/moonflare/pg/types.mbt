///|
/// TLS negotiation mode for PostgreSQL TCP connections.
#derive(Eq, Debug)
pub(all) enum SslMode {
  /// Plain unencrypted TCP (used by default for Cloudflare Hyperdrive, which
  /// terminates TLS on Cloudflare's side).
  Off
  /// Direct TLS from byte 0 (`secureTransport: "on"`, e.g. PG 17 direct SSL).
  On
  /// PostgreSQL `SSLRequest` handshake followed by `socket.start_tls()`
  /// (`secureTransport: "starttls"`). Default for direct connections.
  StartTls
}

///|
pub fn SslMode::to_string(self : SslMode) -> String {
  match self {
    Off => "off"
    On => "on"
    StartTls => "starttls"
  }
}

///|
pub impl Show for SslMode with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Column metadata returned in a PostgreSQL `RowDescription` ('T') message.
#derive(Eq, Debug)
pub(all) struct PgColumn {
  name : String
  table_oid : Int32
  column_attr : Int32
  type_oid : Int32
  type_size : Int32
  type_modifier : Int32
  format_code : Int32
}

///|
/// Structured result returned by PostgreSQL queries and commands.
///
/// Mirrors D1 / Durable Object `SqlStorage` ergonomics with `rows_as()`,
/// `first_as()`, and `to_json_rows()`.
#derive(Eq, Debug)
pub(all) struct PgResult {
  columns : Array[PgColumn]
  rows : Array[Array[@json.Json]]
  row_count : Int32
  command_tag : String
}

///|
/// Semantic classification of common PostgreSQL SQLSTATE error codes.
#derive(Eq, Debug)
pub(all) enum PgErrorKind {
  /// SQLSTATE `23505` (`unique_violation`)
  UniqueViolation
  /// SQLSTATE `23514` (`check_violation`)
  CheckViolation
  /// SQLSTATE `23503` (`foreign_key_violation`)
  ForeignKeyViolation
  /// SQLSTATE `23502` (`not_null_violation`)
  NotNullViolation
  /// SQLSTATE `40001` (`serialization_failure`)
  SerializationFailure
  /// SQLSTATE `40P01` (`deadlock_detected`)
  DeadlockDetected
  /// SQLSTATE `22P02` (`invalid_text_representation`)
  InvalidTextRepresentation
  /// Any other SQLSTATE code (including empty string).
  Other(String)
}

///|
/// Structured PostgreSQL server `ErrorResponse` ('E') preserving the SQLSTATE
/// code and diagnostic fields.
#derive(Eq, Debug)
pub(all) suberror PgError {
  PgError(
    message~ : String,
    code~ : String,
    severity~ : String,
    detail~ : String?,
    hint~ : String?,
    constraint~ : String?,
    schema~ : String?,
    table~ : String?,
    column~ : String?,
    datatype~ : String?,
  )
}

///|
pub fn PgError::message(self : PgError) -> String {
  match self {
    PgError(message~, ..) => message
  }
}

///|
pub fn PgError::code(self : PgError) -> String {
  match self {
    PgError(code~, ..) => code
  }
}

///|
pub fn PgError::severity(self : PgError) -> String {
  match self {
    PgError(severity~, ..) => severity
  }
}

///|
pub fn PgError::detail(self : PgError) -> String? {
  match self {
    PgError(detail~, ..) => detail
  }
}

///|
pub fn PgError::hint(self : PgError) -> String? {
  match self {
    PgError(hint~, ..) => hint
  }
}

///|
pub fn PgError::constraint(self : PgError) -> String? {
  match self {
    PgError(constraint~, ..) => constraint
  }
}

///|
pub fn PgError::schema(self : PgError) -> String? {
  match self {
    PgError(schema~, ..) => schema
  }
}

///|
pub fn PgError::table(self : PgError) -> String? {
  match self {
    PgError(table~, ..) => table
  }
}

///|
pub fn PgError::column(self : PgError) -> String? {
  match self {
    PgError(column~, ..) => column
  }
}

///|
pub fn PgError::datatype(self : PgError) -> String? {
  match self {
    PgError(datatype~, ..) => datatype
  }
}

///|
/// Classify this error's SQLSTATE code into a typed `PgErrorKind`.
pub fn PgError::kind(self : PgError) -> PgErrorKind {
  match self.code() {
    "23505" => UniqueViolation
    "23514" => CheckViolation
    "23503" => ForeignKeyViolation
    "23502" => NotNullViolation
    "40001" => SerializationFailure
    "40P01" => DeadlockDetected
    "22P02" => InvalidTextRepresentation
    other => Other(other)
  }
}

///|
pub fn PgError::to_string(self : PgError) -> String {
  match self {
    PgError(message~, code~, severity~, detail~, hint~, constraint~, ..) => {
      let buf = StringBuilder()
      buf.write_string(severity)
      if code.length() > 0 {
        buf.write_string(" [")
        buf.write_string(code)
        buf.write_string("]")
      }
      buf.write_string(": ")
      buf.write_string(message)
      match detail {
        Some(d) => {
          buf.write_string(" (detail: ")
          buf.write_string(d)
          buf.write_string(")")
        }
        None => ()
      }
      match constraint {
        Some(c) => {
          buf.write_string(" [constraint: ")
          buf.write_string(c)
          buf.write_string("]")
        }
        None => ()
      }
      match hint {
        Some(h) => {
          buf.write_string(" — hint: ")
          buf.write_string(h)
        }
        None => ()
      }
      buf.to_string()
    }
  }
}

///|
pub impl Show for PgError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
const OID_BOOL : Int32 = 16

///|
const OID_BYTEA : Int32 = 17

///|
const OID_INT8 : Int32 = 20

///|
const OID_INT2 : Int32 = 21

///|
const OID_INT4 : Int32 = 23

///|
const OID_JSON : Int32 = 114

///|
const OID_FLOAT4 : Int32 = 700

///|
const OID_FLOAT8 : Int32 = 701

///|
const OID_NUMERIC : Int32 = 1700

///|
const OID_JSONB : Int32 = 3802

///|
const MAX_SAFE_JS_INT : Int64 = 9007199254740991L

///|
const MIN_SAFE_JS_INT : Int64 = -9007199254740991L

///|
extern "js" fn js_parse_double(s : String) -> Double =
  #| (s) => Number(s)

///|
extern "js" fn js_double_to_string(d : Double) -> String =
  #| (d) => String(d)

///|
/// Lightweight exact ASCII base-10 signed 64-bit integer parser (avoids pulling
/// `core/strconv` tables into Workers bundles).
fn parse_int64_ascii(raw : String) -> Int64? {
  let len = raw.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if raw[0] == '-' {
    neg = true
    idx = 1
  } else if raw[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  // Accumulate as unsigned 64-bit magnitude to handle INT64_MIN cleanly.
  let max_mag : UInt64 = if neg {
    9223372036854775808UL
  } else {
    9223372036854775807UL
  }
  let mut acc : UInt64 = 0UL
  while idx < len {
    let ch = raw[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    let digit = (ch.to_int() - 48).to_uint64()
    if acc > (max_mag - digit) / 10UL {
      return None
    }
    acc = acc * 10UL + digit
    idx = idx + 1
  }
  if neg {
    if acc == 9223372036854775808UL {
      Some(-9223372036854775808L)
    } else {
      Some(-acc.reinterpret_as_int64())
    }
  } else {
    Some(acc.reinterpret_as_int64())
  }
}

///|
fn parse_finite_double(s : String) -> Double? {
  if s.length() == 0 {
    return None
  }
  let d = js_parse_double(s)
  if d.is_nan() || d.is_inf() {
    None
  } else {
    Some(d)
  }
}

///|
fn hex_nibble(ch : UInt16) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - 48)
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 87)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 55)
  } else {
    None
  }
}

///|
fn encode_bytea_hex(data : Bytes) -> String {
  let digits = "0123456789abcdef"
  let buf = StringBuilder()
  buf.write_string("\\x")
  for i = 0; i < data.length(); i = i + 1 {
    let b = data[i].to_int()
    buf.write_char(Int32::unsafe_to_char(digits[(b >> 4) & 0x0f].to_int()))
    buf.write_char(Int32::unsafe_to_char(digits[b & 0x0f].to_int()))
  }
  buf.to_string()
}

///|
/// Wrapper around raw `Bytes` for PostgreSQL `BYTEA` columns.
///
/// - `FromJson` accepts either standard Base64 strings (produced when `@pg`
///   decodes `OID_BYTEA` result cells into JSON) or PostgreSQL hex strings
///   (`\x...` / `\X...`).
/// - `ToJson` encodes as a standard Base64 JSON string (matching `OID_BYTEA`
///   result cells).
/// - `@cf_sys.ToSqlValue` binds the underlying bytes as `SqlValue::Blob`, which
///   `@pg` encodes in PostgreSQL hex format (`\x...`).
#derive(Eq, Debug)
pub(all) struct Bytea(Bytes)

///|
/// Return the underlying raw `Bytes`.
pub fn Bytea::to_bytes(self : Bytea) -> Bytes {
  self.0
}

///|
pub impl @json.ToJson for Bytea with fn to_json(self) {
  Json::string(base64_encode(self.0))
}

///|
pub impl @json.FromJson for Bytea with fn from_json(json, path) {
  match json {
    String(s) => {
      let raw = if s.length() >= 2 &&
        s[0] == '\\' &&
        (s[1] == 'x' || s[1] == 'X') {
        decode_bytea(s) catch {
          err =>
            raise @json.JsonDecodeError(
              (path, "Bytea::from_json: \{err.message()}"),
            )
        }
      } else {
        decode_base64(s) catch {
          err =>
            raise @json.JsonDecodeError(
              (path, "Bytea::from_json: \{err.message()}"),
            )
        }
      }
      Bytea(raw)
    }
    _ =>
      raise @json.JsonDecodeError((path, "Bytea::from_json: expected string"))
  }
}

///|
pub impl @cf_sys.ToSqlValue for Bytea with fn to_sql_value(self) {
  @cf_sys.SqlValue::Blob(self.0)
}

///|
/// Decode a raw PostgreSQL `BYTEA` wire-protocol text representation (standard
/// hex format `\x...` or legacy escape format) into raw `Bytes`.
///
/// **Do NOT call this on JSON cells returned by `PgResult::rows`!** `@pg`
/// decodes `OID_BYTEA` result cells into standard Base64 JSON strings; passing
/// a Base64 string to `decode_bytea` will silently interpret it as legacy
/// Postgres escape ASCII and return corrupted bytes. Decode `BYTEA` result
/// columns using `@pg.Bytea` (via `rows_as`/`first_as`) or `@pg.decode_base64`
/// instead.
pub fn decode_bytea(raw : String) -> Bytes raise @cf_sys.CfError {
  let len = raw.length()
  if len >= 2 && raw[0] == '\\' && (raw[1] == 'x' || raw[1] == 'X') {
    let hex_len = len - 2
    if hex_len % 2 != 0 {
      raise @cf_sys.CfError::from_message(
        "Invalid PostgreSQL hex bytea: odd hex length",
      )
    }
    let out : Array[Byte] = Array(capacity=hex_len / 2)
    let mut i = 2
    while i < len {
      match (hex_nibble(raw[i]), hex_nibble(raw[i + 1])) {
        (Some(hi), Some(lo)) => out.push(((hi << 4) | lo).to_byte())
        _ =>
          raise @cf_sys.CfError::from_message(
            "Invalid PostgreSQL hex bytea digit",
          )
      }
      i = i + 2
    }
    return Bytes::from_array(out)
  }
  // Legacy PostgreSQL bytea escape format (`\\`, `\ooo`, printable ASCII)
  let out : Array[Byte] = Array(capacity=len)
  let mut i = 0
  while i < len {
    let ch = raw[i]
    if ch == '\\' && i + 1 < len {
      if raw[i + 1] == '\\' {
        out.push(b'\\')
        i = i + 2
      } else if i + 3 < len &&
        raw[i + 1] >= '0' &&
        raw[i + 1] <= '3' &&
        raw[i + 2] >= '0' &&
        raw[i + 2] <= '7' &&
        raw[i + 3] >= '0' &&
        raw[i + 3] <= '7' {
        let v = (raw[i + 1].to_int() - 48) * 64 +
          (raw[i + 2].to_int() - 48) * 8 +
          (raw[i + 3].to_int() - 48)
        out.push(v.to_byte())
        i = i + 4
      } else {
        out.push(ch.to_int().to_byte())
        i = i + 1
      }
    } else {
      out.push(ch.to_int().to_byte())
      i = i + 1
    }
  }
  Bytes::from_array(out)
}

///|
/// Encode a `@cf_sys.SqlValue` into text-format PostgreSQL `Bind` parameter
/// bytes (`None` encodes SQL `NULL` as length `-1`).
fn encode_sql_value(value : @cf_sys.SqlValue) -> Bytes? {
  match value {
    Null => None
    Int(i) => Some(@cf_sys.encode_utf8(i.to_string()))
    Real(d) =>
      if d.is_nan() {
        Some(@cf_sys.encode_utf8("NaN"))
      } else if d.is_inf() {
        Some(
          @cf_sys.encode_utf8(if d < 0.0 { "-Infinity" } else { "Infinity" }),
        )
      } else {
        Some(@cf_sys.encode_utf8(js_double_to_string(d)))
      }
    Text(s) => Some(@cf_sys.encode_utf8(s))
    Blob(b) => Some(@cf_sys.encode_utf8(encode_bytea_hex(b)))
    Bool(b) => Some(@cf_sys.encode_utf8(if b { "true" } else { "false" }))
    Json(j) => Some(@cf_sys.encode_utf8(@cf_sys.stringify_json(j)))
  }
}

///|
/// Decode a single non-null text-format PostgreSQL cell according to its column
/// OID into a `@json.Json` value:
/// - `16` (`BOOL`) -> `Json::boolean`
/// - `21` (`INT2`), `23` (`INT4`) -> `Json::number`
/// - `20` (`INT8`) -> `Json::number` with exact `repr` when within IEEE-754
///   safe integer range (`±(2^53 - 1)`), or `Json::string` outside it
/// - `700` (`FLOAT4`), `701` (`FLOAT8`), `1700` (`NUMERIC`) -> `Json::number`
///   with exact `repr` (or `Json::string` for `NaN`/`Infinity`/`-Infinity`)
/// - `114` (`JSON`), `3802` (`JSONB`) -> parsed `@json.Json`
/// - `17` (`BYTEA`) -> decoded from PostgreSQL hex/escape format and
///   represented as a standard Base64 `Json::string` (decode into `@pg.Bytea`
///   via `rows_as`/`first_as`, or call `decode_base64` — NOT `decode_bytea`)
/// - All other OIDs (`TEXT`, `VARCHAR`, `UUID`, `TIMESTAMP`, `DATE`, etc.) ->
///   `Json::string`
fn decode_pg_value(type_oid : Int32, raw : Bytes) -> @json.Json {
  let text = @cf_sys.decode_utf8_lossy(raw)
  match type_oid {
    OID_BOOL =>
      Json::boolean(
        text == "t" || text == "true" || text == "TRUE" || text == "1",
      )
    OID_INT2 | OID_INT4 =>
      match @cf_sys.parse_int(text) {
        Some(i) => Json::number(i.to_double(), repr=text)
        None => Json::string(text)
      }
    OID_INT8 =>
      match parse_int64_ascii(text) {
        Some(i) =>
          if i >= MIN_SAFE_JS_INT && i <= MAX_SAFE_JS_INT {
            Json::number(i.to_double(), repr=text)
          } else {
            Json::string(text)
          }
        None => Json::string(text)
      }
    OID_FLOAT4 | OID_FLOAT8 | OID_NUMERIC =>
      if text == "NaN" || text == "Infinity" || text == "-Infinity" {
        Json::string(text)
      } else {
        match parse_finite_double(text) {
          Some(d) => Json::number(d, repr=text)
          None => Json::string(text)
        }
      }
    OID_JSON | OID_JSONB =>
      @cf_sys.parse_json(text) catch {
        _ => Json::string(text)
      }
    OID_BYTEA => {
      let decoded = decode_bytea(text) catch { _ => return Json::string(text) }
      Json::string(base64_encode(decoded))
    }
    _ => Json::string(text)
  }
}

///|
/// Parse the affected/returned row count from a PostgreSQL `CommandComplete`
/// tag (e.g. `"SELECT 3"`, `"INSERT 0 1"`, `"UPDATE 5"`, `"DELETE 2"`).
fn parse_command_tag_rows(tag : String) -> Int32 {
  let trimmed = tag.trim()
  let len = trimmed.length()
  if len == 0 {
    return 0
  }
  let mut last_space = -1
  for i = 0; i < len; i = i + 1 {
    if trimmed[i] == ' ' {
      last_space = i
    }
  }
  if last_space < 0 || last_space + 1 >= len {
    return 0
  }
  let suffix = trimmed[last_space + 1:len].to_owned()
  match @cf_sys.parse_int(suffix) {
    Some(n) if n >= 0 => n
    _ => 0
  }
}

///|
/// Project a single row into a column-name -> `@json.Json` map.
fn row_to_object_map(
  columns : Array[PgColumn],
  row : Array[@json.Json],
) -> Map[String, @json.Json] {
  let map : Map[String, @json.Json] = Map([])
  let count = if columns.length() < row.length() {
    columns.length()
  } else {
    row.length()
  }
  for i = 0; i < count; i = i + 1 {
    map[columns[i].name] = row[i]
  }
  map
}

///|
/// Extract the top-level JSON object key from a JSON Pointer path such as
/// `"/big_id"` (unescaping RFC 6901 `~1` and `~0`).
fn extract_top_level_key(pointer : String) -> String? {
  let len = pointer.length()
  if len < 2 || pointer[0] != '/' {
    return None
  }
  let buf = StringBuilder()
  let mut i = 1
  while i < len {
    let ch = pointer[i]
    if ch == '/' {
      return None
    }
    if ch == '~' && i + 1 < len {
      let next = pointer[i + 1]
      if next == '1' {
        buf.write_char('/')
        i = i + 2
        continue
      } else if next == '0' {
        buf.write_char('~')
        i = i + 2
        continue
      }
    }
    buf.write_char(Int32::unsafe_to_char(ch.to_int()))
    i = i + 1
  }
  Some(buf.to_string())
}

///|
const COERCE_TO_STRING : Int32 = 1

///|
const COERCE_TO_NUMBER : Int32 = 2

///|
const COERCE_SKIP_NULL : Int32 = 4

///|
fn is_coercible_oid(oid : Int32) -> Bool {
  oid == OID_INT2 || oid == OID_INT4 || oid == OID_INT8 || oid == OID_NUMERIC
}

///|
fn find_column_index(columns : Array[PgColumn], name : String) -> Int32? {
  for i = columns.length() - 1; i >= 0; i = i - 1 {
    if columns[i].name == name {
      return Some(i)
    }
  }
  None
}

///|
/// Project a single row into a column-name -> `@json.Json` map, applying any
/// cached per-column coercion bitflags learned from earlier rows in the
/// result set (preserving last-column-wins semantics without `Map::remove`).
fn row_to_object_map_with_coercions(
  columns : Array[PgColumn],
  row : Array[@json.Json],
  coercions : Array[Int32],
) -> Map[String, @json.Json] {
  let map : Map[String, @json.Json] = Map([])
  let count = if columns.length() < row.length() {
    columns.length()
  } else {
    row.length()
  }
  let mut has_skip_null = false
  for i = 0; i < count; i = i + 1 {
    if (coercions[i] & COERCE_SKIP_NULL) != 0 && row[i] is Null {
      has_skip_null = true
      break
    }
  }
  for i = 0; i < count; i = i + 1 {
    let col = columns[i]
    if has_skip_null && find_column_index(columns, col.name) != Some(i) {
      continue
    }
    let flags = coercions[i]
    let raw = row[i]
    match raw {
      Null if (flags & COERCE_SKIP_NULL) != 0 => continue
      Number(n, repr~) if (flags & COERCE_TO_STRING) != 0 => {
        let s = repr.unwrap_or(js_double_to_string(n))
        map[col.name] = Json::string(s)
      }
      String(s) if (flags & COERCE_TO_NUMBER) != 0 &&
        col.type_oid == OID_NUMERIC =>
        map[col.name] = match parse_finite_double(s) {
          Some(d) => Json::number(d, repr=s)
          None => raw
        }
      _ => map[col.name] = raw
    }
  }
  map
}

///|
fn[T : @json.FromJson] decode_pg_row(
  columns : Array[PgColumn],
  row : Array[@json.Json],
  coercions : Array[Int32],
) -> T raise @json.JsonDecodeError {
  let mut obj = row_to_object_map_with_coercions(columns, row, coercions)
  let max_retries = columns.length() + 1
  let mut attempt = 0
  while true {
    let res : Result[T, @json.JsonDecodeError] = Ok(
      @json.from_json(Json::object(obj)),
    ) catch {
      err => Err(err)
    }
    match res {
      Ok(val) => return val
      Err(err) => {
        if attempt >= max_retries {
          raise err
        }
        attempt = attempt + 1
        match err {
          @json.JsonDecodeError((path, msg)) => {
            let mut adjusted = false
            match extract_top_level_key(path.to_string()) {
              Some(key) =>
                match find_column_index(columns, key) {
                  Some(col_idx) => {
                    let oid = columns[col_idx].type_oid
                    match obj.get(key) {
                      Some(Null) => {
                        coercions[col_idx] = coercions[col_idx] |
                          COERCE_SKIP_NULL
                        obj = row_to_object_map_with_coercions(
                          columns, row, coercions,
                        )
                        adjusted = true
                      }
                      Some(Number(n, repr~)) if is_coercible_oid(oid) &&
                        (
                          msg.contains("Int64") ||
                          msg.contains("UInt64") ||
                          msg.contains("String") ||
                          msg.contains("string")
                        ) => {
                        let raw = repr.unwrap_or(js_double_to_string(n))
                        obj[key] = Json::string(raw)
                        coercions[col_idx] = coercions[col_idx] |
                          COERCE_TO_STRING
                        adjusted = true
                      }
                      Some(String(raw)) if oid == OID_NUMERIC &&
                        (msg.contains("Double") || msg.contains("number")) =>
                        match parse_finite_double(raw) {
                          Some(d) => {
                            obj[key] = Json::number(d, repr=raw)
                            coercions[col_idx] = coercions[col_idx] |
                              COERCE_TO_NUMBER
                            adjusted = true
                          }
                          None => ()
                        }
                      _ => ()
                    }
                  }
                  None => ()
                }
              None => ()
            }
            if !adjusted {
              return @cf_sys.decode_sql_row(Json::object(obj))
            }
          }
        }
      }
    }
  }
  // Unreachable; loop always returns or raises.
  @cf_sys.decode_sql_row(Json::object(obj))
}

///|
/// Convert positional result rows into an array of `{ column_name: value }`
/// JSON objects.
pub fn PgResult::to_json_rows(self : PgResult) -> Array[@json.Json] {
  let out : Array[@json.Json] = Array(capacity=self.rows.length())
  for row in self.rows {
    out.push(Json::object(row_to_object_map(self.columns, row)))
  }
  out
}

///|
/// Decode every row in the result into a typed MoonBit value `T`.
///
/// Automatically maps SQL `NULL` columns to `Option[U]::None` and adapts
/// PostgreSQL `INT2` / `INT4` / `INT8` / `NUMERIC` representations to match
/// `Int`, `Int64`, `Double`, or `String` struct fields cleanly. Column
/// coercions learned on the first row are cached so subsequent rows decode in
/// a single pass.
pub fn[T : @json.FromJson] PgResult::rows_as(
  self : PgResult,
) -> Array[T] raise @json.JsonDecodeError {
  let out : Array[T] = Array(capacity=self.rows.length())
  let coercions : Array[Int32] = Array::make(self.columns.length(), 0)
  for row in self.rows {
    out.push(decode_pg_row(self.columns, row, coercions))
  }
  out
}

///|
/// Decode the first row in the result into `Some(T)`, or `None` when the
/// result contains zero rows.
pub fn[T : @json.FromJson] PgResult::first_as(
  self : PgResult,
) -> T? raise @json.JsonDecodeError {
  if self.rows.length() == 0 {
    None
  } else {
    let coercions : Array[Int32] = Array::make(self.columns.length(), 0)
    Some(decode_pg_row(self.columns, self.rows[0], coercions))
  }
}
