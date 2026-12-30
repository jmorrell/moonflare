///|
pub(all) struct FetchResponse {
  status : Int
  headers : Array[(String, String)]
  body : Bytes
}

///|
pub fn FetchResponse::text(self : FetchResponse) -> String {
  @runtime.decode_utf8_lossy(self.body)
}

///|
pub fn FetchResponse::json(
  self : FetchResponse,
) -> Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
pub fn FetchResponse::ok(self : FetchResponse) -> Bool {
  self.status >= 200 && self.status < 300
}

///|
pub fn FetchResponse::header(self : FetchResponse, name : String) -> String? {
  for pair in self.headers {
    let (k, v) = pair
    if k.equal_ignore_ascii_case(name) {
      return Some(v)
    }
  }
  None
}

///|
pub(all) struct DurableObjectRequest {
  http_method : String
  url : String
  headers : Array[(String, String)]
  body : Bytes
}

///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare Durable
/// Object via `moonflare/vite` (either directly in `worker.mbt` or re-exported
/// with `pub using @pkg { type MyDo }`).
///
/// `fetch`, `alarm`, and the WebSocket Hibernation hooks have default
/// implementations; override only what you need, and define any Workers RPC
/// methods as normal `pub [async] fn MyDo::...`.
pub(open) trait DurableObject {
  async init(DurableObjectContext, @runtime.Env) -> Self raise Error
  async fetch(Self, DurableObjectRequest) -> DurableObjectResponse raise Error = _
  async alarm(Self) -> Unit raise Error = _
  async web_socket_message(
    Self,
    WebSocket,
    WebSocketMessage,
  ) -> Unit raise Error = _
  async web_socket_close(
    Self,
    WebSocket,
    Int,
    String,
    Bool,
  ) -> Unit raise Error = _
  async web_socket_error(Self, WebSocket, String) -> Unit raise Error = _
  retryable_methods(Self) -> Array[String] = _
}

///|
impl DurableObject with fetch(_self, _req) {
  DurableObjectResponse::new(
    @runtime.encode_utf8("Durable Object does not implement fetch()"),
    status=501,
    headers=[("content-type", "text/plain; charset=utf-8")],
  )
}

///|
impl DurableObject with alarm(_self) {
  ()
}

///|
impl DurableObject with web_socket_message(_self, _ws, _msg) {
  ()
}

///|
impl DurableObject with web_socket_close(_self, ws, code, reason, _was_clean) {
  // Acknowledge close frames per Cloudflare Hibernation best practices.
  // Reserved status codes (1004, 1005, 1006, 1015) cannot be sent back in close().
  if code == 1004 ||
    code == 1005 ||
    code == 1006 ||
    code == 1015 ||
    code < 1000 ||
    code >= 5000 {
    ws.close(code=1000, reason="") catch { _ => () }
  } else {
    ws.close(code~, reason~) catch {
      _ => ws.close(code=1000, reason="") catch { _ => () }
    }
  }
}

///|
impl DurableObject with web_socket_error(_self, _ws, _error) {
  ()
}

///|
impl DurableObject with retryable_methods(_self) {
  []
}

///|
pub(all) struct SqlStorageResult {
  rows : Array[Json]
  column_names : Array[String]
  rows_read : Int64
  rows_written : Int64
}

///|
pub fn SqlStorageResult::one(self : SqlStorageResult) -> Json? {
  if self.rows.length() > 0 {
    Some(self.rows[0])
  } else {
    None
  }
}

///|
pub fn SqlStorageResult::to_array(self : SqlStorageResult) -> Array[Json] {
  self.rows
}

///|
/// Parse an exact signed 64-bit decimal integer (supporting the full
/// `Int64` range `[-9223372036854775808, 9223372036854775807]`) without
/// overflowing on `Int64::min_value`.
fn parse_sql_int64(raw : String) -> Int64? {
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
  // Accumulate negatively so Int64::MIN (-9223372036854775808) never overflows.
  let min_div10 : Int64 = -922337203685477580L
  let max_last_digit : Int64 = if neg { 8L } else { 7L }
  let mut acc : Int64 = 0L
  while idx < len {
    let ch = raw[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    let digit = (ch.to_int() - 48).to_int64()
    if acc < min_div10 || (acc == min_div10 && digit > max_last_digit) {
      return None
    }
    acc = acc * 10L - digit
    idx = idx + 1
  }
  if neg {
    Some(acc)
  } else {
    Some(-acc)
  }
}

///|
/// A dynamically typed SQLite cell or bind parameter value for
/// `SqlStorage::exec_raw`, mapping 1-to-1 to SQLite's five storage classes
/// (`NULL`, `INTEGER`, `REAL`, `TEXT`, `BLOB`).
#derive(Eq, Debug)
pub(all) enum SqlValue {
  Null
  Int(Int64)
  Real(Double)
  Text(String)
  Blob(Bytes)
}

///|
/// Return `true` if this SQL value is `SqlValue::Null`.
pub fn SqlValue::is_null(self : SqlValue) -> Bool {
  self is Null
}

///|
/// Extract an `Int64` if this value is `SqlValue::Int`.
pub fn SqlValue::as_int(self : SqlValue) -> Int64? {
  match self {
    Int(i) => Some(i)
    _ => None
  }
}

///|
/// Extract a `Double` if this value is `SqlValue::Real`.
///
/// Preserves strict SQLite storage-class separation: returns `None` for
/// `SqlValue::Int` (use `as_int()` for integer columns). Note that on
/// Cloudflare's JS SQLite bridge (`workerd`), integral `REAL` values such as
/// `3.0` arrive as JS safe-integer numbers and decode as `SqlValue::Int(3L)`.
pub fn SqlValue::as_real(self : SqlValue) -> Double? {
  match self {
    Real(r) => Some(r)
    _ => None
  }
}

///|
/// Extract a `String` if this value is `SqlValue::Text`.
pub fn SqlValue::as_text(self : SqlValue) -> String? {
  match self {
    Text(s) => Some(s)
    _ => None
  }
}

///|
/// Extract raw `Bytes` if this value is `SqlValue::Blob`.
pub fn SqlValue::as_blob(self : SqlValue) -> Bytes? {
  match self {
    Blob(b) => Some(b)
    _ => None
  }
}

///|
/// Project a `SqlValue` into a `Json` value:
/// - `Null` -> `Json::null()`
/// - `Int(i)` -> `Json::number(i.to_double())`
/// - `Real(r)` -> `Json::number(r)`
/// - `Text(s)` -> `Json::string(s)`
/// - `Blob(b)` -> `Json::array` of unsigned byte integers (`0..255`), keeping
///   binary blobs distinct from `Text` strings in JSON output.
pub fn SqlValue::to_json(self : SqlValue) -> Json {
  match self {
    Null => Json::null()
    Int(i) => Json::number(i.to_double())
    Real(r) => Json::number(r)
    Text(s) => Json::string(s)
    Blob(b) => {
      let arr : Array[Json] = Array(capacity=b.length())
      for i = 0; i < b.length(); i = i + 1 {
        arr.push(Json::number(b[i].to_int().to_double()))
      }
      Json::array(arr)
    }
  }
}

///|
/// Convert a `Json` value into a `SqlValue` for migrating JSON parameters or
/// values into `exec_raw`:
/// - `Null` -> `SqlValue::Null`
/// - `True` / `False` -> `SqlValue::Int(1L)` / `SqlValue::Int(0L)`
/// - `Number` -> `SqlValue::Int` when exact `Int64` (via `repr`) or within the
///   IEEE-754 safe-integer range (`±(2^53 - 1)`), otherwise `SqlValue::Real`
/// - `String(s)` -> `SqlValue::Text(s)`
/// - `Array` / `Object` -> `SqlValue::Text` containing serialized JSON
pub fn SqlValue::from_json(value : Json) -> SqlValue {
  match value {
    Null => SqlValue::Null
    True => SqlValue::Int(1L)
    False => SqlValue::Int(0L)
    Number(n, repr~) => {
      match repr {
        Some(raw) =>
          match parse_sql_int64(raw) {
            Some(i) => return SqlValue::Int(i)
            None => ()
          }
        None => ()
      }
      if !n.is_nan() &&
        !n.is_inf() &&
        n.trunc() == n &&
        n >= -9007199254740991.0 &&
        n <= 9007199254740991.0 {
        SqlValue::Int(n.to_int64())
      } else {
        SqlValue::Real(n)
      }
    }
    String(s) => SqlValue::Text(s)
    Array(_) | Object(_) => SqlValue::Text(@runtime.stringify_json(value))
  }
}

///|
pub(all) struct SqlStorageRawResult {
  rows : Array[Array[SqlValue]]
  column_names : Array[String]
  rows_read : Int64
  rows_written : Int64
}

///|
pub fn SqlStorageRawResult::one(
  self : SqlStorageRawResult,
) -> Array[SqlValue]? {
  if self.rows.length() > 0 {
    Some(self.rows[0])
  } else {
    None
  }
}

///|
pub fn SqlStorageRawResult::to_array(
  self : SqlStorageRawResult,
) -> Array[Array[SqlValue]] {
  self.rows
}

///|
/// Convert every positional row into `Array[Json]` via `SqlValue::to_json`.
pub fn SqlStorageRawResult::rows_json(
  self : SqlStorageRawResult,
) -> Array[Array[Json]] {
  let out : Array[Array[Json]] = Array(capacity=self.rows.length())
  for row in self.rows {
    let json_row : Array[Json] = Array(capacity=row.length())
    for cell in row {
      json_row.push(cell.to_json())
    }
    out.push(json_row)
  }
  out
}

///|
/// Decode every row of a SQL result into a typed value.
pub fn[T : FromJson] SqlStorageResult::rows_as(
  self : SqlStorageResult,
) -> Array[T] raise @json.JsonDecodeError {
  let out : Array[T] = []
  for row in self.rows {
    let item : T = @json.from_json(row)
    out.push(item)
  }
  out
}

///|
/// Decode the first row of a SQL result into a typed value, if present.
pub fn[T : FromJson] SqlStorageResult::one_as(
  self : SqlStorageResult,
) -> T? raise @json.JsonDecodeError {
  match self.one() {
    Some(row) => {
      let item : T = @json.from_json(row)
      Some(item)
    }
    None => None
  }
}

///|
/// Lossless representation of V8 Structured Clone values for Durable Object
/// storage (`get_structured` / `put_structured`).
#derive(Eq, Debug)
pub(all) enum StructuredValue {
  Null
  Bool(Bool)
  Int64(Int64)
  Number(Double)
  String(String)
  Bytes(Bytes)
  Date(Int64)
  Array(Array[StructuredValue])
  Object(Map[String, StructuredValue])
  Map(Array[(StructuredValue, StructuredValue)])
  Set(Array[StructuredValue])
}

///|
/// Convert a `Json` value into a `StructuredValue`.
pub fn StructuredValue::from_json(value : Json) -> StructuredValue {
  match value {
    Null => StructuredValue::Null
    True => StructuredValue::Bool(true)
    False => StructuredValue::Bool(false)
    Number(n, ..) => StructuredValue::Number(n)
    String(s) => StructuredValue::String(s)
    Array(arr) => {
      let out : Array[StructuredValue] = Array(capacity=arr.length())
      for item in arr {
        out.push(StructuredValue::from_json(item))
      }
      StructuredValue::Array(out)
    }
    Object(map) => {
      let out : Map[String, StructuredValue] = Map([])
      for k, v in map {
        out.set(k, StructuredValue::from_json(v))
      }
      StructuredValue::Object(out)
    }
  }
}

///|
/// Read and decode a typed JSON value from Durable Object storage.
pub async fn[T : FromJson] DurableObjectStorage::get_as(
  self : DurableObjectStorage,
  key : String,
) -> T? raise Error {
  match self.get(key) {
    Some(j) => {
      let item : T = @json.from_json(j)
      Some(item)
    }
    None => None
  }
}

///|
/// Encode a typed value as JSON and store it in Durable Object storage.
pub async fn[T : ToJson] DurableObjectStorage::put_value(
  self : DurableObjectStorage,
  key : String,
  value : T,
) -> Unit raise @runtime.HostError {
  let encoded : Json = ToJson::to_json(value)
  self.put(key, encoded)
}

///|
/// Synchronously read and decode a typed JSON value from SQLite DO `storage.kv`.
pub fn[T : FromJson] SyncKvStorage::get_as(
  self : SyncKvStorage,
  key : String,
) -> T? raise Error {
  match self.get(key) {
    Some(j) => {
      let item : T = @json.from_json(j)
      Some(item)
    }
    None => None
  }
}

///|
/// Synchronously encode a typed value as JSON and store it in SQLite DO `storage.kv`.
pub fn[T : ToJson] SyncKvStorage::put_value(
  self : SyncKvStorage,
  key : String,
  value : T,
) -> Unit raise @runtime.HostError {
  let encoded : Json = ToJson::to_json(value)
  self.put(key, encoded)
}

///|
pub(all) struct QueueMessage {
  id : String
  timestamp_ms : Int64
  attempts : Int
  body : Json
  body_bytes : Bytes?
}

///|
/// Batch of messages delivered to an `on_queue` consumer.
///
/// After the handler completes, recorded batch-level (`ack_all`, `retry_all`)
/// and per-message (`ack`, `retry`) actions are executed sequentially in
/// identical order on both JS and WasmGC: `ack_all`, `retry_all`, per-message
/// `ack`s, then per-message `retry`s (so per-message calls are never silently
/// dropped when combined with `ack_all` or `retry_all`).
pub(all) struct MessageBatch {
  queue_name : String
  messages : Array[QueueMessage]
  priv mut ack_all_flag : Bool
  priv mut retry_all_flag : Bool
  priv acks : Array[String]
  priv retries : Array[(String, Int?)]
}

///|
fn MessageBatch::new(
  queue_name : String,
  messages : Array[QueueMessage],
) -> MessageBatch {
  {
    queue_name,
    messages,
    ack_all_flag: false,
    retry_all_flag: false,
    acks: [],
    retries: [],
  }
}

///|
pub fn MessageBatch::ack(self : MessageBatch, id : String) -> Unit {
  self.acks.push(id)
}

///|
pub fn MessageBatch::retry(
  self : MessageBatch,
  id : String,
  delay_seconds? : Int,
) -> Unit {
  self.retries.push((id, delay_seconds))
}

///|
pub fn MessageBatch::ack_all(self : MessageBatch) -> Unit {
  self.ack_all_flag = true
}

///|
pub fn MessageBatch::retry_all(self : MessageBatch) -> Unit {
  self.retry_all_flag = true
}

///|
pub(all) struct ScheduledEvent {
  cron : String
  scheduled_time_ms : Int64
}
