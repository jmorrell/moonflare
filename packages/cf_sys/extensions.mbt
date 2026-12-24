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
/// Read an `R2ObjectBody` as raw `Bytes`.
pub async fn R2ObjectBody::read_bytes(
  self : R2ObjectBody,
) -> Bytes raise CfError {
  js_as_bytes(self.bytes())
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
