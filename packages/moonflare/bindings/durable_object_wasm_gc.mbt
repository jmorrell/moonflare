///|
pub struct DurableObjectResponse {
  status : Int
  headers : Array[(String, String)]
  body : Bytes
  priv ws_upgrade : WebSocket?
  priv stream_handle : Int
}

///|
/// Construct a plain (non-upgrade) Durable Object response.
pub fn DurableObjectResponse::new(
  body : Bytes,
  status~ : Int = 200,
  headers~ : Array[(String, String)] = [],
) -> DurableObjectResponse {
  { status, headers, body, ws_upgrade: None, stream_handle: 0 }
}

///|
/// Return the pending WebSocket upgrade on this response, if any.
pub fn DurableObjectResponse::websocket(
  self : DurableObjectResponse,
) -> WebSocket? {
  self.ws_upgrade
}

///|
/// Build a `DurableObjectResponse` that upgrades the request to `client`.
pub fn DurableObjectResponse::websocket_upgrade(
  client : WebSocket,
  headers~ : @http.Headers = @http.Headers::new(),
) -> DurableObjectResponse {
  {
    status: 101,
    headers: headers.entries(),
    body: b"",
    ws_upgrade: Some(client),
    stream_handle: 0,
  }
}

///|
#derive(Eq)
pub struct DurableObjectNamespace {
  binding : String
  priv export_name : String?
}

///|
pub fn durable_object(
  env : @runtime.Env,
  binding : String,
) -> DurableObjectNamespace {
  let _ = env
  { binding, export_name: None }
}

///|
pub fn DurableObjectNamespace::from_exports(
  ctx : @runtime.ExecutionContext,
  export_name : String,
) -> DurableObjectNamespace {
  let _ = ctx
  { binding: "", export_name: Some(export_name) }
}

///|
fn set_do_namespace_meta(
  m : Map[String, Json],
  binding : String,
  export_name : String?,
) -> Unit {
  match export_name {
    Some(name) => m.set("exportName", Json::string(name))
    None => m.set("binding", Json::string(binding))
  }
}

///|
pub struct DurableObjectStub {
  binding : String
  name : String?
  id : String?
  location_hint : String?
  priv export_name : String?
}

///|
pub fn DurableObjectNamespace::get_by_name(
  self : DurableObjectNamespace,
  name : String,
  location_hint? : String,
) -> DurableObjectStub {
  {
    binding: self.binding,
    name: Some(name),
    id: None,
    location_hint,
    export_name: self.export_name,
  }
}

///|
pub fn DurableObjectNamespace::get_by_id(
  self : DurableObjectNamespace,
  id : String,
  location_hint? : String,
) -> DurableObjectStub {
  {
    binding: self.binding,
    name: None,
    id: Some(id),
    location_hint,
    export_name: self.export_name,
  }
}

///|
pub async fn DurableObjectNamespace::new_unique_id(
  self : DurableObjectNamespace,
  jurisdiction? : String,
) -> String raise @runtime.HostError {
  let m : Map[String, Json] = { "jurisdiction": opt_string_json(jurisdiction) }
  set_do_namespace_meta(m, self.binding, self.export_name)
  let resp = host_call("do.new_unique_id", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  match obj.get("id") {
    Some(String(s)) => s
    _ =>
      match obj.get("uniqueId") {
        Some(String(s)) => s
        _ => ""
      }
  }
}

///|
pub async fn DurableObjectStub::fetch(
  self : DurableObjectStub,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> FetchResponse raise @runtime.HostError {
  let m : Map[String, Json] = {
    "name": opt_string_json(self.name),
    "id": opt_string_json(self.id),
    "locationHint": opt_string_json(self.location_hint),
    "method": Json::string(http_method),
    "url": Json::string(url),
    "headers": pairs_to_json(headers),
  }
  set_do_namespace_meta(m, self.binding, self.export_name)
  let resp = host_call("do.fetch", Json::object(m), body~)
  let obj = parse_meta_object(resp.meta)
  let response_headers = match obj.get("headers") {
    Some(j) => pairs_from_json(j)
    None => []
  }
  {
    status: obj_get_int_or(obj, "status", 200),
    headers: response_headers,
    body: resp.body,
  }
}

///|
/// Forward an HTTP request (including WebSocket 101 upgrades) to this Durable Object
/// and return the `@http.Response` directly.
pub async fn DurableObjectStub::fetch_http(
  self : DurableObjectStub,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> @http.Response raise @runtime.HostError {
  let m : Map[String, Json] = {
    "name": opt_string_json(self.name),
    "id": opt_string_json(self.id),
    "locationHint": opt_string_json(self.location_hint),
    "method": Json::string(http_method),
    "url": Json::string(url),
    "headers": pairs_to_json(headers),
    "streamResponse": Json::boolean(true),
  }
  set_do_namespace_meta(m, self.binding, self.export_name)
  let resp = host_call("do.fetch", Json::object(m), body~)
  let obj = parse_meta_object(resp.meta)
  let out_headers = @http.Headers::new()
  match obj.get("headers") {
    Some(j) =>
      for pair in pairs_from_json(j) {
        out_headers.append(pair.0, pair.1)
      }
    None => ()
  }
  let ws_handle = obj_get_int_or(obj, "webSocketHandle", 0)
  if ws_handle > 0 {
    return @http.Response::from_websocket_handle(ws_handle, headers=out_headers)
  }
  let stream_handle = obj_get_int_or(obj, "streamHandle", 0)
  if stream_handle > 0 {
    return @http.Response::from_stream_handle(
      stream_handle,
      status=obj_get_int_or(obj, "status", 200),
      headers=out_headers,
    )
  }
  @http.Response::new(
    resp.body,
    status=obj_get_int_or(obj, "status", 200),
    headers=out_headers,
  )
}

///|
pub async fn DurableObjectStub::rpc(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[Json] = [],
) -> Json raise @runtime.HostError {
  let m : Map[String, Json] = {
    "name": opt_string_json(self.name),
    "id": opt_string_json(self.id),
    "locationHint": opt_string_json(self.location_hint),
    "method": Json::string(method_name),
    "args": Json::array(args),
  }
  set_do_namespace_meta(m, self.binding, self.export_name)
  let resp = host_call("do.rpc", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  obj.get("result").unwrap_or(Json::null())
}

///|
pub struct SqlStorage {
  do_id : String
}

///|
/// Execute a synchronous SQLite query inside a SQLite-backed Durable Object.
pub fn SqlStorage::exec(
  self : SqlStorage,
  query : String,
  params~ : Array[Json] = [],
) -> SqlStorageResult raise @runtime.HostError {
  let resp = host_call_sync("do.storage.sql.exec", {
    "doId": self.do_id,
    "query": query,
    "params": Json::array(params),
  })
  let obj = parse_meta_object(resp.meta)
  let rows = match obj.get("rows") {
    Some(Array(arr)) => arr
    _ => []
  }
  let column_names : Array[String] = []
  match obj.get("columnNames") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          String(s) => column_names.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  {
    rows,
    column_names,
    rows_read: obj_get_int64_or(obj, "rowsRead", 0L),
    rows_written: obj_get_int64_or(obj, "rowsWritten", 0L),
  }
}

///|
let sql_b64_chars : FixedArray[Char] = [
  'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O',
  'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 'a', 'b', 'c', 'd',
  'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's',
  't', 'u', 'v', 'w', 'x', 'y', 'z', '0', '1', '2', '3', '4', '5', '6', '7',
  '8', '9', '+', '/',
]

///|
fn sql_base64_encode(bytes : Bytes) -> String {
  let len = bytes.length()
  if len == 0 {
    return ""
  }
  let buf = StringBuilder()
  let mut i = 0
  while i + 3 <= len {
    let b0 = bytes[i].to_int()
    let b1 = bytes[i + 1].to_int()
    let b2 = bytes[i + 2].to_int()
    buf.write_char(sql_b64_chars[(b0 >> 2) & 0x3F])
    buf.write_char(sql_b64_chars[((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0F)])
    buf.write_char(sql_b64_chars[((b1 & 0x0F) << 2) | ((b2 >> 6) & 0x03)])
    buf.write_char(sql_b64_chars[b2 & 0x3F])
    i = i + 3
  }
  let rem = len - i
  if rem == 1 {
    let b0 = bytes[i].to_int()
    buf.write_char(sql_b64_chars[(b0 >> 2) & 0x3F])
    buf.write_char(sql_b64_chars[(b0 & 0x03) << 4])
    buf.write_char('=')
    buf.write_char('=')
  } else if rem == 2 {
    let b0 = bytes[i].to_int()
    let b1 = bytes[i + 1].to_int()
    buf.write_char(sql_b64_chars[(b0 >> 2) & 0x3F])
    buf.write_char(sql_b64_chars[((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0F)])
    buf.write_char(sql_b64_chars[(b1 & 0x0F) << 2])
    buf.write_char('=')
  }
  buf.to_string()
}

///|
fn sql_base64_val(code : Int) -> Int {
  if code >= 65 && code <= 90 {
    code - 65
  } else if code >= 97 && code <= 122 {
    code - 97 + 26
  } else if code >= 48 && code <= 57 {
    code - 48 + 52
  } else if code == 43 {
    62
  } else if code == 47 {
    63
  } else {
    -1
  }
}

///|
fn sql_base64_decode(raw : String) -> Bytes {
  let len = raw.length()
  if len == 0 {
    return b""
  }
  let out : Array[Byte] = Array(capacity=(len / 4) * 3)
  let mut acc = 0
  let mut bits = 0
  for i = 0; i < len; i = i + 1 {
    let code = raw[i].to_int()
    if code == 61 {
      break
    }
    let v = sql_base64_val(code)
    if v >= 0 {
      acc = ((acc & 0xFF) << 6) | v
      bits = bits + 6
      if bits >= 8 {
        bits = bits - 8
        out.push(((acc >> bits) & 0xFF).to_byte())
      }
    }
  }
  Bytes::from_array(out[:])
}

///|
fn sql_value_to_wire_json(value : SqlValue) -> Json {
  match value {
    Null => Json::null()
    Int(i) => { "$t": Json::string("i"), "v": Json::string(i.to_string()) }
    Real(r) =>
      if r.is_nan() {
        { "$t": Json::string("r"), "v": Json::string("NaN") }
      } else if r.is_inf() {
        {
          "$t": Json::string("r"),
          "v": Json::string(if r < 0.0 { "-Infinity" } else { "Infinity" }),
        }
      } else {
        { "$t": Json::string("r"), "v": Json::number(r) }
      }
    Text(s) => { "$t": Json::string("s"), "v": Json::string(s) }
    Blob(b) => { "$t": Json::string("b"), "v": Json::string(sql_base64_encode(b)) }
  }
}

///|
fn sql_value_from_wire_json(value : Json) -> SqlValue {
  match value {
    Null => SqlValue::Null
    Object(m) =>
      match m.get("$t") {
        Some(String("i")) =>
          match m.get("v") {
            Some(String(s)) =>
              match parse_sql_int64(s) {
                Some(i) => SqlValue::Int(i)
                None => SqlValue::Int(0L)
              }
            Some(Number(n, ..)) => SqlValue::Int(n.to_int64())
            _ => SqlValue::Int(0L)
          }
        Some(String("r")) =>
          match m.get("v") {
            Some(Number(n, ..)) => SqlValue::Real(n)
            Some(String("Infinity")) => SqlValue::Real(1.0 / 0.0)
            Some(String("-Infinity")) => SqlValue::Real(-1.0 / 0.0)
            Some(String("NaN")) => SqlValue::Real(0.0 / 0.0)
            _ => SqlValue::Real(0.0)
          }
        Some(String("s")) =>
          match m.get("v") {
            Some(String(s)) => SqlValue::Text(s)
            _ => SqlValue::Text("")
          }
        Some(String("b")) =>
          match m.get("v") {
            Some(String(b64)) => SqlValue::Blob(sql_base64_decode(b64))
            _ => SqlValue::Blob(b"")
          }
        Some(String("n")) => SqlValue::Null
        _ => SqlValue::from_json(value)
      }
    other => SqlValue::from_json(other)
  }
}

///|
/// Execute a synchronous SQLite query inside a SQLite-backed Durable Object
/// and return typed positional row arrays (`cursor.raw()`), preserving
/// duplicate column names from JOINs and lossless SQLite `BLOB` / `Int64`
/// values.
pub fn SqlStorage::exec_raw(
  self : SqlStorage,
  query : String,
  params~ : Array[SqlValue] = [],
) -> SqlStorageRawResult raise @runtime.HostError {
  let wire_params : Array[Json] = Array(capacity=params.length())
  for p in params {
    wire_params.push(sql_value_to_wire_json(p))
  }
  let resp = host_call_sync("do.storage.sql.exec_raw", {
    "doId": self.do_id,
    "query": query,
    "params": Json::array(wire_params),
  })
  let obj = parse_meta_object(resp.meta)
  let rows : Array[Array[SqlValue]] = []
  match obj.get("rows") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Array(cells) => {
            let row : Array[SqlValue] = Array(capacity=cells.length())
            for cell in cells {
              row.push(sql_value_from_wire_json(cell))
            }
            rows.push(row)
          }
          _ => ()
        }
      }
    _ => ()
  }
  let column_names : Array[String] = []
  match obj.get("columnNames") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          String(s) => column_names.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  {
    rows,
    column_names,
    rows_read: obj_get_int64_or(obj, "rowsRead", 0L),
    rows_written: obj_get_int64_or(obj, "rowsWritten", 0L),
  }
}

///|
/// Return the synchronous SQLite database size in bytes.
pub fn SqlStorage::database_size(
  self : SqlStorage,
) -> Int64 raise @runtime.HostError {
  let resp = host_call_sync("do.storage.sql.database_size", {
    "doId": self.do_id,
  })
  let obj = parse_meta_object(resp.meta)
  match obj.get("databaseSize") {
    Some(Number(n, ..)) => n.to_int64()
    _ => 0L
  }
}

///|
fn structured_value_to_wire_json(
  value : StructuredValue,
) -> Json raise @runtime.HostError {
  match value {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    Int64(i) =>
      { "$mf": Json::string("bigint"), "v": Json::string(i.to_string()) }
    Number(d) =>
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
    String(s) => Json::string(s)
    Bytes(b) =>
      { "$mf": Json::string("bytes"), "v": Json::string(sql_base64_encode(b)) }
    Date(ms) => {
      if ms < -8_640_000_000_000_000L || ms > 8_640_000_000_000_000L {
        raise @runtime.HostError("Out-of-range Date timestamp: \{ms}")
      }
      { "$mf": Json::string("date"), "v": Json::number(ms.to_double()) }
    }
    Array(items) => {
      let out : Array[Json] = Array(capacity=items.length())
      for item in items {
        out.push(structured_value_to_wire_json(item))
      }
      Json::array(out)
    }
    Object(map) => {
      let out : Map[String, Json] = Map([])
      let mut has_sentinel = false
      for k, v in map {
        if k == "$mf" {
          has_sentinel = true
        }
        out.set(k, structured_value_to_wire_json(v))
      }
      if has_sentinel {
        { "$mf": Json::string("obj"), "v": Json::object(out) }
      } else {
        Json::object(out)
      }
    }
    Map(entries) => {
      let out : Array[Json] = Array(capacity=entries.length())
      for pair in entries {
        let (k, v) = pair
        out.push(
          Json::array([
            structured_value_to_wire_json(k),
            structured_value_to_wire_json(v),
          ]),
        )
      }
      { "$mf": Json::string("map"), "v": Json::array(out) }
    }
    Set(items) => {
      let out : Array[Json] = Array(capacity=items.length())
      for item in items {
        out.push(structured_value_to_wire_json(item))
      }
      { "$mf": Json::string("set"), "v": Json::array(out) }
    }
  }
}

///|
fn structured_value_from_wire_json(
  value : Json,
) -> StructuredValue raise @runtime.HostError {
  match value {
    Null => StructuredValue::Null
    True => StructuredValue::Bool(true)
    False => StructuredValue::Bool(false)
    Number(n, ..) => StructuredValue::Number(n)
    String(s) => StructuredValue::String(s)
    Array(items) => {
      let out : Array[StructuredValue] = Array(capacity=items.length())
      for item in items {
        out.push(structured_value_from_wire_json(item))
      }
      StructuredValue::Array(out)
    }
    Object(m) =>
      match m.get("$mf") {
        Some(String("bigint")) =>
          match m.get("v") {
            Some(String(s)) =>
              match parse_sql_int64(s) {
                Some(i) => StructuredValue::Int64(i)
                None =>
                  raise @runtime.HostError(
                    "Invalid Int64 in structured value: \{s}",
                  )
              }
            Some(Number(n, ..)) => StructuredValue::Int64(n.to_int64())
            _ =>
              raise @runtime.HostError(
                "Invalid bigint payload in structured value",
              )
          }
        Some(String("bytes")) =>
          match m.get("v") {
            Some(String(b64)) => StructuredValue::Bytes(sql_base64_decode(b64))
            _ =>
              raise @runtime.HostError(
                "Invalid bytes payload in structured value",
              )
          }
        Some(String("date")) =>
          match m.get("v") {
            Some(Number(n, ..)) => StructuredValue::Date(n.to_int64())
            Some(String(s)) =>
              match parse_sql_int64(s) {
                Some(ms) => StructuredValue::Date(ms)
                None =>
                  raise @runtime.HostError(
                    "Invalid date timestamp in structured value: \{s}",
                  )
              }
            _ =>
              raise @runtime.HostError(
                "Invalid date payload in structured value",
              )
          }
        Some(String("num")) =>
          match m.get("v") {
            Some(String("NaN")) => StructuredValue::Number(0.0 / 0.0)
            Some(String("Infinity")) => StructuredValue::Number(1.0 / 0.0)
            Some(String("-Infinity")) => StructuredValue::Number(-1.0 / 0.0)
            Some(Number(n, ..)) => StructuredValue::Number(n)
            _ =>
              raise @runtime.HostError(
                "Invalid num payload in structured value",
              )
          }
        Some(String("map")) =>
          match m.get("v") {
            Some(Array(entries)) => {
              let out : Array[(StructuredValue, StructuredValue)] = Array(
                capacity=entries.length(),
              )
              for entry in entries {
                match entry {
                  Array(pair) =>
                    if pair.length() >= 2 {
                      out.push(
                        (
                          structured_value_from_wire_json(pair[0]),
                          structured_value_from_wire_json(pair[1]),
                        ),
                      )
                    }
                  _ => ()
                }
              }
              StructuredValue::Map(out)
            }
            _ =>
              raise @runtime.HostError(
                "Invalid map payload in structured value",
              )
          }
        Some(String("set")) =>
          match m.get("v") {
            Some(Array(items)) => {
              let out : Array[StructuredValue] = Array(capacity=items.length())
              for item in items {
                out.push(structured_value_from_wire_json(item))
              }
              StructuredValue::Set(out)
            }
            _ =>
              raise @runtime.HostError(
                "Invalid set payload in structured value",
              )
          }
        Some(String("obj")) =>
          match m.get("v") {
            Some(Object(inner)) => {
              let out : Map[String, StructuredValue] = Map([])
              for k, v in inner {
                out.set(k, structured_value_from_wire_json(v))
              }
              StructuredValue::Object(out)
            }
            _ =>
              raise @runtime.HostError(
                "Invalid escaped object payload in structured value",
              )
          }
        Some(other) =>
          raise @runtime.HostError(
            "Unknown $mf structured value tag: \{other.stringify()}",
          )
        None => {
          let out : Map[String, StructuredValue] = Map([])
          for k, v in m {
            out.set(k, structured_value_from_wire_json(v))
          }
          StructuredValue::Object(out)
        }
      }
  }
}

///|
/// Synchronous KV API (`state.storage.kv`) available on SQLite-backed Durable Objects.
pub struct SyncKvStorage {
  do_id : String
}

///|
pub fn SyncKvStorage::get(
  self : SyncKvStorage,
  key : String,
) -> Json? raise @runtime.HostError {
  let resp = host_call_sync("do.storage.kv.get", {
    "doId": self.do_id,
    "key": key,
  })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    obj.get("value")
  }
}

///|
pub fn SyncKvStorage::put(
  self : SyncKvStorage,
  key : String,
  value : Json,
) -> Unit raise @runtime.HostError {
  let _ = host_call_sync("do.storage.kv.put", {
    "doId": self.do_id,
    "key": key,
    "value": value,
  })
  ()
}

///|
/// Synchronously read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from
/// SQLite DO `storage.kv` via the binary host channel. Raises `HostError` if
/// the stored value is non-binary.
pub fn SyncKvStorage::get_bytes(
  self : SyncKvStorage,
  key : String,
) -> Bytes? raise @runtime.HostError {
  let resp = host_call_sync("do.storage.kv.get_bytes", {
    "doId": self.do_id,
    "key": key,
  })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", false) {
    None
  } else {
    Some(resp.body)
  }
}

///|
/// Synchronously store raw binary `Bytes` directly as a V8 `Uint8Array` in
/// SQLite DO `storage.kv` via the binary host channel.
pub fn SyncKvStorage::put_bytes(
  self : SyncKvStorage,
  key : String,
  value : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = host_call_sync(
    "do.storage.kv.put_bytes",
    { "doId": self.do_id, "key": key },
    body=value,
  )
  ()
}

///|
/// Synchronously read a lossless V8 Structured Clone value from SQLite DO `storage.kv`.
pub fn SyncKvStorage::get_structured(
  self : SyncKvStorage,
  key : String,
) -> StructuredValue? raise @runtime.HostError {
  let resp = host_call_sync("do.storage.kv.get_structured", {
    "doId": self.do_id,
    "key": key,
  })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", false) {
    None
  } else {
    match obj.get("value") {
      Some(v) => Some(structured_value_from_wire_json(v))
      None => Some(StructuredValue::Null)
    }
  }
}

///|
/// Synchronously store a lossless V8 Structured Clone value in SQLite DO `storage.kv`.
pub fn SyncKvStorage::put_structured(
  self : SyncKvStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  let wire = structured_value_to_wire_json(value)
  let _ = host_call_sync("do.storage.kv.put_structured", {
    "doId": self.do_id,
    "key": key,
    "value": wire,
  })
  ()
}

///|
pub fn SyncKvStorage::delete(
  self : SyncKvStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  let resp = host_call_sync("do.storage.kv.delete", {
    "doId": self.do_id,
    "key": key,
  })
  let obj = parse_meta_object(resp.meta)
  obj_get_bool_or(obj, "deleted", false)
}

///|
pub fn SyncKvStorage::list(
  self : SyncKvStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int,
) -> Array[(String, Json)] raise @runtime.HostError {
  let resp = host_call_sync("do.storage.kv.list", {
    "doId": self.do_id,
    "prefix": opt_string_json(prefix),
    "start": opt_string_json(start),
    "startAfter": opt_string_json(start_after),
    "end": opt_string_json(end),
    "reverse": opt_bool_json(reverse),
    "limit": opt_int_json(limit),
  })
  let obj = parse_meta_object(resp.meta)
  let out : Array[(String, Json)] = []
  match obj.get("entries") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Array(pair) =>
            if pair.length() >= 2 {
              match pair[0] {
                String(k) => out.push((k, pair[1]))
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
pub struct DurableObjectStorage {
  do_id : String
  sql : SqlStorage
  kv : SyncKvStorage
}

///|
pub async fn DurableObjectStorage::get(
  self : DurableObjectStorage,
  key : String,
) -> Json? raise @runtime.HostError {
  let resp = host_call("do.storage.get", { "doId": self.do_id, "key": key })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    obj.get("value")
  }
}

///|
pub async fn DurableObjectStorage::put(
  self : DurableObjectStorage,
  key : String,
  value : Json,
) -> Unit raise @runtime.HostError {
  let _ = host_call("do.storage.put", {
    "doId": self.do_id,
    "key": key,
    "value": value,
  })
  ()
}

///|
/// Read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from Durable Object
/// storage via the binary host channel. Raises `HostError` if the stored value
/// is non-binary.
pub async fn DurableObjectStorage::get_bytes(
  self : DurableObjectStorage,
  key : String,
) -> Bytes? raise @runtime.HostError {
  let resp = host_call("do.storage.get_bytes", {
    "doId": self.do_id,
    "key": key,
  })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", false) {
    None
  } else {
    Some(resp.body)
  }
}

///|
/// Store raw binary `Bytes` directly as a V8 `Uint8Array` in Durable Object
/// storage via the binary host channel.
pub async fn DurableObjectStorage::put_bytes(
  self : DurableObjectStorage,
  key : String,
  value : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = host_call(
    "do.storage.put_bytes",
    { "doId": self.do_id, "key": key },
    body=value,
  )
  ()
}

///|
/// Read a lossless V8 Structured Clone value from Durable Object storage.
pub async fn DurableObjectStorage::get_structured(
  self : DurableObjectStorage,
  key : String,
) -> StructuredValue? raise @runtime.HostError {
  let resp = host_call("do.storage.get_structured", {
    "doId": self.do_id,
    "key": key,
  })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", false) {
    None
  } else {
    match obj.get("value") {
      Some(v) => Some(structured_value_from_wire_json(v))
      None => Some(StructuredValue::Null)
    }
  }
}

///|
/// Store a lossless V8 Structured Clone value in Durable Object storage.
pub async fn DurableObjectStorage::put_structured(
  self : DurableObjectStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  let wire = structured_value_to_wire_json(value)
  let _ = host_call("do.storage.put_structured", {
    "doId": self.do_id,
    "key": key,
    "value": wire,
  })
  ()
}

///|
pub async fn DurableObjectStorage::delete(
  self : DurableObjectStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  let resp = host_call("do.storage.delete", { "doId": self.do_id, "key": key })
  let obj = parse_meta_object(resp.meta)
  obj_get_bool_or(obj, "deleted", false)
}

///|
pub async fn DurableObjectStorage::list(
  self : DurableObjectStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int,
  allow_concurrency? : Bool,
  no_cache? : Bool,
) -> Array[(String, Json)] raise @runtime.HostError {
  let resp = host_call("do.storage.list", {
    "doId": self.do_id,
    "prefix": opt_string_json(prefix),
    "start": opt_string_json(start),
    "startAfter": opt_string_json(start_after),
    "end": opt_string_json(end),
    "reverse": opt_bool_json(reverse),
    "limit": opt_int_json(limit),
    "allowConcurrency": opt_bool_json(allow_concurrency),
    "noCache": opt_bool_json(no_cache),
  })
  let obj = parse_meta_object(resp.meta)
  let out : Array[(String, Json)] = []
  match obj.get("entries") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Array(pair) =>
            if pair.length() >= 2 {
              match pair[0] {
                String(k) => out.push((k, pair[1]))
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
pub async fn DurableObjectStorage::set_alarm(
  self : DurableObjectStorage,
  scheduled_time_ms : Int64,
) -> Unit raise @runtime.HostError {
  let _ = host_call("do.storage.set_alarm", {
    "doId": self.do_id,
    "scheduledTime": scheduled_time_ms.to_double(),
  })
  ()
}

///|
pub async fn DurableObjectStorage::get_alarm(
  self : DurableObjectStorage,
) -> Int64? raise @runtime.HostError {
  let resp = host_call("do.storage.get_alarm", { "doId": self.do_id })
  let obj = parse_meta_object(resp.meta)
  match obj.get("alarm") {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
}

///|
pub async fn DurableObjectStorage::delete_alarm(
  self : DurableObjectStorage,
) -> Unit raise @runtime.HostError {
  let _ = host_call("do.storage.delete_alarm", { "doId": self.do_id })
  ()
}

///|
/// Execute a synchronous atomic SQLite + sync KV transaction (`storage.transactionSync`).
/// If `work` raises an error, all writes inside the callback are rolled back automatically.
pub fn[T] DurableObjectStorage::transaction_sync(
  self : DurableObjectStorage,
  work : () -> T raise Error,
) -> T raise Error {
  let result : Ref[T?] = { val: None, }
  let err : Ref[Error?] = { val: None, }
  @transport.with_sync_callback(
    fn() {
      let v = work() catch {
        e => {
          err.val = Some(e)
          return 0
        }
      }
      result.val = Some(v)
      1
    },
    cb_id => {
      let _ = host_call_sync("do.storage.transaction_sync", {
        "doId": self.do_id,
        "cbId": cb_id,
      })
      ()
    },
  )
  match err.val {
    Some(e) => raise e
    None => ()
  }
  match result.val {
    Some(value) => value
    None =>
      raise @runtime.HostError(
        "Durable Object storage.transactionSync did not complete",
      )
  }
}

///|
pub struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
  incarnation : Int
  priv task_id : Int
}

///|
pub fn DurableObjectContext::from_id(
  class_name : String,
  do_id : String,
  do_name~ : String? = None,
  task_id~ : Int = 0,
) -> DurableObjectContext {
  let sql : SqlStorage = { do_id, }
  let kv : SyncKvStorage = { do_id, }
  let storage : DurableObjectStorage = { do_id, sql, kv }
  { class_name, do_id, do_name, storage, incarnation: 0, task_id }
}

///|
fn decode_event_meta(raw : String) -> Map[String, Json] {
  let parsed = @runtime.parse_json(raw) catch { _ => Json::null() }
  match parsed {
    Object(m) => m
    _ => Map([])
  }
}

///|
fn do_context_from_meta(obj : Map[String, Json]) -> DurableObjectContext {
  let class_name = obj_get_string_or(obj, "className", "")
  let do_id = obj_get_string_or(obj, "doId", "")
  let do_name = obj_get_string(obj, "doName")
  let incarnation = obj_get_int_or(obj, "incarnation", 0)
  let sql : SqlStorage = { do_id, }
  let kv : SyncKvStorage = { do_id, }
  let storage : DurableObjectStorage = { do_id, sql, kv }
  { class_name, do_id, do_name, storage, incarnation, task_id: 0 }
}

///|
pub async fn DurableObjectContext::accept_websocket(
  self : DurableObjectContext,
  ws : WebSocket,
  tags~ : Array[String] = [],
) -> Unit raise @runtime.HostError {
  let _ = host_call("do.accept_websocket", {
    "doId": self.do_id,
    "handle": ws.handle_id(),
    "tags": string_array_to_json(tags),
  })
  ()
}

///|
pub async fn DurableObjectContext::get_websockets(
  self : DurableObjectContext,
  tag? : String,
) -> Array[WebSocket] raise @runtime.HostError {
  let resp = host_call("do.get_websockets", {
    "doId": self.do_id,
    "tag": opt_string_json(tag),
  })
  let obj = parse_meta_object(resp.meta)
  let out : Array[WebSocket] = []
  match obj.get("handles") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Number(n, ..) => {
            let h = n.to_int()
            if h != 0 {
              out.push(WebSocket::from_handle(h))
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
pub async fn DurableObjectContext::get_tags(
  self : DurableObjectContext,
  ws : WebSocket,
) -> Array[String] raise @runtime.HostError {
  let resp = host_call("do.get_tags", {
    "doId": self.do_id,
    "handle": ws.handle_id(),
  })
  let obj = parse_meta_object(resp.meta)
  match obj.get("tags") {
    Some(j) => string_array_from_json(j)
    None => []
  }
}

///|
pub async fn DurableObjectContext::set_websocket_auto_response(
  self : DurableObjectContext,
  request : String,
  response : String,
) -> Unit raise @runtime.HostError {
  let _ = host_call("do.set_websocket_auto_response", {
    "doId": self.do_id,
    "request": request,
    "response": response,
  })
  ()
}

///|
pub async fn[T] DurableObjectContext::block_concurrency_while(
  self : DurableObjectContext,
  work : async () -> T raise Error,
) -> T raise Error {
  let begin_resp = host_call("do.block_concurrency_while_begin", {
    "doId": self.do_id,
  })
  let begin_obj = parse_meta_object(begin_resp.meta)
  let gate_id = obj_get_int_or(begin_obj, "gateId", 0)
  let work_result = try {
    Ok(work())
  } catch {
    err => Err(err)
  }
  let end_result = try {
    Ok(
      host_call("do.block_concurrency_while_end", {
        "doId": self.do_id,
        "gateId": gate_id,
      }),
    )
  } catch {
    err => Err(err)
  }
  match work_result {
    Err(err) => raise err
    Ok(value) =>
      match end_result {
        Err(err) => raise err
        Ok(_) => value
      }
  }
}

///|
pub fn DurableObjectContext::wait_until(
  self : DurableObjectContext,
  work : async () -> Unit noraise,
) -> Unit {
  @runtime.ExecutionContext::new(self.task_id).wait_until(work)
}

///|
/// Convert an `@http.Response` into a `DurableObjectResponse` (Wasm targets).
pub fn DurableObjectResponse::from_http(
  resp : @http.Response,
) -> DurableObjectResponse {
  let ev = resp.to_event_result()
  let parsed = @runtime.parse_json(ev.meta) catch { _ => Json::null() }
  let headers : Array[(String, String)] = []
  let mut ws_upgrade : WebSocket? = None
  let mut stream_handle : Int = 0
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
            ws_upgrade = Some(WebSocket::from_handle(h))
          }
        }
        _ => ()
      }
      match obj.get("streamHandle") {
        Some(Number(n, ..)) => {
          let h = n.to_int()
          if h != 0 {
            stream_handle = h
          }
        }
        _ => ()
      }
    }
    _ => ()
  }
  { status: resp.status, headers, body: resp.body_bytes(), ws_upgrade, stream_handle }
}

///|
fn do_response_result(resp : DurableObjectResponse) -> @transport.RawResult {
  let out : Map[String, Json] = {
    "status": ToJson::to_json(resp.status),
    "headers": pairs_to_json(resp.headers),
  }
  match resp.ws_upgrade {
    Some(ws) => {
      let h = ws.handle_id()
      if h != 0 {
        out.set("webSocketHandle", ToJson::to_json(h))
      }
    }
    None => ()
  }
  if resp.stream_handle != 0 {
    out.set("streamHandle", ToJson::to_json(resp.stream_handle))
  }
  { meta: @runtime.stringify_json(Json::object(out)), body: resp.body }
}

///|
pub fn on_durable_object_fetch(
  class_name : String,
  handler : async (DurableObjectContext, DurableObjectRequest) -> DurableObjectResponse raise Error,
) -> Unit {
  @transport.register_raw_do_fetch(class_name, async fn(payload) {
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let headers = match obj.get("headers") {
      Some(j) => pairs_from_json(j)
      None => []
    }
    let req : DurableObjectRequest = {
      http_method: obj_get_string_or(obj, "method", "GET"),
      url: obj_get_string_or(obj, "url", ""),
      headers,
      body: payload.body,
    }
    let resp = handler(ctx, req)
    do_response_result(resp)
  })
}

///|
pub fn on_durable_object_fetch_with_env(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, DurableObjectRequest) -> DurableObjectResponse raise Error,
) -> Unit {
  @transport.register_raw_do_fetch(class_name, async fn(payload) {
    let env = @runtime.Env::new()
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let headers = match obj.get("headers") {
      Some(j) => pairs_from_json(j)
      None => []
    }
    let req : DurableObjectRequest = {
      http_method: obj_get_string_or(obj, "method", "GET"),
      url: obj_get_string_or(obj, "url", ""),
      headers,
      body: payload.body,
    }
    let resp = handler(ctx, env, req)
    do_response_result(resp)
  })
}

///|
pub fn on_durable_object_alarm(
  class_name : String,
  handler : async (DurableObjectContext) -> Unit raise Error,
) -> Unit {
  on_durable_object_alarm_with_env(class_name, async fn(ctx, _env) {
    handler(ctx)
  })
}

///|
pub fn on_durable_object_alarm_with_env(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_do_alarm(class_name, async fn(payload) {
    let env = @runtime.Env::new()
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    handler(ctx, env)
    { meta: @runtime.stringify_json({ "ok": true }), body: b"" }
  })
}

///|
pub fn on_durable_object_rpc(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  @transport.register_raw_do_rpc(class_name, async fn(payload) {
    let env = @runtime.Env::new()
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let method_name = obj_get_string_or(obj, "method", "")
    let args : Array[Json] = match obj.get("args") {
      Some(Array(arr)) => arr
      _ => []
    }
    let result = handler(ctx, env, method_name, args)
    { meta: @runtime.stringify_json({ "result": result }), body: b"" }
  })
}

///|
fn do_ws_ok_result() -> @transport.RawResult {
  { meta: @runtime.stringify_json({ "ok": true }), body: b"" }
}

///|
pub fn on_durable_object_ws_message(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, WebSocketMessage) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_do_ws_message(class_name, async fn(payload) {
    let env = @runtime.Env::new()
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let ws = WebSocket::from_handle(obj_get_int_or(obj, "wsHandle", 0))
    let is_binary = obj_get_bool_or(obj, "isBinary", false)
    let message = if is_binary {
      WebSocketMessage::Binary(payload.body)
    } else {
      WebSocketMessage::Text(@runtime.decode_utf8_lossy(payload.body))
    }
    handler(ctx, env, ws, message)
    do_ws_ok_result()
  })
}

///|
pub fn on_durable_object_ws_close(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, Int, String, Bool) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_do_ws_close(class_name, async fn(payload) {
    let env = @runtime.Env::new()
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let ws = WebSocket::from_handle(obj_get_int_or(obj, "wsHandle", 0))
    let code = obj_get_int_or(obj, "code", 1000)
    let reason = obj_get_string_or(obj, "reason", "")
    let was_clean = obj_get_bool_or(obj, "wasClean", false)
    handler(ctx, env, ws, code, reason, was_clean)
    do_ws_ok_result()
  })
}

///|
pub fn on_durable_object_ws_error(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, String) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_do_ws_error(class_name, async fn(payload) {
    let env = @runtime.Env::new()
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let ws = WebSocket::from_handle(obj_get_int_or(obj, "wsHandle", 0))
    let error = obj_get_string_or(obj, "error", "")
    handler(ctx, env, ws, error)
    do_ws_ok_result()
  })
}
