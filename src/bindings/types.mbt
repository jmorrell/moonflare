///|
pub(all) struct KvKeyInfo {
  name : String
  expiration : Int64?
  metadata : Json?
}

///|
pub(all) struct KvListResult {
  keys : Array[KvKeyInfo]
  list_complete : Bool
  cursor : String?
}

///|
pub(all) struct D1Meta {
  changes : Int32
  last_row_id : Int64
  duration : Double
}

///|
pub(all) struct D1Result {
  results : Array[Json]
  success : Bool
  meta : D1Meta
}

///|
pub(all) struct D1ExecResult {
  count : Int32
  duration : Double
}

///|
pub(all) struct R2ObjectHead {
  key : String
  size : Int32
  etag : String
  http_metadata : Map[String, String]
  custom_metadata : Map[String, String]
}

///|
pub(all) struct R2Object {
  head : R2ObjectHead
  body : Bytes
}

///|
pub fn R2Object::text(self : R2Object) -> String {
  @runtime.decode_utf8_lossy(self.body)
}

///|
pub(all) struct R2ListResult {
  objects : Array[R2ObjectHead]
  truncated : Bool
  cursor : String?
  delimited_prefixes : Array[String]
}

///|
pub(all) struct FetchResponse {
  status : Int32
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
pub(all) struct DurableObjectResponse {
  status : Int32
  headers : Array[(String, String)]
  body : Bytes
}

///|
/// Convert an `@http.Response` into a `DurableObjectResponse`.
pub fn DurableObjectResponse::from_http(
  resp : @http.Response,
) -> DurableObjectResponse {
  let ev = resp.to_event_result()
  let parsed = @runtime.parse_json(ev.meta) catch { _ => Json::null() }
  let headers : Array[(String, String)] = []
  let mut ws_token : String? = None
  match parsed {
    Object(obj) => {
      match obj.get("headers") {
        Some(Array(entries)) =>
          for entry in entries {
            match entry {
              Array(pair) =>
                if pair.length() >= 2 {
                  match (pair[0], pair[1]) {
                    (String(k), String(v)) => headers.push((k, v))
                    _ => ()
                  }
                }
              _ => ()
            }
          }
        _ => ()
      }
      match obj.get("webSocketHandle") {
        Some(Number(n, ..)) => {
          let h = n.to_int()
          if h != 0 {
            ws_token = Some(h.to_string())
          }
        }
        _ => ()
      }
    }
    _ => ()
  }
  match ws_token {
    Some(t) => headers.push((ws_upgrade_header_name(), t))
    None => ()
  }
  { status: resp.status, headers, body: resp.body_bytes() }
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
    Int32,
    String,
    Bool,
  ) -> Unit raise Error = _
  async web_socket_error(Self, WebSocket, String) -> Unit raise Error = _
}

///|
impl DurableObject with fetch(_self, _req) {
  {
    status: 501,
    headers: [("content-type", "text/plain; charset=utf-8")],
    body: @runtime.encode_utf8("Durable Object does not implement fetch()"),
  }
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
impl DurableObject with web_socket_close(_self, _ws, _code, _reason, _was_clean) {
  ()
}

///|
impl DurableObject with web_socket_error(_self, _ws, _error) {
  ()
}

///|
pub(all) struct SqlStorageResult {
  rows : Array[Json]
  column_names : Array[String]
  rows_read : Int32
  rows_written : Int32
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
/// Decode every row of a SQL result into a typed value.
pub fn[T : FromJson] SqlStorageResult::rows_as(
  self : SqlStorageResult,
) -> Array[T] raise Error {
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
) -> T? raise Error {
  match self.one() {
    Some(row) => {
      let item : T = @json.from_json(row)
      Some(item)
    }
    None => None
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
) -> Unit raise Error {
  let encoded : Json = ToJson::to_json(value)
  self.put(key, encoded)
}

///|
pub(all) struct QueueMessage {
  id : String
  timestamp_ms : Int64
  attempts : Int32
  body : Json
}

///|
pub(all) struct MessageBatch {
  queue_name : String
  messages : Array[QueueMessage]
  priv mut ack_all_flag : Bool
  priv mut retry_all_flag : Bool
  priv acks : Array[String]
  priv retries : Array[(String, Int32?)]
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
  delay_seconds? : Int32,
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
