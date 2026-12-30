///|
/// Read a JSON value from KV and decode it into a typed MoonBit value.
pub async fn[T : @json.FromJson] KVNamespace::get_as(
  self : KVNamespace,
  key : String,
) -> T? raise Error {
  match self.get_json(key) {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
/// Encode a typed MoonBit value as JSON and store it in KV.
pub async fn[T : @json.ToJson] KVNamespace::put_value(
  self : KVNamespace,
  key : String,
  value : T,
  options? : KVNamespacePutOptions,
) -> Unit raise CfError {
  let encoded : Json = ToJson::to_json(value)
  self.put_text(key, encoded.stringify(), options?)
}

///|
/// Read raw `Bytes` (stored as an `ArrayBuffer`) from KV.
pub async fn KVNamespace::get_bytes(
  self : KVNamespace,
  key : String,
) -> Bytes? raise CfError {
  match self.get_array_buffer(key) {
    Some(v) => Some(js_as_bytes(v))
    None => None
  }
}

///|
/// Store raw `Bytes` in KV as a `Uint8Array`.
pub async fn KVNamespace::put_bytes(
  self : KVNamespace,
  key : String,
  value : Bytes,
  options? : KVNamespacePutOptions,
) -> Unit raise CfError {
  self.put_js(key, js_from_bytes(value), options?)
}

///|
/// A dynamically typed SQLite cell or bind parameter value shared by
/// `D1PreparedStatement::bind_typed` and Durable Object `SqlStorage::exec_raw`,
/// mapping 1-to-1 to SQLite's five storage classes (`NULL`, `INTEGER`, `REAL`,
/// `TEXT`, `BLOB`).
#derive(Eq, Debug)
pub(all) enum SqlValue {
  Null
  Int(Int64)
  Real(Double)
  Text(String)
  Blob(Bytes)
}

///|
/// Construct a `SqlValue::Int` from a 32-bit `Int`.
pub fn SqlValue::from_int(value : Int) -> SqlValue {
  SqlValue::Int(value.to_int64())
}

///|
/// Construct a SQLite integer (`1L` / `0L`) `SqlValue` from a `Bool`.
pub fn SqlValue::from_bool(value : Bool) -> SqlValue {
  SqlValue::Int(if value { 1L } else { 0L })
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
/// values into typed SQL calls:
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
        Some(raw) => {
          let parsed : Int64? = Some(@string.parse_int64(raw, radix=10)) catch {
            _ => None
          }
          match parsed {
            Some(i) => return SqlValue::Int(i)
            None => ()
          }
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
    Array(_) | Object(_) => SqlValue::Text(value.stringify())
  }
}

///|
/// Bind an array of raw `JsValue` parameters (including `Uint8Array` blobs) to
/// a prepared statement without JSON round-tripping.
pub fn D1PreparedStatement::bind_js(
  self : D1PreparedStatement,
  values : Array[JsValue],
) -> D1PreparedStatement raise CfError {
  d1_bind_raw(self, js_array_from_values(values))
}

///|
/// Bind an array of strongly-typed `SqlValue` parameters to a prepared
/// statement, converting `Blob(Bytes)` directly to a native `Uint8Array` so
/// SQLite `BLOB` columns are bound losslessly.
pub fn D1PreparedStatement::bind_typed(
  self : D1PreparedStatement,
  values : Array[SqlValue],
) -> D1PreparedStatement raise CfError {
  let js_vals : Array[JsValue] = []
  for v in values {
    let jv = match v {
      Null => js_null()
      Int(n) => js_from_double(n.to_double())
      Real(d) => js_from_double(d)
      Text(s) => js_from_string(s)
      Blob(b) => js_from_bytes(b)
    }
    js_vals.push(jv)
  }
  self.bind_js(js_vals)
}

///|
/// Bind an array of JSON values to a prepared statement.
pub fn D1PreparedStatement::bind_values(
  self : D1PreparedStatement,
  values : Array[Json],
) -> D1PreparedStatement raise CfError {
  self.bind(Json::array(values))
}

///|
/// Bind a single typed value to a prepared statement.
pub fn[T : @json.ToJson] D1PreparedStatement::bind_one(
  self : D1PreparedStatement,
  value : T,
) -> D1PreparedStatement raise CfError {
  self.bind(Json::array([ToJson::to_json(value)]))
}

///|
/// Send a typed event payload to a Workflow instance.
pub async fn[T : @json.ToJson] WorkflowInstance::send_event_value(
  self : WorkflowInstance,
  type_~ : String,
  payload : T,
) -> Unit raise CfError {
  let encoded : Json = ToJson::to_json(payload)
  self.send_event(
    WorkflowSendEventOptions::new(type_=type_, payload=encoded),
  )
}

///|
/// Fetch the first row of a query and decode it into a typed value.
pub async fn[T : @json.FromJson] D1PreparedStatement::first_as(
  self : D1PreparedStatement,
) -> T? raise Error {
  match self.first() {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
/// Decode every row of a D1 result into a typed value.
pub fn[T : @json.FromJson] D1Result::rows_as(
  self : D1Result,
) -> Array[T] raise @json.JsonDecodeError {
  let out : Array[T] = []
  for row in self.results {
    let item : T = @json.from_json(row)
    out.push(item)
  }
  out
}

///|
/// Store a UTF-8 string in R2.
pub async fn R2Bucket::put_text(
  self : R2Bucket,
  key : String,
  value : String,
  options? : R2PutOptions,
) -> R2Object raise CfError {
  self.put(key, js_from_string(value), options?)
}

///|
/// Store raw `Bytes` in R2.
pub async fn R2Bucket::put_bytes(
  self : R2Bucket,
  key : String,
  value : Bytes,
  options? : R2PutOptions,
) -> R2Object raise CfError {
  self.put(key, js_from_bytes(value), options?)
}

///|
/// Read an R2 object as text, returning `None` when the key does not exist.
pub async fn R2Bucket::get_text(
  self : R2Bucket,
  key : String,
) -> String? raise CfError {
  match self.get(key) {
    Some(body) => Some(body.text())
    None => None
  }
}

///|
/// Read an R2 object as raw `Bytes`, returning `None` when the key does not exist.
pub async fn R2Bucket::get_bytes(
  self : R2Bucket,
  key : String,
) -> Bytes? raise CfError {
  match self.get(key) {
    Some(body) => Some(body.read_bytes())
    None => None
  }
}

///|
/// List objects in an R2 bucket and return the raw JavaScript `R2Objects`
/// result without JSON serialization, preserving binary `checksums.*`
/// (`ArrayBuffer`) fields instead of turning them into `{}`.
pub async fn R2Bucket::list_raw(
  self : R2Bucket,
  options? : R2ListOptions,
) -> JsValue raise CfError {
  let opts_js = match options {
    Some(v) => v.to_js_value()
    None => js_undefined()
  }
  r2_bucket_list_raw(self, opts_js)
}

///|
/// Read an `R2ObjectBody` as raw `Bytes`.
pub async fn R2ObjectBody::read_bytes(
  self : R2ObjectBody,
) -> Bytes raise CfError {
  js_as_bytes(self.bytes())
}

///|
/// Send a raw `JsValue` message (such as a `Uint8Array`, `ArrayBuffer`, or
/// structured-cloneable value) to a queue without JSON round-tripping.
pub async fn Queue::send_js(
  self : Queue,
  message : JsValue,
  options? : QueueSendOptions,
) -> Json raise CfError {
  let opts_js = match options {
    Some(v) => v.to_js_value()
    None => js_undefined()
  }
  let raw = queue_send_raw(self, message, opts_js)
  js_to_json(raw)
}

///|
/// Send raw `Bytes` to a queue as a `Uint8Array`, defaulting
/// `options.content_type` to `QueueContentType::Bytes` unless explicitly set.
pub async fn Queue::send_bytes(
  self : Queue,
  body : Bytes,
  options? : QueueSendOptions,
) -> Json raise CfError {
  let effective_options = match options {
    Some(opts) =>
      match opts.content_type {
        Some(_) => opts
        None =>
          {
            content_type: Some(QueueContentType::Bytes),
            delay_seconds: opts.delay_seconds,
          }
      }
    None => QueueSendOptions::new(content_type=QueueContentType::Bytes)
  }
  self.send_js(js_from_bytes(body), options=effective_options)
}

///|
/// Encode a typed value as JSON and send it to a queue.
pub async fn[T : @json.ToJson] Queue::send_value(
  self : Queue,
  value : T,
  options? : QueueSendOptions,
) -> Unit raise CfError {
  let encoded : Json = ToJson::to_json(value)
  let _ = self.send(encoded, options?)
  ()
}

///|
/// Run a Workers AI model and return the raw JavaScript `JsValue` without JSON
/// conversion, preserving binary (`Uint8Array` / `ArrayBuffer`) and streaming
/// (`ReadableStream`) outputs.
pub async fn Ai::run_raw(
  self : Ai,
  model : String,
  inputs? : Json,
  options? : Json,
) -> JsValue raise CfError {
  ai_run_raw(self, model, json_opt_to_js(inputs), json_opt_to_js(options))
}

///|
/// Run a Workers AI model and return its binary output as `Bytes`.
///
/// Accepts `Uint8Array`, `ArrayBuffer`, any `ArrayBufferView`, a
/// `ReadableStream`, or a `Response` (e.g. `returnRawResponse: true`). Raises
/// `CfError` if the model returns a non-binary value.
pub async fn Ai::run_bytes(
  self : Ai,
  model : String,
  inputs? : Json,
  options? : Json,
) -> Bytes raise CfError {
  let raw = self.run_raw(model, inputs?, options?)
  let direct : Bytes? = Some(js_as_bytes(raw)) catch { _ => None }
  match direct {
    Some(bytes) => bytes
    None =>
      if !js_is_nullish(js_object_get(raw, "getReader")) {
        let resp = Response::new(body=raw)
        js_as_bytes(resp.array_buffer())
      } else if !js_is_nullish(js_object_get(raw, "arrayBuffer")) {
        let resp = Response::from_js_value(raw)
        js_as_bytes(resp.array_buffer())
      } else {
        raise CfError(
          "[cf_sys] Ai::run_bytes received non-binary value (expected Uint8Array, ArrayBuffer, ArrayBufferView, ReadableStream, or Response)",
        )
      }
  }
}

///|
/// Rate limit a key and return whether the request is allowed.
pub async fn RateLimit::is_allowed(
  self : RateLimit,
  key : String,
) -> Bool raise CfError {
  let outcome = self.limit(RateLimitOptions::new(key=key))
  outcome.success
}

///|
/// Match a URL string against the cache.
pub async fn Cache::match_url(
  self : Cache,
  url : String,
  options? : CacheQueryOptions,
) -> Response? raise CfError {
  let req = Request::new(url)
  self.match_(req.as_js_value(), options?)
}

///|
/// Put a response into the cache under a URL string.
pub async fn Cache::put_url(
  self : Cache,
  url : String,
  response : Response,
) -> Unit raise CfError {
  let req = Request::new(url)
  self.put(req.as_js_value(), response)
}

///|
/// Delete a URL string from the cache.
pub async fn Cache::delete_url(
  self : Cache,
  url : String,
  options? : CacheQueryOptions,
) -> Bool raise CfError {
  let req = Request::new(url)
  self.delete(req.as_js_value(), options?)
}

///|
/// Read a request body as raw `Bytes`.
pub async fn Request::read_bytes(self : Request) -> Bytes raise CfError {
  js_as_bytes(self.bytes())
}

///|
/// Read a response body as raw `Bytes`.
pub async fn Response::read_bytes(self : Response) -> Bytes raise CfError {
  js_as_bytes(self.bytes())
}

///|
/// Send an HTTP request via a `Fetcher` binding (`ASSETS`, mTLS, VPC service/network, or Service binding) using a URL string.
pub async fn Fetcher::fetch_url(
  self : Fetcher,
  url : String,
  init? : RequestInit,
) -> Response raise CfError {
  let req = Request::new(url, init?)
  Response::from_js_value(self.fetch(req.as_js_value()))
}

///|
/// Convenience query helper for `AiSearchInstance::search` using a plain query string.
pub async fn AiSearchInstance::search_query(
  self : AiSearchInstance,
  query : String,
) -> Json raise CfError {
  self.search({ "query": query })
}

///|
/// Convenience SQL helper for `AnalyticsSQLBinding::query` using a query string and optional params JSON.
pub async fn AnalyticsSQLBinding::query_sql(
  self : AnalyticsSQLBinding,
  query : String,
  params? : Json,
) -> AnalyticsSQLResult raise CfError {
  self.query(AnalyticsSQLQuery::new(query~, params?))
}

///|
/// Run an AWS SDK v3 signed request through `AwsCredentialBinding::handle` and unwrap the `response` object.
pub async fn AwsCredentialBinding::handle_response(
  self : AwsCredentialBinding,
  request : AwsCredentialBindingRequest,
) -> AwsCredentialBindingResponse raise CfError {
  let raw = self.handle(request)
  let resp = js_object_get(raw, "response")
  if js_is_nullish(resp) {
    raise CfError("AwsCredentialBinding::handle returned no response property")
  }
  AwsCredentialBindingResponse::from_js_value(resp)
}
