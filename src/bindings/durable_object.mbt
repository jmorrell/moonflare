///|
#derive(Eq)
pub(all) struct DurableObjectNamespace {
  binding : String
}

///|
pub fn durable_object(
  env : @runtime.Env,
  binding : String,
) -> DurableObjectNamespace {
  let _ = env
  { binding, }
}

///|
pub(all) struct DurableObjectStub {
  binding : String
  name : String?
  id : String?
  location_hint : String?
}

///|
pub fn DurableObjectNamespace::get_by_name(
  self : DurableObjectNamespace,
  name : String,
  location_hint? : String,
) -> DurableObjectStub {
  { binding: self.binding, name: Some(name), id: None, location_hint, }
}

///|
pub fn DurableObjectNamespace::get_by_id(
  self : DurableObjectNamespace,
  id : String,
  location_hint? : String,
) -> DurableObjectStub {
  { binding: self.binding, name: None, id: Some(id), location_hint, }
}

///|
pub async fn DurableObjectNamespace::new_unique_id(
  self : DurableObjectNamespace,
  jurisdiction? : String,
) -> String raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("jurisdiction", opt_string_json(jurisdiction))
  let resp = @runtime.host_call("do.new_unique_id", Json::object(m))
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
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("name", opt_string_json(self.name))
  m.set("id", opt_string_json(self.id))
  m.set("locationHint", opt_string_json(self.location_hint))
  m.set("method", Json::string(http_method))
  m.set("url", Json::string(url))
  m.set("headers", pairs_to_json(headers))
  let resp = @runtime.host_call("do.fetch", Json::object(m), body~)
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
pub async fn DurableObjectStub::rpc(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[Json] = [],
) -> Json raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("name", opt_string_json(self.name))
  m.set("id", opt_string_json(self.id))
  m.set("locationHint", opt_string_json(self.location_hint))
  m.set("method", Json::string(method_name))
  m.set("args", Json::array(args))
  let resp = @runtime.host_call("do.rpc", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  match obj.get("result") {
    Some(v) => v
    None => Json::null()
  }
}

///|
pub(all) struct SqlStorage {
  do_id : String
}

///|
pub async fn SqlStorage::exec(
  self : SqlStorage,
  query : String,
  params~ : Array[Json] = [],
) -> SqlStorageResult raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("query", Json::string(query))
  m.set("params", Json::array(params))
  let resp = @runtime.host_call("do.storage.sql.exec", Json::object(m))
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
    rows_read: obj_get_int_or(obj, "rowsRead", 0),
    rows_written: obj_get_int_or(obj, "rowsWritten", 0),
  }
}

///|
pub async fn SqlStorage::database_size(
  self : SqlStorage,
) -> Int64 raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  let resp = @runtime.host_call("do.storage.sql.database_size", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  match obj.get("databaseSize") {
    Some(Number(n, ..)) => n.to_int64()
    _ => 0L
  }
}

///|
pub(all) struct DurableObjectStorage {
  do_id : String
  sql : SqlStorage
}

///|
pub async fn DurableObjectStorage::get(
  self : DurableObjectStorage,
  key : String,
) -> Json? raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("key", Json::string(key))
  let resp = @runtime.host_call("do.storage.get", Json::object(m))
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
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("key", Json::string(key))
  m.set("value", value)
  let _ = @runtime.host_call("do.storage.put", Json::object(m))
  ()
}

///|
pub async fn DurableObjectStorage::delete(
  self : DurableObjectStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("key", Json::string(key))
  let resp = @runtime.host_call("do.storage.delete", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  obj_get_bool_or(obj, "deleted", false)
}

///|
pub async fn DurableObjectStorage::list(
  self : DurableObjectStorage,
  prefix? : String,
  limit? : Int32,
) -> Array[(String, Json)] raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("prefix", opt_string_json(prefix))
  m.set("limit", opt_int_json(limit))
  let resp = @runtime.host_call("do.storage.list", Json::object(m))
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
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("scheduledTime", Json::number(scheduled_time_ms.to_double()))
  let _ = @runtime.host_call("do.storage.set_alarm", Json::object(m))
  ()
}

///|
pub async fn DurableObjectStorage::get_alarm(
  self : DurableObjectStorage,
) -> Int64? raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  let resp = @runtime.host_call("do.storage.get_alarm", Json::object(m))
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
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  let _ = @runtime.host_call("do.storage.delete_alarm", Json::object(m))
  ()
}

///|
pub async fn[T] DurableObjectStorage::transaction(
  self : DurableObjectStorage,
  work : async () -> T raise Error,
) -> T raise Error {
  let _ = self
  work()
}

///|
pub(all) struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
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
  let sql : SqlStorage = { do_id, }
  let storage : DurableObjectStorage = { do_id, sql, }
  { class_name, do_id, do_name, storage, }
}

///|
priv struct DoAsyncMutex {
  mut locked : Bool
  mut waiters : Array[() -> Unit]
}

///|
let do_async_mutexes : Map[String, DoAsyncMutex] = Map([])

///|
fn do_mutex_for(do_id : String) -> DoAsyncMutex {
  match do_async_mutexes.get(do_id) {
    Some(m) => m
    None => {
      let m : DoAsyncMutex = { locked: false, waiters: [] }
      do_async_mutexes.set(do_id, m)
      m
    }
  }
}

///|
async fn[T, E : Error] do_async_suspend(
  callback : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
async fn DoAsyncMutex::acquire(self : DoAsyncMutex) -> Unit noraise {
  if !self.locked {
    self.locked = true
    return
  }
  let _ = do_async_suspend(fn(
    wake : (Unit) -> Unit,
    _fail : (Error) -> Unit,
  ) {
    self.waiters.push(fn() { wake(()) })
  }) catch {
    _ => ()
  }
}

///|
fn DoAsyncMutex::release(self : DoAsyncMutex) -> Unit {
  if self.waiters.length() > 0 {
    let next = self.waiters[0]
    let rest : Array[() -> Unit] = []
    let len = self.waiters.length()
    for i = 1; i < len; i = i + 1 {
      rest.push(self.waiters[i])
    }
    self.waiters = rest
    next()
  } else {
    self.locked = false
  }
}

///|
pub async fn DurableObjectContext::accept_websocket(
  self : DurableObjectContext,
  ws : WebSocket,
  tags~ : Array[String] = [],
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("handle", Json::number(ws.handle_id().to_double()))
  m.set("tags", string_array_to_json(tags))
  let _ = @runtime.host_call("do.accept_websocket", Json::object(m))
  ()
}

///|
pub async fn DurableObjectContext::get_websockets(
  self : DurableObjectContext,
  tag? : String,
) -> Array[WebSocket] raise @runtime.HostError {
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("tag", opt_string_json(tag))
  let resp = @runtime.host_call("do.get_websockets", Json::object(m))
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
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("handle", Json::number(ws.handle_id().to_double()))
  let resp = @runtime.host_call("do.get_tags", Json::object(m))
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
  let m = meta_map()
  m.set("doId", Json::string(self.do_id))
  m.set("request", Json::string(request))
  m.set("response", Json::string(response))
  let _ = @runtime.host_call(
    "do.set_websocket_auto_response",
    Json::object(m),
  )
  ()
}

///|
pub async fn[T] DurableObjectContext::block_concurrency_while(
  self : DurableObjectContext,
  work : async () -> T raise Error,
) -> T raise Error {
  let mutex = do_mutex_for(self.do_id)
  mutex.acquire()
  defer mutex.release()
  work()
}

///|
pub fn DurableObjectContext::wait_until(
  self : DurableObjectContext,
  work : async () -> Unit noraise,
) -> Unit {
  let _ = self
  @runtime.ExecutionContext::new(0).wait_until(work)
}

///|
fn do_response_result(resp : DurableObjectResponse) -> @runtime.EventResult {
  let (clean_headers, ws_token) = split_ws_upgrade_headers(resp.headers)
  let out = meta_map()
  out.set("status", Json::number(resp.status.to_double()))
  out.set("headers", pairs_to_json(clean_headers))
  match ws_token {
    Some(t) =>
      match @runtime.parse_int(t) {
        Some(h) =>
          if h != 0 {
            out.set("webSocketHandle", Json::number(h.to_double()))
          }
        None => ()
      }
    None => ()
  }
  { meta: @runtime.stringify_json(Json::object(out)), body: resp.body, }
}

///|
pub fn on_durable_object_fetch(
  class_name : String,
  handler : async (DurableObjectContext, DurableObjectRequest) -> DurableObjectResponse raise Error,
) -> Unit {
  @runtime.register_raw_do_fetch(class_name, async fn(payload, env) {
    let _ = env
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
  @runtime.register_raw_do_fetch(class_name, async fn(payload, env) {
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
  @runtime.register_raw_do_alarm(class_name, async fn(payload, env) {
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    handler(ctx, env)
    let out = meta_map()
    out.set("ok", Json::boolean(true))
    { meta: @runtime.stringify_json(Json::object(out)), body: b"", }
  })
}

///|
pub fn on_durable_object_rpc(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  @runtime.register_raw_do_rpc(class_name, async fn(payload, env) {
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let method_name = obj_get_string_or(obj, "method", "")
    let args : Array[Json] = match obj.get("args") {
      Some(Array(arr)) => arr
      _ => []
    }
    let result = handler(ctx, env, method_name, args)
    let out = meta_map()
    out.set("result", result)
    { meta: @runtime.stringify_json(Json::object(out)), body: b"", }
  })
}

///|
fn do_ws_ok_result() -> @runtime.EventResult {
  let out = meta_map()
  out.set("ok", Json::boolean(true))
  { meta: @runtime.stringify_json(Json::object(out)), body: b"", }
}

///|
pub fn on_durable_object_ws_message(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, WebSocketMessage) -> Unit raise Error,
) -> Unit {
  @runtime.register_raw_do_ws_message(class_name, async fn(payload, env) {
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
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, Int32, String, Bool) -> Unit raise Error,
) -> Unit {
  @runtime.register_raw_do_ws_close(class_name, async fn(payload, env) {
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
  @runtime.register_raw_do_ws_error(class_name, async fn(payload, env) {
    let obj = decode_event_meta(payload.meta)
    let ctx = do_context_from_meta(obj)
    let ws = WebSocket::from_handle(obj_get_int_or(obj, "wsHandle", 0))
    let error = obj_get_string_or(obj, "error", "")
    handler(ctx, env, ws, error)
    do_ws_ok_result()
  })
}
