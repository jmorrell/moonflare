///|
/// Ergonomic MoonBit extension methods built directly on top of the generated
/// `cf_sys` v2 surface. Keeps `packages/cf_sys` zero-dependency (only
/// `moonbitlang/core/{json,string}`).

///|
/// A dynamically typed SQLite cell or bind parameter value mapping 1-to-1 to
/// SQLite's five storage classes (`NULL`, `INTEGER`, `REAL`, `TEXT`, `BLOB`).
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
pub fn SqlValue::from_int(value : Int32) -> SqlValue {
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
/// Read a UTF-8 string value from KV.
pub async fn KVNamespace::get_text(
  self : KVNamespace,
  key : String,
) -> String? raise CfError {
  let raw = self.get(js_from_string(key))
  if js_is_nullish(raw) {
    None
  } else {
    Some(js_as_string(raw))
  }
}

///|
/// Store a UTF-8 string value in KV.
pub async fn KVNamespace::put_text(
  self : KVNamespace,
  key : String,
  value : String,
  options? : KVNamespacePutOptions,
) -> Unit raise CfError {
  self.put(key, js_from_string(value), options?)
}

///|
/// Read a JSON value from KV.
pub async fn KVNamespace::get_json(
  self : KVNamespace,
  key : String,
) -> Json? raise CfError {
  let raw = self.get(js_from_string(key), options=js_from_string("json"))
  if js_is_nullish(raw) {
    None
  } else {
    Some(js_to_json(raw))
  }
}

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
  let raw = self.get(js_from_string(key), options=js_from_string("arrayBuffer"))
  if js_is_nullish(raw) {
    None
  } else {
    Some(js_as_bytes(raw))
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
  self.put(key, js_from_bytes(value), options?)
}

///|
/// Read a UTF-8 string value together with its optional JSON metadata from KV.
pub async fn KVNamespace::get_with_metadata_text(
  self : KVNamespace,
  key : String,
) -> (String?, Json?) raise CfError {
  let raw = self.get_with_metadata(
    js_from_string(key),
    options=js_from_string("text"),
  )
  let raw_val = js_object_get(raw, "value")
  let raw_meta = js_object_get(raw, "metadata")
  let val : String? = if js_is_nullish(raw_val) {
    Option::None
  } else {
    Some(js_as_string(raw_val))
  }
  let meta : Json? = if js_is_nullish(raw_meta) {
    Option::None
  } else {
    Some(js_to_json(raw_meta))
  }
  (val, meta)
}

///|
/// Read a JSON value together with its optional JSON metadata from KV.
pub async fn KVNamespace::get_with_metadata_json(
  self : KVNamespace,
  key : String,
) -> (Json?, Json?) raise CfError {
  let raw = self.get_with_metadata(
    js_from_string(key),
    options=js_from_string("json"),
  )
  let raw_val = js_object_get(raw, "value")
  let raw_meta = js_object_get(raw, "metadata")
  let val : Json? = if js_is_nullish(raw_val) {
    Option::None
  } else {
    Some(js_to_json(raw_val))
  }
  let meta : Json? = if js_is_nullish(raw_meta) {
    Option::None
  } else {
    Some(js_to_json(raw_meta))
  }
  (val, meta)
}

///|
/// Read a typed JSON value and typed JSON metadata from KV.
pub async fn[V : @json.FromJson, M : @json.FromJson] KVNamespace::get_with_metadata_as(
  self : KVNamespace,
  key : String,
) -> (V?, M?) raise Error {
  let (raw_val, raw_meta) = self.get_with_metadata_json(key)
  let val : V? = match raw_val {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
  let meta : M? = match raw_meta {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
  (val, meta)
}

///|
/// Bind strongly-typed `SqlValue` parameters to a D1 prepared statement,
/// passing `Blob(Bytes)` directly as a native `Uint8Array` without JSON
/// round-tripping and validating `Int(Int64)` against the IEEE-754 safe
/// integer range (`±(2^53 - 1)`).
pub fn D1PreparedStatement::bind_typed(
  self : D1PreparedStatement,
  values : Array[SqlValue],
) -> D1PreparedStatement raise CfError {
  let js_vals : Array[JsValue] = Array(capacity=values.length())
  for v in values {
    js_vals.push(sql_value_to_js(v))
  }
  self.bind(js_vals)
}

///|
/// Bind an array of JSON values to a D1 prepared statement.
pub fn D1PreparedStatement::bind_values(
  self : D1PreparedStatement,
  values : Array[Json],
) -> D1PreparedStatement raise CfError {
  let js_vals : Array[JsValue] = Array(capacity=values.length())
  for v in values {
    js_vals.push(json_to_js(v))
  }
  self.bind(js_vals)
}

///|
/// Bind a single typed value to a D1 prepared statement.
pub fn[T : @json.ToJson] D1PreparedStatement::bind_one(
  self : D1PreparedStatement,
  value : T,
) -> D1PreparedStatement raise CfError {
  self.bind_values([ToJson::to_json(value)])
}

///|
/// Fetch the first row of a D1 query and decode it into a typed value.
pub async fn[T : @json.FromJson] D1PreparedStatement::first_as(
  self : D1PreparedStatement,
) -> T? raise Error {
  let raw = self.first()
  if js_is_nullish(raw) {
    None
  } else {
    Some(decode_sql_row(js_to_json(raw)))
  }
}

///|
/// Decode every row of a D1 result into a typed value.
pub fn[T : @json.FromJson] D1Result::rows_as(
  self : D1Result,
) -> Array[T] raise Error {
  let out : Array[T] = Array(capacity=self.results.length())
  for row in self.results {
    let item : T = decode_sql_row(js_to_json(row))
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
) -> R2Object? raise CfError {
  let raw = self.put(
    key,
    js_from_string(value),
    options?=options.map(fn(o) { o.to_js_value() }),
  )
  if js_is_nullish(raw) {
    None
  } else {
    Some(R2Object::from_js_value(raw))
  }
}

///|
/// Store raw `Bytes` in R2 as a `Uint8Array`.
pub async fn R2Bucket::put_bytes(
  self : R2Bucket,
  key : String,
  value : Bytes,
  options? : R2PutOptions,
) -> R2Object? raise CfError {
  let raw = self.put(
    key,
    js_from_bytes(value),
    options?=options.map(fn(o) { o.to_js_value() }),
  )
  if js_is_nullish(raw) {
    None
  } else {
    Some(R2Object::from_js_value(raw))
  }
}

///|
/// Store a `ReadableStream` in R2 without buffering it in memory.
pub async fn R2Bucket::put_stream(
  self : R2Bucket,
  key : String,
  body : ReadableStream,
  options? : R2PutOptions,
) -> R2Object? raise CfError {
  let raw = self.put(
    key,
    body.as_js_value(),
    options?=options.map(fn(o) { o.to_js_value() }),
  )
  if js_is_nullish(raw) {
    None
  } else {
    Some(R2Object::from_js_value(raw))
  }
}

///|
/// Normalize an HTTP ETag string for Cloudflare R2 `R2Conditional`: strips
/// surrounding whitespace, any leading weak indicator (`W/` or `w/`), and a
/// matching pair of outer double quotes (`"..."`), while leaving `"*"` intact.
fn normalize_r2_etag(etag : String) -> String {
  let mut s = etag.trim()
  if s == "*" {
    return "*"
  }
  if s.has_prefix("W/") || s.has_prefix("w/") {
    s = s[2:]
  }
  if s.length() >= 2 && s.has_prefix("\"") && s.has_suffix("\"") {
    s = s[1:s.length() - 1]
  }
  s.to_owned()
}

///|
/// Parse an HTTP `If-None-Match` header into an `R2Conditional` with
/// `etag_does_not_match` normalized for R2 (weak `W/` prefix and outer quotes
/// stripped, `*` preserved).
///
/// Returns `None` if the header is empty/whitespace or contains multiple
/// comma-separated ETags (since `R2Conditional.etagDoesNotMatch` only accepts
/// a single ETag value).
pub fn R2Conditional::from_if_none_match(header : String) -> R2Conditional? {
  let trimmed = header.trim().to_owned()
  if trimmed.length() == 0 {
    return None
  }
  let mut in_quotes = false
  let mut escaped = false
  for i = 0; i < trimmed.length(); i = i + 1 {
    let ch = trimmed[i]
    if escaped {
      escaped = false
    } else if ch == '\\' && in_quotes {
      escaped = true
    } else if ch == '"' {
      in_quotes = !in_quotes
    } else if ch == ',' && !in_quotes {
      return None
    }
  }
  let normalized = normalize_r2_etag(trimmed)
  if normalized.length() == 0 {
    None
  } else {
    Some(R2Conditional::new(etag_does_not_match=normalized))
  }
}

///|
/// Outcome of a conditional R2 `get` (`onlyIf` precondition):
/// - `Found(R2ObjectBody)`: object exists and precondition succeeded
/// - `PreconditionFailed(R2Object)`: object exists (metadata available) but
///   `onlyIf` precondition did not match, so no body stream was returned
/// - `Missing`: key does not exist in the bucket
pub(all) enum R2GetResult {
  Found(R2ObjectBody)
  PreconditionFailed(R2Object)
  Missing
}

///|
/// Fetch an object from R2 with conditional `onlyIf` options, cleanly
/// distinguishing a full `R2ObjectBody`, a metadata-only `R2Object` when the
/// precondition failed, and a missing key.
pub async fn R2Bucket::get_conditional(
  self : R2Bucket,
  key : String,
  options : R2GetOptions,
) -> R2GetResult raise CfError {
  let raw = self.get(key, options=options.to_js_value())
  if js_is_nullish(raw) {
    Missing
  } else if js_is_nullish(js_object_get(raw, "body")) {
    PreconditionFailed(R2Object::from_js_value(raw))
  } else {
    Found(R2ObjectBody::from_js_value(raw))
  }
}

///|
/// Fetch an object body from R2, returning `None` if the key does not exist
/// or if a conditional `onlyIf` precondition failed (no body was returned).
/// Use `R2Bucket::get_conditional` when you need the `R2Object` metadata on
/// precondition failure (e.g. to emit HTTP 304 / 412).
pub async fn R2Bucket::get_object(
  self : R2Bucket,
  key : String,
  options? : R2GetOptions,
) -> R2ObjectBody? raise CfError {
  let raw = self.get(key, options?=options.map(fn(o) { o.to_js_value() }))
  if js_is_nullish(raw) || js_is_nullish(js_object_get(raw, "body")) {
    None
  } else {
    Some(R2ObjectBody::from_js_value(raw))
  }
}

///|
/// Fetch an R2 object's body as UTF-8 text.
pub async fn R2Bucket::get_text(
  self : R2Bucket,
  key : String,
) -> String? raise CfError {
  match self.get_object(key) {
    Some(obj) => Some(obj.text())
    None => None
  }
}

///|
/// Fetch an R2 object's body as raw `Bytes`.
pub async fn R2Bucket::get_bytes(
  self : R2Bucket,
  key : String,
) -> Bytes? raise CfError {
  match self.get_object(key) {
    Some(obj) => Some(obj.bytes())
    None => None
  }
}

///|
/// Fetch an R2 object's body parsed as JSON.
pub async fn R2Bucket::get_json(
  self : R2Bucket,
  key : String,
) -> Json? raise CfError {
  match self.get_object(key) {
    Some(obj) => Some(js_to_json(obj.json()))
    None => None
  }
}

///|
/// Fetch an R2 object's body and decode it into a typed MoonBit value.
pub async fn[T : @json.FromJson] R2Bucket::get_as(
  self : R2Bucket,
  key : String,
) -> T? raise Error {
  match self.get_json(key) {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
/// Serialize a `Json` value and store it in R2.
pub async fn R2Bucket::put_json(
  self : R2Bucket,
  key : String,
  value : Json,
  options? : R2PutOptions,
) -> R2Object? raise CfError {
  self.put_text(key, value.stringify(), options?)
}

///|
/// Encode a typed MoonBit value as JSON and store it in R2.
pub async fn[T : @json.ToJson] R2Bucket::put_value(
  self : R2Bucket,
  key : String,
  value : T,
  options? : R2PutOptions,
) -> R2Object? raise CfError {
  self.put_json(key, ToJson::to_json(value), options?)
}

///|
/// Delete a single key from R2.
pub async fn R2Bucket::delete_key(
  self : R2Bucket,
  key : String,
) -> Unit raise CfError {
  self.delete(js_from_string(key))
}

///|
/// Delete multiple keys from R2 in a single batch call.
pub async fn R2Bucket::delete_keys(
  self : R2Bucket,
  keys : Array[String],
) -> Unit raise CfError {
  self.delete(js_array_from_values(keys.map(fn(k) { js_from_string(k) })))
}

///|
/// Send raw `Bytes` to a Cloudflare Queue as a native `Uint8Array` (defaulting
/// `content_type` to `QueueContentType::Bytes` unless explicitly overridden).
pub async fn Queue::send_bytes(
  self : Queue,
  body : Bytes,
  options? : QueueSendOptions,
) -> QueueSendResponse raise CfError {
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
  self.send(js_from_bytes(body), options=effective_options)
}

///|
/// Encode a typed value as JSON and send it to a queue.
pub async fn[T : @json.ToJson] Queue::send_value(
  self : Queue,
  value : T,
  options? : QueueSendOptions,
) -> QueueSendResponse raise CfError {
  let encoded : Json = ToJson::to_json(value)
  self.send(json_to_js(encoded), options?)
}

///|
/// Send a UTF-8 text message to a Cloudflare Queue (defaulting `content_type`
/// to `QueueContentType::Text` unless explicitly overridden).
pub async fn Queue::send_text(
  self : Queue,
  body : String,
  options? : QueueSendOptions,
) -> QueueSendResponse raise CfError {
  let effective_options = match options {
    Some(opts) =>
      match opts.content_type {
        Some(_) => opts
        None =>
          {
            content_type: Some(QueueContentType::Text),
            delay_seconds: opts.delay_seconds,
          }
      }
    None => QueueSendOptions::new(content_type=QueueContentType::Text)
  }
  self.send(js_from_string(body), options=effective_options)
}

///|
/// Send a `Json` value to a Cloudflare Queue.
pub async fn Queue::send_json(
  self : Queue,
  body : Json,
  options? : QueueSendOptions,
) -> QueueSendResponse raise CfError {
  self.send(json_to_js(body), options?)
}

///|
/// Encode an array of typed values as JSON and send them in a single queue batch.
pub async fn[T : @json.ToJson] Queue::send_batch_values(
  self : Queue,
  bodies : Array[T],
  options? : QueueSendBatchOptions,
) -> QueueSendBatchResponse raise CfError {
  let arr = js_array_new()
  for body in bodies {
    let entry = js_object_new()
    js_object_set(entry, "body", json_to_js(ToJson::to_json(body)))
    js_array_push(arr, entry)
  }
  self.send_batch(arr, options?)
}

///|
/// Construct a `VectorizeVector` record with optional `namespace_` and `metadata`.
pub fn VectorizeVector::new(
  id~ : String,
  values~ : Array[Double],
  namespace_? : String,
  metadata? : &JsInput,
) -> VectorizeVector {
  {
    id,
    values,
    namespace_,
    metadata: match metadata {
      Some(m) => Some(m.to_js_input())
      None => None
    },
  }
}

///|
/// Query a Vectorize index with a float vector and optional query options.
pub async fn Vectorize::query_vector(
  self : Vectorize,
  vector : Array[Double],
  options? : VectorizeQueryOptions,
) -> VectorizeMatches raise CfError {
  self.query(vector, options?)
}

///|
/// Upsert a batch of typed `VectorizeVector` records into a Vectorize index.
pub async fn Vectorize::upsert_vectors(
  self : Vectorize,
  vectors : Array[VectorizeVector],
) -> VectorizeAsyncMutation raise CfError {
  self.upsert(vectors)
}

///|
/// Insert a batch of typed `VectorizeVector` records into a Vectorize index.
pub async fn Vectorize::insert_vectors(
  self : Vectorize,
  vectors : Array[VectorizeVector],
) -> VectorizeAsyncMutation raise CfError {
  self.insert(vectors)
}

///|
/// Run a Workers AI model with optional JSON inputs/options and decode the
/// response as `Json`.
pub async fn Ai::run_json(
  self : Ai,
  model : String,
  inputs? : Json,
  options? : Json,
) -> Json raise CfError {
  let js_inputs = match inputs {
    Some(j) => json_to_js(j)
    None => js_undefined()
  }
  let js_options : JsValue? = match options {
    Some(j) => Some(json_to_js(j))
    None => None
  }
  let raw = self.run(js_from_string(model), js_inputs, options?=js_options)
  js_to_json(raw)
}

///|
/// Run a Workers AI model and decode its JSON output into a typed MoonBit value.
pub async fn[T : @json.FromJson] Ai::run_as(
  self : Ai,
  model : String,
  inputs? : Json,
  options? : Json,
) -> T raise Error {
  @json.from_json(self.run_json(model, inputs?, options?))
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
  let js_inputs = match inputs {
    Some(j) => json_to_js(j)
    None => js_undefined()
  }
  let js_options : JsValue? = match options {
    Some(j) => Some(json_to_js(j))
    None => None
  }
  let raw = self.run(js_from_string(model), js_inputs, options?=js_options)
  let direct : Bytes? = Some(js_as_bytes(raw)) catch { _ => None }
  match direct {
    Some(bytes) => bytes
    None =>
      if !js_is_nullish(js_object_get(raw, "getReader")) {
        let resp = Response::new(body=raw)
        resp.array_buffer()
      } else if !js_is_nullish(js_object_get(raw, "arrayBuffer")) {
        let resp = Response::from_js_value(raw)
        resp.array_buffer()
      } else {
        raise CfError::from_message(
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
  let outcome = self.limit(RateLimitOptions::new(key~))
  outcome.success
}

///|
/// Match a URL string against the cache.
pub async fn Cache::match_url(
  self : Cache,
  url : String,
  options? : CacheQueryOptions,
) -> Response? raise CfError {
  let req = Request::new(js_from_string(url))
  self.match_(req.as_js_value(), options?)
}

///|
/// Put a response into the cache under a URL string.
pub async fn Cache::put_url(
  self : Cache,
  url : String,
  response : Response,
) -> Unit raise CfError {
  let req = Request::new(js_from_string(url))
  self.put(req.as_js_value(), response)
}

///|
/// Delete a URL string from the cache.
pub async fn Cache::delete_url(
  self : Cache,
  url : String,
  options? : CacheQueryOptions,
) -> Bool raise CfError {
  let req = Request::new(js_from_string(url))
  self.delete(req.as_js_value(), options?)
}

///|
/// Send an HTTP request via a `Fetcher` binding using a URL string.
pub async fn Fetcher::fetch_url(
  self : Fetcher,
  url : String,
  init? : RequestInit,
) -> Response raise CfError {
  let req = Request::new(js_from_string(url), init?)
  self.fetch(req.as_js_value())
}

///|
/// Construct a native `Headers` object from any `HeadersInput` (`Headers`,
/// `Array[(String, String)]`, `Map[String, String]`, or raw `JsValue`).
pub fn Headers::from(headers : &HeadersInput) -> Headers raise CfError {
  Headers::new(init=headers.to_js_headers())
}

///|
/// Decode `InstanceStatus.output` as `Json`, if present.
pub fn InstanceStatus::output_json(
  self : InstanceStatus,
) -> Json? raise CfError {
  match self.output {
    Some(v) => Some(js_to_json(v))
    None => None
  }
}

///|
/// Decode `InstanceStatus.output` into a typed MoonBit value, if present.
pub fn[T : @json.FromJson] InstanceStatus::output_as(
  self : InstanceStatus,
) -> T? raise Error {
  match self.output_json() {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
/// Decode `InstanceStatus.error` as `Json`, if present.
pub fn InstanceStatus::error_json(self : InstanceStatus) -> Json? raise CfError {
  match self.error {
    Some(v) => Some(js_to_json(v))
    None => None
  }
}

///|
/// Project `InstanceStatus` into a JSON object `{ status, error?, output? }`.
pub fn InstanceStatus::to_json(self : InstanceStatus) -> Json raise CfError {
  let obj : Map[String, Json] = Map([])
  obj.set("status", Json::string(self.status.to_string()))
  match self.error_json() {
    Some(err) => obj.set("error", err)
    None => ()
  }
  match self.output_json() {
    Some(out) => obj.set("output", out)
    None => ()
  }
  Json::object(obj)
}

///|
/// Create a Workflow instance with a typed `ToJson` params payload.
pub async fn[T : @json.ToJson] Workflow::create_value(
  self : Workflow,
  params : T,
  id? : String,
  location_hint? : WorkflowInstanceLocationHint,
) -> WorkflowInstance raise CfError {
  self.create(
    options=WorkflowInstanceCreateOptions::new(
      id?,
      params=ToJson::to_json(params),
      location_hint?,
    ),
  )
}

///|
/// Send a typed event payload to a Workflow instance.
pub async fn[T : @json.ToJson] WorkflowInstance::send_event_value(
  self : WorkflowInstance,
  type_~ : String,
  payload : T,
) -> Unit raise CfError {
  let obj = js_object_new()
  js_object_set(obj, "type", js_from_string(type_))
  js_object_set(obj, "payload", json_to_js(ToJson::to_json(payload)))
  self.send_event(obj)
}

///|
/// Send an email using any `SendEmailInput` (`EmailMessage` or JSON builder).
pub async fn[V : SendEmailInput] SendEmail::send_email(
  self : SendEmail,
  input : V,
) -> EmailSendResult raise CfError {
  self.send(SendEmailInput::to_js_email_input(input))
}

///|
/// Set a typed span attribute using any `SpanAttrValue`.
pub fn[V : SpanAttrValue] Span::set_attr(
  self : Span,
  key : String,
  value : V,
) -> Unit raise CfError {
  self.set_attribute(key, SpanAttrValue::to_js_attr(value))
}

///|
/// Convenience query helper for `AiSearchInstance::search` using a plain query string.
pub async fn AiSearchInstance::search_query(
  self : AiSearchInstance,
  query : String,
) -> JsValue raise CfError {
  let obj = js_object_new()
  js_object_set(obj, "query", js_from_string(query))
  self.search(obj)
}

///|
/// Convenience SQL helper for `AnalyticsSQLBinding::query` using a query string and optional params JSON.
pub async fn AnalyticsSQLBinding::query_sql(
  self : AnalyticsSQLBinding,
  query : String,
  params? : Json,
) -> AnalyticsSQLResult raise CfError {
  let js_params : JsValue? = match params {
    Some(j) => Some(json_to_js(j))
    None => None
  }
  self.query(AnalyticsSQLQuery::new(query~, params?=js_params))
}

///|
/// Drain the entire `ReadableStream` into a single `Bytes` buffer using V8's
/// native `new Response(stream).arrayBuffer()`.
pub async fn ReadableStream::read_all(
  self : ReadableStream,
) -> Bytes raise CfError {
  let resp = Response::new(body=self.as_js_value())
  resp.array_buffer()
}

///|
/// Acquire a typed `ReadableStreamDefaultReader` (`stream.getReader()`) for
/// chunk-by-chunk reading. Call `release_lock()` when finished reading early.
pub fn ReadableStream::default_reader(
  self : ReadableStream,
) -> ReadableStreamDefaultReader raise CfError {
  ReadableStreamDefaultReader::from_js_value(self.get_reader())
}

///|
/// Read the next chunk from this reader as `Bytes`, returning `None` on EOF
/// (`{ done: true }`).
pub async fn ReadableStreamDefaultReader::read_bytes(
  self : ReadableStreamDefaultReader,
) -> Bytes? raise CfError {
  let res = self.read()
  if js_as_bool(js_object_get(res, "done")) {
    None
  } else {
    let value = js_object_get(res, "value")
    if js_is_nullish(value) {
      Some(b"")
    } else {
      Some(js_as_bytes(value))
    }
  }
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
    raise CfError::from_message(
      "AwsCredentialBinding::handle returned no response property",
    )
  }
  AwsCredentialBindingResponse::from_js_value(resp)
}
