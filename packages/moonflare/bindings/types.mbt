///|
/// Compile-time configuration handle passed to `DurableObject::configure`.
///
/// Declare retryable RPC and lifecycle hooks using compiler-checked references:
/// ```moonbit nocheck
/// pub impl @bindings.DurableObject for Counter with configure(cfg) {
///   cfg.retryable(Counter::get_count)
///   cfg.retryable((Counter::get_stats, Counter::read_item))
///   cfg.retryable_fetch()
/// }
/// ```
/// `moonflare/vite` parses `configure` statically to emit
/// `import { retryable } from "cloudflare:durable-objects"` without shipping
/// runtime metadata arrays.
pub struct DurableObjectConfig {
  priv _private : Unit
}

///|
/// Create a `DurableObjectConfig` handle (typically passed by the runtime or
/// unit tests to `DurableObject::configure`).
pub fn DurableObjectConfig::new() -> DurableObjectConfig {
  { _private: () }
}

///|
/// Mark a Durable Object RPC method (or tuple of methods) as safe for
/// automatic retry via `cloudflare:durable-objects`.
pub fn[F] DurableObjectConfig::retryable(
  self : DurableObjectConfig,
  _method : F,
) -> Unit {
  ignore(self)
}

///|
/// Mark the Durable Object `fetch` lifecycle hook as safe for automatic retry
/// via `cloudflare:durable-objects`.
pub fn DurableObjectConfig::retryable_fetch(
  self : DurableObjectConfig,
) -> Unit {
  ignore(self)
}

///|
/// Mark the Durable Object `alarm` lifecycle hook as safe for automatic retry
/// via `cloudflare:durable-objects`.
pub fn DurableObjectConfig::retryable_alarm(
  self : DurableObjectConfig,
) -> Unit {
  ignore(self)
}

///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare Durable
/// Object via `moonflare/vite` (either directly in `worker.mbt` or re-exported
/// with `pub using @pkg { type MyDo }`).
///
/// `fetch`, `alarm`, `configure`, and the WebSocket Hibernation hooks have
/// default implementations; override only what you need, and define any Workers
/// RPC methods as normal `pub [async] fn MyDo::...`.
pub(open) trait DurableObject {
  async fn init(DurableObjectContext, @runtime.Env) -> Self raise Error
  async fn fetch(Self, @http.Request) -> @http.Response raise Error = _
  async fn alarm(Self) -> Unit raise Error = _
  async fn web_socket_message(Self, WebSocket, WebSocketMessage) -> Unit raise Error = _
  async fn web_socket_close(Self, WebSocket, Int32, String, Bool) -> Unit raise Error = _
  async fn web_socket_error(Self, WebSocket, String) -> Unit raise Error = _
  fn configure(DurableObjectConfig) -> Unit = _
}

///|
impl DurableObject with fn fetch(_self, _req) {
  @http.Response::text("Durable Object does not implement fetch()", status=501)
}

///|
impl DurableObject with fn alarm(_self) {
  ()
}

///|
impl DurableObject with fn web_socket_message(_self, _ws, _msg) {
  ()
}

///|
impl DurableObject with fn web_socket_close(_self, ws, code, reason, _was_clean) {
  // Acknowledge close frames per Cloudflare Hibernation best practices.
  // Reserved status codes (1004, 1005, 1006, 1015) cannot be sent back in close().
  if code == 1004 ||
    code == 1005 ||
    code == 1006 ||
    code == 1015 ||
    code < 1000 ||
    code >= 5000 {
    ws.close(code=1000, reason="") catch {
      _ => ()
    }
  } else {
    ws.close(code~, reason~) catch {
      _ => ws.close(code=1000, reason="") catch { _ => () }
    }
  }
}

///|
impl DurableObject with fn web_socket_error(_self, _ws, _error) {
  ()
}

///|
impl DurableObject with fn configure(_cfg) {
  ()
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
pub using @cf_sys {type SqlValue, type SqlQuery, trait ToSqlValue}

///|
pub(all) struct SqlStorageRawResult {
  rows : Array[Array[SqlValue]]
  column_names : Array[String]
  rows_read : Int64
  rows_written : Int64
}

///|
pub fn SqlStorageRawResult::one(self : SqlStorageRawResult) -> Array[SqlValue]? {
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
/// Decode every row of a SQL result into a typed value (handling SQLite `NULL`
/// columns identically to D1 via `@cf_sys.decode_sql_row`).
pub fn[T : FromJson] SqlStorageResult::rows_as(
  self : SqlStorageResult,
) -> Array[T] raise @json.JsonDecodeError {
  let out : Array[T] = Array(capacity=self.rows.length())
  for row in self.rows {
    let item : T = @cf_sys.decode_sql_row(row)
    out.push(item)
  }
  out
}

///|
/// Decode the first row of a SQL result into a typed value, if present
/// (handling SQLite `NULL` columns identically to D1 via `@cf_sys.decode_sql_row`).
pub fn[T : FromJson] SqlStorageResult::one_as(
  self : SqlStorageResult,
) -> T? raise @json.JsonDecodeError {
  match self.one() {
    Some(row) => {
      let item : T = @cf_sys.decode_sql_row(row)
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
) -> Unit raise @cf_sys.CfError {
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
) -> Unit raise @cf_sys.CfError {
  let encoded : Json = ToJson::to_json(value)
  self.put(key, encoded)
}

///|
pub(all) struct QueueMessage {
  id : String
  timestamp_ms : Int64
  attempts : Int32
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
) -> StructuredValue raise @cf_sys.CfError {
  StructuredValue::from_js_value(self.raw_body)
}

///|
/// Batch of messages delivered to an `on_queue` consumer.
///
/// Calls to `ack`, `retry`, `ack_all`, and `retry_all` invoke the underlying
/// Cloudflare Queues JS methods immediately in the exact order called,
/// preserving workerd's precedence rules (e.g. `batch.retry(bad); batch.ack_all()`
/// retries `bad` and acknowledges the remaining messages).
pub(all) struct MessageBatch {
  queue_name : String
  messages : Array[QueueMessage]
  priv raw_batch : @cf_sys.JsValue
}

///|
fn MessageBatch::new(
  queue_name : String,
  messages : Array[QueueMessage],
  raw_batch : @cf_sys.JsValue,
) -> MessageBatch {
  { queue_name, messages, raw_batch }
}

///|
pub fn MessageBatch::ack(self : MessageBatch, id : String) -> Unit {
  js_queue_ack_id(self.raw_batch, id)
}

///|
pub fn MessageBatch::retry(
  self : MessageBatch,
  id : String,
  delay_seconds? : Int32,
) -> Unit {
  let delay_arg = match delay_seconds {
    Some(d) => @cf_sys.js_from_int(d)
    None => @cf_sys.js_undefined()
  }
  js_queue_retry_id(self.raw_batch, id, delay_arg)
}

///|
pub fn MessageBatch::ack_all(self : MessageBatch) -> Unit {
  js_queue_ack_all(self.raw_batch)
}

///|
pub fn MessageBatch::retry_all(self : MessageBatch) -> Unit {
  js_queue_retry_all(self.raw_batch)
}

///|
pub(all) struct ScheduledEvent {
  cron : String
  scheduled_time_ms : Int64
}
