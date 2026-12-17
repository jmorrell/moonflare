///|
priv struct R2Stored {
  body : Bytes
  http_metadata : Map[String, String]
  custom_metadata : Map[String, String]
}

///|
/// In-memory, target-agnostic test environment for MoonFlare Workers.
pub struct TestEnv {
  priv vars : Map[String, String]
  priv kv_stores : Map[String, Map[String, Bytes]]
  priv r2_stores : Map[String, Map[String, R2Stored]]
  priv queue_sent : Map[String, Array[Json]]
  priv do_storage : Map[String, Map[String, Json]]
  priv do_alarms : Map[String, Int64]
  priv mut fetch_mock : (
    (String, String, Array[(String, String)], Bytes) -> (Int32, Array[(String, String)], Bytes)
  )?
  priv d1_mocks : Map[String, (String, Array[Json]) -> Array[Json]]
  priv cache_entries : Map[
    String,
    Map[String, (Int32, Array[(String, String)], Bytes)],
  ]
  priv mut sql_handler : ((String, Array[Json]) -> Array[Json])?
  priv sql_rows : Array[(String, Array[Json])]
}

///|
pub fn TestEnv::new() -> TestEnv {
  {
    vars: Map([]),
    kv_stores: Map([]),
    r2_stores: Map([]),
    queue_sent: Map([]),
    do_storage: Map([]),
    do_alarms: Map([]),
    fetch_mock: None,
    d1_mocks: Map([]),
    cache_entries: Map([]),
    sql_handler: None,
    sql_rows: [],
  }
}

///|
pub fn TestEnv::with_var(self : TestEnv, key : String, value : String) -> TestEnv {
  self.vars.set(key, value)
  self
}

///|
pub fn TestEnv::with_kv(self : TestEnv, binding : String) -> TestEnv {
  if !self.kv_stores.contains(binding) {
    self.kv_stores.set(binding, Map([]))
  }
  self
}

///|
pub fn TestEnv::kv_put(
  self : TestEnv,
  binding : String,
  key : String,
  value : String,
) -> Unit {
  let _ = self.with_kv(binding)
  match self.kv_stores.get(binding) {
    Some(store) => store.set(key, @runtime.encode_utf8(value))
    None => ()
  }
}

///|
pub fn TestEnv::kv_get(
  self : TestEnv,
  binding : String,
  key : String,
) -> String? {
  match self.kv_stores.get(binding) {
    Some(store) =>
      match store.get(key) {
        Some(bytes) => Some(@runtime.decode_utf8_lossy(bytes))
        None => None
      }
    None => None
  }
}

///|
pub fn TestEnv::with_r2(self : TestEnv, binding : String) -> TestEnv {
  if !self.r2_stores.contains(binding) {
    self.r2_stores.set(binding, Map([]))
  }
  self
}

///|
pub fn TestEnv::r2_put(
  self : TestEnv,
  binding : String,
  key : String,
  body : Bytes,
) -> Unit {
  let _ = self.with_r2(binding)
  let stored : R2Stored = {
    body,
    http_metadata: Map([("contentType", "application/octet-stream")]),
    custom_metadata: Map([]),
  }
  match self.r2_stores.get(binding) {
    Some(store) => store.set(key, stored)
    None => ()
  }
}

///|
pub fn TestEnv::r2_get(
  self : TestEnv,
  binding : String,
  key : String,
) -> Bytes? {
  match self.r2_stores.get(binding) {
    Some(store) =>
      match store.get(key) {
        Some(stored) => Some(stored.body)
        None => None
      }
    None => None
  }
}

///|
pub fn TestEnv::with_queue(self : TestEnv, binding : String) -> TestEnv {
  if !self.queue_sent.contains(binding) {
    self.queue_sent.set(binding, [])
  }
  self
}

///|
pub fn TestEnv::queue_messages(
  self : TestEnv,
  binding : String,
) -> Array[Json] {
  match self.queue_sent.get(binding) {
    Some(messages) => messages.copy()
    None => []
  }
}

///|
pub fn TestEnv::with_do_storage(self : TestEnv, do_id : String) -> TestEnv {
  if !self.do_storage.contains(do_id) {
    self.do_storage.set(do_id, Map([]))
  }
  self
}

///|
pub fn TestEnv::do_storage_get(
  self : TestEnv,
  do_id : String,
  key : String,
) -> Json? {
  match self.do_storage.get(do_id) {
    Some(store) => store.get(key)
    None => None
  }
}

///|
pub fn TestEnv::do_storage_put(
  self : TestEnv,
  do_id : String,
  key : String,
  value : Json,
) -> Unit {
  let _ = self.with_do_storage(do_id)
  match self.do_storage.get(do_id) {
    Some(store) => store.set(key, value)
    None => ()
  }
}

///|
pub fn TestEnv::do_storage_delete(
  self : TestEnv,
  do_id : String,
  key : String,
) -> Bool {
  match self.do_storage.get(do_id) {
    Some(store) =>
      if store.contains(key) {
        store.remove(key)
        true
      } else {
        false
      }
    None => false
  }
}

///|
pub fn TestEnv::do_storage_list(
  self : TestEnv,
  do_id : String,
  prefix~ : String = "",
  limit~ : Int32 = 1000,
) -> Array[(String, Json)] {
  let out : Array[(String, Json)] = []
  match self.do_storage.get(do_id) {
    Some(store) => {
      let keys = sorted_keys(store)
      for k in keys {
        if out.length() >= limit {
          break
        }
        if k.has_prefix(prefix) {
          match store.get(k) {
            Some(v) => out.push((k, v))
            None => ()
          }
        }
      }
    }
    None => ()
  }
  out
}

///|
pub fn TestEnv::do_storage_delete_all(self : TestEnv, do_id : String) -> Unit {
  match self.do_storage.get(do_id) {
    Some(store) => store.clear()
    None => ()
  }
}

///|
pub fn TestEnv::do_alarm_set(
  self : TestEnv,
  do_id : String,
  scheduled_time_ms : Int64,
) -> Unit {
  self.do_alarms.set(do_id, scheduled_time_ms)
}

///|
pub fn TestEnv::do_alarm_get(self : TestEnv, do_id : String) -> Int64? {
  self.do_alarms.get(do_id)
}

///|
pub fn TestEnv::do_alarm_delete(self : TestEnv, do_id : String) -> Unit {
  self.do_alarms.remove(do_id)
}

///|
pub fn TestEnv::with_sql_handler(
  self : TestEnv,
  handler : (String, Array[Json]) -> Array[Json],
) -> TestEnv {
  self.sql_handler = Some(handler)
  self
}

///|
pub fn TestEnv::with_sql_rows(
  self : TestEnv,
  query_substr : String,
  rows : Array[Json],
) -> TestEnv {
  self.sql_rows.push((query_substr, rows))
  self
}

///|
/// Look up configured SQL rows for a query, or `None` when unconfigured.
fn TestEnv::call_sql_mock(
  self : TestEnv,
  query : String,
  params : Array[Json],
) -> Array[Json]? {
  match self.sql_handler {
    Some(handler) => Some(handler(query, params))
    None => {
      for (substr, rows) in self.sql_rows {
        if query.contains(substr) {
          return Some(rows)
        }
      }
      None
    }
  }
}

///|
/// Run a SQL query directly against the configured `TestEnv` SQL mock
/// (`sql_handler` / `sql_rows`), bypassing per-DO storage registration
/// (`do_id` is accepted for call-site convenience and ignored). To test real
/// Durable Object SQL binding behavior (including `with_do_storage(do_id)`
/// enforcement), use `do_ctx.storage.sql.exec(...)` via `TestEnv::do_context`.
/// Raises `HostError` when no mock is configured for this query.
pub fn TestEnv::sql_exec(
  self : TestEnv,
  do_id : String,
  query : String,
  params : Array[Json],
) -> Array[Json] raise @runtime.HostError {
  let _ = do_id
  match self.call_sql_mock(query, params) {
    Some(rows) => rows
    None =>
      raise @runtime.HostError(
        "No SQL mock configured for query: \{query} (call TestEnv::with_sql_rows / with_sql_handler)",
      )
  }
}

///|
fn[T] sorted_keys(m : Map[String, T]) -> Array[String] {
  let keys : Array[String] = []
  m.each(fn(k, _v) { keys.push(k) })
  keys.sort()
  keys
}

///|
pub fn TestEnv::with_fetch_mock(
  self : TestEnv,
  handler : (
    String,
    String,
    Array[(String, String)],
    Bytes,
  ) -> (Int32, Array[(String, String)], Bytes),
) -> TestEnv {
  self.fetch_mock = Some(handler)
  self
}

///|
pub fn TestEnv::with_d1_mock(
  self : TestEnv,
  binding : String,
  handler : (String, Array[Json]) -> Array[Json],
) -> TestEnv {
  self.d1_mocks.set(binding, handler)
  self
}

///|
pub fn TestEnv::with_cache(self : TestEnv) -> TestEnv {
  if !self.cache_entries.contains("__default__") {
    self.cache_entries.set("__default__", Map([]))
  }
  self
}

///|
/// Build a synthetic HTTP request for a Worker handler.
pub fn test_request(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> @http.Request {
  let h = @http.Headers::new()
  for pair in headers {
    h.append(pair.0, pair.1)
  }
  @http.Request::new(
    @http.Method::parse(http_method),
    @http.Url::parse(url),
    headers=h,
    body=body,
  )
}

///|
/// Build a synthetic JSON HTTP request with an `application/json` body.
pub fn test_json_request(
  url : String,
  body : Json,
  http_method~ : String = "POST",
  headers~ : Array[(String, String)] = [],
) -> @http.Request {
  let mut has_content_type = false
  for pair in headers {
    if pair.0.equal_ignore_ascii_case("content-type") {
      has_content_type = true
    }
  }
  let out_headers : Array[(String, String)] = []
  if !has_content_type {
    out_headers.push(("content-type", "application/json"))
  }
  for pair in headers {
    out_headers.push(pair)
  }
  test_request(
    url,
    http_method=http_method,
    headers=out_headers,
    body=@runtime.encode_utf8(@runtime.stringify_json(body)),
  )
}

///|
/// Small JSON helper: parse a JSON object string into a map.
fn env_parse_object(raw : String) -> Map[String, Json] {
  let parsed = @runtime.parse_json(raw) catch { _ => Json::null() }
  match parsed {
    Object(obj) => obj
    _ => Map([])
  }
}

///|
fn env_json_string_or(
  obj : Map[String, Json],
  key : String,
  default : String,
) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default
  }
}

///|
fn env_json_opt_json(obj : Map[String, Json], key : String) -> Json {
  match obj.get(key) {
    Some(v) => v
    _ => Json::null()
  }
}
///|
fn env_json_pairs(json : Json) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  match json {
    Array(arr) =>
      for item in arr {
        match item {
          Array(pair) =>
            if pair.length() >= 2 {
              match (pair[0], pair[1]) {
                (String(k), String(v)) => out.push((k, v))
                _ => ()
              }
            }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn env_pairs_json(pairs : Array[(String, String)]) -> Json {
  let arr : Array[Json] = []
  for pair in pairs {
    arr.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
  }
  Json::array(arr)
}

///|
fn env_json_array(json : Json) -> Array[Json] {
  match json {
    Array(arr) => arr
    _ => []
  }
}

///|
fn TestEnv::call_fetch_mock(
  self : TestEnv,
  url : String,
  http_method : String,
  headers : Array[(String, String)],
  body : Bytes,
) -> (Int32, Array[(String, String)], Bytes) {
  match self.fetch_mock {
    Some(handler) => handler(url, http_method, headers, body)
    None => (404, [], b"")
  }
}

///|
fn TestEnv::call_d1_mock(
  self : TestEnv,
  binding : String,
  sql : String,
  params : Array[Json],
) -> Array[Json] {
  match self.d1_mocks.get(binding) {
    Some(handler) => handler(sql, params)
    None => []
  }
}
