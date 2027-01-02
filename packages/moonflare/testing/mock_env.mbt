///|
/// In-memory, target-agnostic test environment for Moonflare Workers.
struct TestEnv {
  vars : Map[String, String]
  do_storage : Map[String, Map[String, @workers.StructuredValue]]
  do_alarms : Map[String, Int64]
  mut fetch_mock : (
    (String, String, Array[(String, String)], Bytes) -> (Int, Array[(String, String)], Bytes)
  )?
  mut sql_handler : ((String, Array[Json]) -> Array[Json])?
  sql_rows : Array[(String, Array[Json])]
}

///|
pub fn TestEnv::new() -> TestEnv {
  {
    vars: Map([]),
    do_storage: Map([]),
    do_alarms: Map([]),
    fetch_mock: None,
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
    Some(store) =>
      match store.get(key) {
        Some(v) =>
          match mock_structured_to_strict_json(v) {
            Ok(j) => Some(j)
            Err(_) => None
          }
        None => None
      }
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
    Some(store) => store.set(key, @workers.StructuredValue::from_json(value))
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
fn TestEnv::do_storage_list_structured(
  self : TestEnv,
  do_id : String,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int,
) -> Result[Array[(String, @workers.StructuredValue)], String] {
  match (start, start_after) {
    (Some(_), Some(_)) =>
      return Err("Cannot specify both start and startAfter")
    _ => ()
  }
  match limit {
    Some(n) if n < 0 => return Err("Invalid DO storage list limit: \{n}")
    _ => ()
  }
  let out : Array[(String, @workers.StructuredValue)] = []
  match self.do_storage.get(do_id) {
    Some(store) => {
      let matched : Array[String] = []
      let all_keys = sorted_keys(store)
      for k in all_keys {
        let mut ok = true
        match prefix {
          Some(p) => if p.length() > 0 && !k.has_prefix(p) { ok = false }
          None => ()
        }
        if ok {
          match start {
            Some(s) => if k < s { ok = false }
            None => ()
          }
        }
        if ok {
          match start_after {
            Some(sa) => if k <= sa { ok = false }
            None => ()
          }
        }
        if ok {
          match end {
            Some(e) => if k >= e { ok = false }
            None => ()
          }
        }
        if ok {
          matched.push(k)
        }
      }
      if reverse.unwrap_or(false) {
        matched.rev_in_place()
      }
      let max_count = limit.unwrap_or(matched.length())
      for k in matched {
        if out.length() >= max_count {
          break
        }
        match store.get(k) {
          Some(v) => out.push((k, v))
          None => ()
        }
      }
    }
    None => ()
  }
  Ok(out)
}

///|
pub fn TestEnv::do_storage_list(
  self : TestEnv,
  do_id : String,
  prefix~ : String = "",
  limit~ : Int = 1000,
) -> Array[(String, Json)] {
  let out : Array[(String, Json)] = []
  let opt_prefix : String? = if prefix.length() > 0 { Some(prefix) } else { None }
  match
    self.do_storage_list_structured(
      do_id,
      prefix?=opt_prefix,
      limit~,
    ) {
    Ok(pairs) =>
      for pair in pairs {
        match mock_structured_to_strict_json(pair.1) {
          Ok(j) => out.push((pair.0, j))
          Err(_) => ()
        }
      }
    Err(_) => ()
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
/// Raises `CfError` when no mock is configured for this query.
pub fn TestEnv::sql_exec(
  self : TestEnv,
  do_id : String,
  query : String,
  params : Array[Json],
) -> Array[Json] raise @cf_sys.CfError {
  let _ = do_id
  match self.call_sql_mock(query, params) {
    Some(rows) => rows
    None =>
      raise @cf_sys.CfError::from_message(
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
  ) -> (Int, Array[(String, String)], Bytes),
) -> TestEnv {
  self.fetch_mock = Some(handler)
  self
}

///|
/// Build a synthetic HTTP request for a Worker handler.
pub fn test_request(
  url : String,
  http_method~ : @http.Method = @http.Method::Get,
  headers? : &@http.ToHeaders,
  body~ : Bytes = b"",
) -> @http.Request {
  @http.Request::new(http_method, @http.Url::parse(url), headers?, body~)
}

///|
/// Build a synthetic JSON HTTP request with an `application/json` body.
pub fn test_json_request(
  url : String,
  body : Json,
  http_method~ : @http.Method = @http.Method::Post,
  headers? : &@http.ToHeaders,
) -> @http.Request {
  let out_headers = match headers {
    Some(h) => @http.Headers::from(h)
    None => @http.Headers::new()
  }
  if !out_headers.has("content-type") {
    out_headers.set("content-type", "application/json")
  }
  test_request(
    url,
    http_method~,
    headers=out_headers,
    body=@workers.encode_utf8(@workers.stringify_json(body)),
  )
}

///|
/// Build a synthetic Email Routing message for testing `on_email` handlers.
pub fn test_email(
  from~ : String,
  to~ : String,
  raw~ : String,
  headers~ : Array[(String, String)] = [],
) -> @workers.EmailMessage {
  @workers.EmailMessage::from_raw(
    from~,
    to~,
    raw=@workers.encode_utf8(raw),
    headers~,
  )
}

///|
/// Small JSON helper: parse a JSON object string into a map.
fn env_parse_object(raw : String) -> Map[String, Json] {
  let parsed = @workers.parse_json(raw) catch { _ => Json::null() }
  match parsed {
    Object(obj) => obj
    _ => Map([])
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
fn mock_pad_digits(n : Int64, width : Int) -> String {
  let s = n.to_string()
  if s.length() >= width {
    return s
  }
  let buf = StringBuilder()
  for _i = 0; _i < width - s.length(); _i = _i + 1 {
    buf.write_char('0')
  }
  buf.write_string(s)
  buf.to_string()
}

///|
fn mock_epoch_ms_to_iso8601(ms : Int64) -> String {
  let ms_per_day : Int64 = 86_400_000L
  let mut days = ms / ms_per_day
  let mut rem = ms % ms_per_day
  if rem < 0L {
    rem = rem + ms_per_day
    days = days - 1L
  }
  let millis = rem % 1000L
  let total_secs = rem / 1000L
  let sec = total_secs % 60L
  let total_mins = total_secs / 60L
  let min = total_mins % 60L
  let hour = total_mins / 60L
  let z = days + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y0 = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let day = doy - (153L * mp + 2L) / 5L + 1L
  let month = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if month <= 2L { y0 + 1L } else { y0 }
  let year_str = if year < 0L {
    "-\{mock_pad_digits(-year, 6)}"
  } else if year > 9999L {
    "+\{mock_pad_digits(year, 6)}"
  } else {
    mock_pad_digits(year, 4)
  }
  "\{year_str}-\{mock_pad_digits(month, 2)}-\{mock_pad_digits(day, 2)}T\{mock_pad_digits(hour, 2)}:\{mock_pad_digits(min, 2)}:\{mock_pad_digits(sec, 2)}.\{mock_pad_digits(millis, 3)}Z"
}

///|
fn mock_structured_to_strict_json(
  v : @workers.StructuredValue,
) -> Result[Json, String] {
  match v {
    @workers.StructuredValue::Null => Ok(Json::null())
    @workers.StructuredValue::Bool(b) => Ok(Json::boolean(b))
    @workers.StructuredValue::Number(d) =>
      if d.is_nan() || d.is_inf() {
        Ok(Json::null())
      } else {
        Ok(Json::number(d))
      }
    @workers.StructuredValue::String(s) => Ok(Json::string(s))
    @workers.StructuredValue::Date(ms) =>
      Ok(Json::string(mock_epoch_ms_to_iso8601(ms)))
    @workers.StructuredValue::BigInt(_) =>
      Err(
        "Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead",
      )
    @workers.StructuredValue::Bytes(_) =>
      Err(
        "Cannot convert binary value (Uint8Array) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead",
      )
    @workers.StructuredValue::Map(_) =>
      Err("Cannot convert Map value to Json; use get_structured() instead")
    @workers.StructuredValue::Set(_) =>
      Err("Cannot convert Set value to Json; use get_structured() instead")
    @workers.StructuredValue::Array(items) => {
      let out : Array[Json] = Array(capacity=items.length())
      for item in items {
        match mock_structured_to_strict_json(item) {
          Ok(j) => out.push(j)
          Err(e) => return Err(e)
        }
      }
      Ok(Json::array(out))
    }
    @workers.StructuredValue::Object(map) => {
      let out : Map[String, Json] = Map([])
      for k, val in map {
        match mock_structured_to_strict_json(val) {
          Ok(j) => out.set(k, j)
          Err(e) => return Err(e)
        }
      }
      Ok(Json::object(out))
    }
  }
}

///|
fn mock_structured_to_wire_json(v : @workers.StructuredValue) -> Json {
  match v {
    @workers.StructuredValue::Null => Json::null()
    @workers.StructuredValue::Bool(b) => Json::boolean(b)
    @workers.StructuredValue::BigInt(n) =>
      { "$mf": Json::string("bigint"), "v": Json::string(n.to_string()) }
    @workers.StructuredValue::Number(d) =>
      if d.is_nan() {
        { "$mf": Json::string("num"), "v": Json::string("NaN") }
      } else if d.is_inf() {
        {
          "$mf": Json::string("num"),
          "v": Json::string(if d < 0.0 { "-Infinity" } else { "Infinity" }),
        }
      } else {
        Json::number(d)
      }
    @workers.StructuredValue::String(s) => Json::string(s)
    @workers.StructuredValue::Bytes(b) =>
      { "$mf": Json::string("bytes"), "v": Json::string(@base64.encode(b)) }
    @workers.StructuredValue::Date(ms) =>
      { "$mf": Json::string("date"), "v": Json::number(ms.to_double()) }
    @workers.StructuredValue::Array(items) => {
      let out : Array[Json] = Array(capacity=items.length())
      for item in items {
        out.push(mock_structured_to_wire_json(item))
      }
      Json::array(out)
    }
    @workers.StructuredValue::Object(map) => {
      let out : Map[String, Json] = Map([])
      let mut has_sentinel = false
      for k, val in map {
        if k == "$mf" {
          has_sentinel = true
        }
        out.set(k, mock_structured_to_wire_json(val))
      }
      if has_sentinel {
        { "$mf": Json::string("obj"), "v": Json::object(out) }
      } else {
        Json::object(out)
      }
    }
    @workers.StructuredValue::Map(entries) => {
      let out : Array[Json] = Array(capacity=entries.length())
      for pair in entries {
        out.push(
          Json::array([
            mock_structured_to_wire_json(pair.0),
            mock_structured_to_wire_json(pair.1),
          ]),
        )
      }
      { "$mf": Json::string("map"), "v": Json::array(out) }
    }
    @workers.StructuredValue::Set(items) => {
      let out : Array[Json] = Array(capacity=items.length())
      for item in items {
        out.push(mock_structured_to_wire_json(item))
      }
      { "$mf": Json::string("set"), "v": Json::array(out) }
    }
  }
}

///|
fn mock_structured_from_wire_json(
  j : Json,
) -> Result[@workers.StructuredValue, String] {
  match j {
    Null => Ok(@workers.StructuredValue::Null)
    True => Ok(@workers.StructuredValue::Bool(true))
    False => Ok(@workers.StructuredValue::Bool(false))
    Number(n, ..) => Ok(@workers.StructuredValue::Number(n))
    String(s) => Ok(@workers.StructuredValue::String(s))
    Array(items) => {
      let out : Array[@workers.StructuredValue] = Array(
        capacity=items.length(),
      )
      for item in items {
        match mock_structured_from_wire_json(item) {
          Ok(sv) => out.push(sv)
          Err(e) => return Err(e)
        }
      }
      Ok(@workers.StructuredValue::Array(out))
    }
    Object(m) =>
      match m.get("$mf") {
        Some(String("bigint")) =>
          match m.get("v") {
            Some(String(s)) => {
              let parsed : Result[BigInt, String] = Ok(@string.parse_bigint(s)) catch {
                _ => Err("Invalid BigInt in structured value: \{s}")
              }
              match parsed {
                Ok(bi) => Ok(@workers.StructuredValue::BigInt(bi))
                Err(e) => Err(e)
              }
            }
            Some(Number(n, repr~)) => {
              let parsed : BigInt? = match repr {
                Some(raw) =>
                  Some(@string.parse_bigint(raw)) catch {
                    _ => None
                  }
                None => None
              }
              match parsed {
                Some(bi) => Ok(@workers.StructuredValue::BigInt(bi))
                None =>
                  Ok(
                    @workers.StructuredValue::BigInt(
                      BigInt::from_int64(n.to_int64()),
                    ),
                  )
              }
            }
            _ => Err("Invalid bigint payload in structured value")
          }
        Some(String("bytes")) =>
          match m.get("v") {
            Some(String(b64)) => {
              let decoded : Result[Bytes, String] = Ok(@base64.decode(b64)) catch {
                _ => Err("Invalid base64 bytes payload in structured value")
              }
              match decoded {
                Ok(bytes) => Ok(@workers.StructuredValue::Bytes(bytes))
                Err(e) => Err(e)
              }
            }
            _ => Err("Invalid bytes payload in structured value")
          }
        Some(String("date")) =>
          match m.get("v") {
            Some(Number(n, ..)) =>
              Ok(@workers.StructuredValue::Date(n.to_int64()))
            Some(String(s)) => {
              let parsed : Result[Int64, String] = Ok(
                @string.parse_int64(s, radix=10),
              ) catch {
                _ => Err("Invalid date timestamp in structured value: \{s}")
              }
              match parsed {
                Ok(ms) => Ok(@workers.StructuredValue::Date(ms))
                Err(e) => Err(e)
              }
            }
            _ => Err("Invalid date payload in structured value")
          }
        Some(String("num")) =>
          match m.get("v") {
            Some(String("NaN")) =>
              Ok(@workers.StructuredValue::Number(0.0 / 0.0))
            Some(String("Infinity")) =>
              Ok(@workers.StructuredValue::Number(1.0 / 0.0))
            Some(String("-Infinity")) =>
              Ok(@workers.StructuredValue::Number(-1.0 / 0.0))
            Some(Number(n, ..)) => Ok(@workers.StructuredValue::Number(n))
            _ => Err("Invalid num payload in structured value")
          }
        Some(String("map")) =>
          match m.get("v") {
            Some(Array(entries)) => {
              let out : Array[(@workers.StructuredValue, @workers.StructuredValue)] = Array(
                capacity=entries.length(),
              )
              for entry in entries {
                match entry {
                  Array(pair) =>
                    if pair.length() >= 2 {
                      let k = match mock_structured_from_wire_json(pair[0]) {
                        Ok(sv) => sv
                        Err(e) => return Err(e)
                      }
                      let v = match mock_structured_from_wire_json(pair[1]) {
                        Ok(sv) => sv
                        Err(e) => return Err(e)
                      }
                      out.push((k, v))
                    }
                  _ => ()
                }
              }
              Ok(@workers.StructuredValue::Map(out))
            }
            _ => Err("Invalid map payload in structured value")
          }
        Some(String("set")) =>
          match m.get("v") {
            Some(Array(items)) => {
              let out : Array[@workers.StructuredValue] = Array(
                capacity=items.length(),
              )
              for item in items {
                match mock_structured_from_wire_json(item) {
                  Ok(sv) => out.push(sv)
                  Err(e) => return Err(e)
                }
              }
              Ok(@workers.StructuredValue::Set(out))
            }
            _ => Err("Invalid set payload in structured value")
          }
        Some(String("obj")) =>
          match m.get("v") {
            Some(Object(inner)) => {
              let out : Map[String, @workers.StructuredValue] = Map([])
              for k, val in inner {
                match mock_structured_from_wire_json(val) {
                  Ok(sv) => out.set(k, sv)
                  Err(e) => return Err(e)
                }
              }
              Ok(@workers.StructuredValue::Object(out))
            }
            _ => Err("Invalid escaped object payload in structured value")
          }
        Some(other) =>
          Err("Unknown $mf structured value tag: \{other.stringify()}")
        None => {
          let out : Map[String, @workers.StructuredValue] = Map([])
          for k, val in m {
            match mock_structured_from_wire_json(val) {
              Ok(sv) => out.set(k, sv)
              Err(e) => return Err(e)
            }
          }
          Ok(@workers.StructuredValue::Object(out))
        }
      }
  }
}

///|
fn TestEnv::call_fetch_mock(
  self : TestEnv,
  url : String,
  http_method : String,
  headers : Array[(String, String)],
  body : Bytes,
) -> (Int, Array[(String, String)], Bytes) {
  match self.fetch_mock {
    Some(handler) => handler(url, http_method, headers, body)
    None => (404, [], b"")
  }
}
