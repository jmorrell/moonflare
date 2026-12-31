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
pub using @cf_sys {type SqlValue}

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
  BigInt(BigInt)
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
  raw_body : @cf_sys.JsValue
}

///|
/// Return the raw lossless `@cf_sys.JsValue` body of this queue message.
pub fn QueueMessage::body_js(self : QueueMessage) -> @cf_sys.JsValue {
  self.raw_body
}

///|
/// Decode this queue message body losslessly as a `StructuredValue`.
pub fn QueueMessage::body_structured(
  self : QueueMessage,
) -> StructuredValue raise @runtime.HostError {
  StructuredValue::from_js_value(self.raw_body)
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
