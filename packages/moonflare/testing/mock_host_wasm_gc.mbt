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
  obj.get(key).unwrap_or(Json::null())
}

///|
fn wasm_ok(
  meta : Json,
  body~ : Bytes = b"",
) -> Result[@transport.TransportResponse, String] {
  Ok({ meta: @runtime.stringify_json(meta), body })
}

///|
fn unconfigured_binding(kind : String, name : String) -> String {
  "No \{kind} binding '\{name}' configured in TestEnv (register it via TestEnv::with_do_storage first)"
}

///|
fn mock_b64_decode_to_json_array(raw : String) -> Json {
  let bytes = mock_b64_decode(raw)
  let out : Array[Json] = Array(capacity=bytes.length())
  for i = 0; i < bytes.length(); i = i + 1 {
    out.push(Json::number(bytes[i].to_int().to_double()))
  }
  Json::array(out)
}

///|
fn mock_unwrap_sql_wire_param(param : Json) -> Json {
  match param {
    Null => Json::null()
    Object(m) =>
      match m.get("$t") {
        Some(String("i")) =>
          match m.get("v") {
            Some(String(s)) =>
              match mock_parse_i64(s) {
                Some(i) => Json::number(i.to_double())
                None => Json::number(0.0)
              }
            Some(Number(n, ..)) => Json::number(n)
            _ => Json::number(0.0)
          }
        Some(String("r")) =>
          match m.get("v") {
            Some(Number(n, ..)) => Json::number(n)
            _ => Json::number(0.0)
          }
        Some(String("s")) =>
          match m.get("v") {
            Some(String(s)) => Json::string(s)
            _ => Json::string("")
          }
        Some(String("b")) =>
          match m.get("v") {
            Some(String(b64)) => mock_b64_decode_to_json_array(b64)
            _ => Json::array([])
          }
        Some(String("n")) => Json::null()
        _ => param
      }
    other => other
  }
}

///|
fn mock_encode_sql_wire_cell(cell : Json) -> Json {
  match @bindings.SqlValue::from_json(cell) {
    @bindings.SqlValue::Null => Json::null()
    @bindings.SqlValue::Int(i) =>
      { "$t": Json::string("i"), "v": Json::string(i.to_string()) }
    @bindings.SqlValue::Real(r) =>
      { "$t": Json::string("r"), "v": Json::number(r) }
    @bindings.SqlValue::Text(s) =>
      { "$t": Json::string("s"), "v": Json::string(s) }
    @bindings.SqlValue::Blob(_) => Json::null()
  }
}

///|
fn sql_column_names(rows : Array[Json]) -> Array[String] {
  let out : Array[String] = []
  if rows.length() > 0 {
    match rows[0] {
      Object(obj) => obj.each(fn(k, _v) { out.push(k) })
      _ => ()
    }
  }
  out
}

///|
fn wait_until_meta(obj : Map[String, Json]) -> (Int, Int, Int) {
  let task_id = match obj.get("taskId") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  let bg_id = match obj.get("bgId") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  let token = match obj.get("token") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  (task_id, bg_id, token)
}

///|
fn mock_opt_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn mock_opt_bool(obj : Map[String, Json], key : String) -> Bool? {
  match obj.get(key) {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
}

///|
fn mock_opt_int(obj : Map[String, Json], key : String) -> Int? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn mock_structured_kind_name(v : @bindings.StructuredValue) -> String {
  match v {
    @bindings.StructuredValue::Null => "null"
    @bindings.StructuredValue::Bool(_) => "boolean"
    @bindings.StructuredValue::Int64(_) => "bigint"
    @bindings.StructuredValue::Number(_) => "number"
    @bindings.StructuredValue::String(_) => "string"
    @bindings.StructuredValue::Bytes(_) => "Uint8Array"
    @bindings.StructuredValue::Date(_) => "Date"
    @bindings.StructuredValue::Array(_) => "Array"
    @bindings.StructuredValue::Object(_) => "Object"
    @bindings.StructuredValue::Map(_) => "Map"
    @bindings.StructuredValue::Set(_) => "Set"
  }
}

///|
fn TestEnv::handle_mock_op(
  self : TestEnv,
  op : String,
  meta : String,
  body : Bytes,
  scope_id : Int,
  pending_wait_until : Map[Int, Int],
) -> Result[@transport.TransportResponse, String] {
  let obj = env_parse_object(meta)
  match op {
    "env.var" => {
      let name = env_json_string_or(obj, "name", "")
      let value : Json = match self.vars.get(name) {
        Some(v) => Json::string(v)
        None => Json::null()
      }
      wasm_ok({ "value": value })
    }
    "core.now" => wasm_ok({ "now": 1700000000000.0 })
    "core.sleep" | "core.log" | "core.trace_route" => wasm_ok({ "ok": true })
    "do.storage.get" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(sv) =>
              match mock_structured_to_strict_json(sv) {
                Ok(value) => wasm_ok({ "found": true, "value": value })
                Err(e) => Err(e)
              }
            None => wasm_ok({ "found": false })
          }
        None => wasm_ok({ "found": false })
      }
    }
    "do.storage.put" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          store.set(
            key,
            @bindings.StructuredValue::from_json(
              env_json_opt_json(obj, "value"),
            ),
          )
        None => ()
      }
      wasm_ok({ "ok": true })
    }
    "do.storage.get_bytes" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(@bindings.StructuredValue::Bytes(b)) =>
              wasm_ok({ "found": true }, body=b)
            Some(other) =>
              Err(
                "DurableObjectStorage::get_bytes(\"\{key}\") expected binary value (Uint8Array/ArrayBuffer), got \{mock_structured_kind_name(other)}",
              )
            None => wasm_ok({ "found": false })
          }
        None => wasm_ok({ "found": false })
      }
    }
    "do.storage.put_bytes" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) => store.set(key, @bindings.StructuredValue::Bytes(body))
        None => ()
      }
      wasm_ok({ "ok": true })
    }
    "do.storage.get_structured" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(sv) =>
              wasm_ok({
                "found": true,
                "value": mock_structured_to_wire_json(sv),
              })
            None => wasm_ok({ "found": false })
          }
        None => wasm_ok({ "found": false })
      }
    }
    "do.storage.put_structured" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let sv = match
        mock_structured_from_wire_json(env_json_opt_json(obj, "value")) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      match self.do_storage.get(do_id) {
        Some(store) => store.set(key, sv)
        None => ()
      }
      wasm_ok({ "ok": true })
    }
    "do.storage.delete" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let deleted = match self.do_storage.get(do_id) {
        Some(store) =>
          if store.contains(key) {
            store.remove(key)
            true
          } else {
            false
          }
        None => false
      }
      wasm_ok({ "deleted": deleted })
    }
    "do.storage.list" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let pairs = match
        self.do_storage_list_structured(
          do_id,
          prefix?=mock_opt_string(obj, "prefix"),
          start?=mock_opt_string(obj, "start"),
          start_after?=mock_opt_string(obj, "startAfter"),
          end?=mock_opt_string(obj, "end"),
          reverse?=mock_opt_bool(obj, "reverse"),
          limit?=mock_opt_int(obj, "limit"),
        ) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      let entries : Array[Json] = []
      for pair in pairs {
        match mock_structured_to_strict_json(pair.1) {
          Ok(j) => entries.push(Json::array([Json::string(pair.0), j]))
          Err(e) => return Err(e)
        }
      }
      wasm_ok({ "entries": Json::array(entries) })
    }
    "do.storage.set_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match obj.get("scheduledTime") {
        Some(Number(n, ..)) => self.do_alarms.set(do_id, n.to_int64())
        _ => ()
      }
      wasm_ok({ "ok": true })
    }
    "do.storage.get_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let alarm : Json = match self.do_alarms.get(do_id) {
        Some(ms) => Json::number(ms.to_double())
        None => Json::null()
      }
      wasm_ok({ "alarm": alarm })
    }
    "do.storage.delete_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      self.do_alarms.remove(do_id)
      wasm_ok({ "ok": true })
    }
    "do.storage.sql.exec" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let query = env_json_string_or(obj, "query", "")
      let params = match obj.get("params") {
        Some(j) => env_json_array(j)
        None => []
      }
      match self.call_sql_mock(query, params) {
        Some(rows) => {
          let cols : Array[Json] = []
          for c in sql_column_names(rows) {
            cols.push(Json::string(c))
          }
          wasm_ok({
            "rows": Json::array(rows),
            "columnNames": Json::array(cols),
            "rowsRead": rows.length(),
            "rowsWritten": 0,
          })
        }
        None =>
          Err(
            "No SQL mock configured for query: \{query} (call TestEnv::with_sql_rows / with_sql_handler)",
          )
      }
    }
    "do.storage.sql.exec_raw" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let query = env_json_string_or(obj, "query", "")
      let raw_params = match obj.get("params") {
        Some(j) => env_json_array(j)
        None => []
      }
      let params : Array[Json] = []
      for p in raw_params {
        params.push(mock_unwrap_sql_wire_param(p))
      }
      match self.call_sql_mock(query, params) {
        Some(rows) => {
          let col_names = sql_column_names(rows)
          let cols : Array[Json] = []
          for c in col_names {
            cols.push(Json::string(c))
          }
          let raw_rows : Array[Json] = []
          for row in rows {
            match row {
              Array(cells) => {
                let encoded : Array[Json] = []
                for c in cells {
                  encoded.push(mock_encode_sql_wire_cell(c))
                }
                raw_rows.push(Json::array(encoded))
              }
              Object(m) => {
                let encoded : Array[Json] = []
                for c in col_names {
                  encoded.push(
                    mock_encode_sql_wire_cell(m.get(c).unwrap_or(Json::null())),
                  )
                }
                raw_rows.push(Json::array(encoded))
              }
              other =>
                raw_rows.push(Json::array([mock_encode_sql_wire_cell(other)]))
            }
          }
          wasm_ok({
            "rows": Json::array(raw_rows),
            "columnNames": Json::array(cols),
            "rowsRead": rows.length(),
            "rowsWritten": 0,
          })
        }
        None =>
          Err(
            "No SQL mock configured for query: \{query} (call TestEnv::with_sql_rows / with_sql_handler)",
          )
      }
    }
    "do.storage.sql.database_size" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      wasm_ok({ "databaseSize": 0 })
    }
    "do.storage.kv.get" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(sv) =>
              match mock_structured_to_strict_json(sv) {
                Ok(v) => wasm_ok({ "found": true, "value": v })
                Err(e) => Err(e)
              }
            None => wasm_ok({ "found": false })
          }
        None => wasm_ok({ "found": false })
      }
    }
    "do.storage.kv.put" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let value = obj.get("value").unwrap_or(Json::null())
      self.do_storage_put(do_id, key, value)
      wasm_ok({ "ok": true })
    }
    "do.storage.kv.get_bytes" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(@bindings.StructuredValue::Bytes(b)) =>
              wasm_ok({ "found": true }, body=b)
            Some(other) =>
              Err(
                "SyncKvStorage::get_bytes(\"\{key}\") expected binary value (Uint8Array/ArrayBuffer), got \{mock_structured_kind_name(other)}",
              )
            None => wasm_ok({ "found": false })
          }
        None => wasm_ok({ "found": false })
      }
    }
    "do.storage.kv.put_bytes" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) => store.set(key, @bindings.StructuredValue::Bytes(body))
        None => ()
      }
      wasm_ok({ "ok": true })
    }
    "do.storage.kv.get_structured" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(sv) =>
              wasm_ok({
                "found": true,
                "value": mock_structured_to_wire_json(sv),
              })
            None => wasm_ok({ "found": false })
          }
        None => wasm_ok({ "found": false })
      }
    }
    "do.storage.kv.put_structured" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let sv = match
        mock_structured_from_wire_json(env_json_opt_json(obj, "value")) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      match self.do_storage.get(do_id) {
        Some(store) => store.set(key, sv)
        None => ()
      }
      wasm_ok({ "ok": true })
    }
    "do.storage.kv.delete" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      wasm_ok({ "deleted": self.do_storage_delete(do_id, key) })
    }
    "do.storage.kv.list" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let pairs = match
        self.do_storage_list_structured(
          do_id,
          prefix?=mock_opt_string(obj, "prefix"),
          start?=mock_opt_string(obj, "start"),
          start_after?=mock_opt_string(obj, "startAfter"),
          end?=mock_opt_string(obj, "end"),
          reverse?=mock_opt_bool(obj, "reverse"),
          limit?=mock_opt_int(obj, "limit"),
        ) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      let entries : Array[Json] = []
      for pair in pairs {
        match mock_structured_to_strict_json(pair.1) {
          Ok(j) => entries.push(Json::array([Json::string(pair.0), j]))
          Err(e) => return Err(e)
        }
      }
      wasm_ok({ "entries": Json::array(entries) })
    }
    "do.storage.transaction_sync" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let cb_id = match obj.get("cbId") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      let snapshot : Array[(String, @bindings.StructuredValue)] = match
        self.do_storage_list_structured(do_id) {
        Ok(p) => p
        Err(_) => []
      }
      let rc = @transport.run_sync_callback(cb_id)
      if rc == 0 {
        self.do_storage_delete_all(do_id)
        match self.do_storage.get(do_id) {
          Some(store) =>
            for pair in snapshot {
              store.set(pair.0, pair.1)
            }
          None => ()
        }
        wasm_ok({ "committed": false })
      } else {
        wasm_ok({ "committed": true })
      }
    }
    "do.block_concurrency_while_begin" => wasm_ok({ "gateId": 0 })
    "do.block_concurrency_while_end" => wasm_ok({ "ok": true })
    "fetch" => {
      let url = env_json_string_or(obj, "url", "")
      let http_method = env_json_string_or(obj, "method", "GET").to_upper()
      let headers = match obj.get("headers") {
        Some(j) => env_json_pairs(j)
        None => []
      }
      let req_body = if http_method == "GET" || http_method == "HEAD" {
        b""
      } else {
        body
      }
      let (status, resp_headers, resp_body) = self.call_fetch_mock(
        url,
        http_method,
        headers,
        req_body,
      )
      wasm_ok(
        { "status": status, "headers": env_pairs_json(resp_headers) },
        body=resp_body,
      )
    }
    "ctx.wait_until_start" => {
      let (task_id, bg_id, _token) = wait_until_meta(obj)
      if task_id != 0 && task_id != scope_id {
        return Err(
          "Stale ctx.wait_until_start from exited TestEnv scope (taskId=\{task_id}, active=\{scope_id})",
        )
      }
      let token = alloc_wasm_bg_token()
      pending_wait_until.set(token, bg_id)
      wasm_ok({ "ok": true, "token": token })
    }
    "ctx.wait_until_end" => {
      let (task_id, _bg_id, token) = wait_until_meta(obj)
      if task_id != 0 && task_id != scope_id {
        return Err(
          "Stale ctx.wait_until_end from exited TestEnv scope (taskId=\{task_id}, active=\{scope_id})",
        )
      }
      if token == 0 || !pending_wait_until.contains(token) {
        return Err(
          "Stale ctx.wait_until_end for unknown or cancelled task (token=\{token})",
        )
      }
      pending_wait_until.remove(token)
      wasm_ok({ "ok": true })
    }
    "ctx.pass_through_on_exception" => {
      let (task_id, _bg_id, _token) = wait_until_meta(obj)
      if task_id != scope_id {
        return Err(
          "Stale ctx.pass_through_on_exception from exited TestEnv scope (taskId=\{task_id}, active=\{scope_id})",
        )
      }
      wasm_ok({ "ok": true })
    }
    _ => Err("Unsupported TestEnv mock host op: \{op}")
  }
}

///|
/// Active TestEnv scope depth (0 = none). Guards against overlapping /
/// concurrent scopes that would clobber each other's mock host.
let wasm_scope_depth : Ref[Int] = { val: 0 }

///|
/// Nonzero while a `run_async` scope is active. Async scopes must not overlap
/// or nest (they interleave at `await` points and would clobber the host).
let wasm_async_depth : Ref[Int] = { val: 0 }

///|
/// Currently active TestEnv scope ID (0 when no scope is active), used to bind
/// `TestEnv::do_context` handles to the scope that created them.
let wasm_active_scope_id : Ref[Int] = { val: 0 }

///|
/// Monotonic scope ID allocated for each `TestEnv::run` / `TestEnv::run_async`
/// scope so stale `ExecutionContext` / `DurableObjectContext` handles from
/// exited scopes cannot match a later scope's `taskId`.
let wasm_next_scope_id : Ref[Int] = { val: 1 }

///|
fn alloc_wasm_scope_id() -> Int {
  let id = wasm_next_scope_id.val
  wasm_next_scope_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
/// Monotonic, never-reset background task token returned by
/// `ctx.wait_until_start` and echoed by `ctx.wait_until_end`. Prevents reused
/// `@runtime` `bg_id`s after `@runtime.reset_runtime_for_test()` from removing
/// a later scope's pending DO or Worker background task entry.
let wasm_next_bg_token : Ref[Int] = { val: 1 }

///|
fn alloc_wasm_bg_token() -> Int {
  let id = wasm_next_bg_token.val
  wasm_next_bg_token.val = if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
fn cancel_pending_wait_until(pending_wait_until : Map[Int, Int]) -> Unit {
  pending_wait_until.each(fn(_token, bg_id) {
    if bg_id != 0 {
      @transport.cancel_task(bg_id)
    }
  })
}

///|
/// Run async Worker code against this in-memory TestEnv on Wasm/WasmGC.
///
/// Isolation contract on Wasm/WasmGC:
/// - All suspended `@runtime.host_call` operations spawned inside `ctx.wait_until`
///   / `do_ctx.wait_until` are cancelled via `@transport.cancel_task(bg_id)` when
///   the scope exits.
/// - Stale `ExecutionContext` and `TestEnv::do_context` handles from exited
///   scopes are rejected at `ctx.wait_until_start` (returning immediately before
///   the callback executes) and `ctx.pass_through_on_exception`, and stale
///   `ctx.wait_until_end` completions are rejected via monotonic per-task tokens.
/// - Note: independently captured raw `%async.suspend` continuations that bypass
///   `@runtime` and are manually invoked synchronously inside a later scope run
///   on that later scope's call stack and cannot be intercepted before their
///   next host call.
pub fn TestEnv::run(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  if wasm_async_depth.val > 0 {
    raise @runtime.HostError(
      "TestEnv::run cannot start while a TestEnv::run_async scope is active",
    )
  }
  wasm_scope_depth.val += 1
  defer {
    wasm_scope_depth.val -= 1
  }
  let scope_id = alloc_wasm_scope_id()
  let prev_scope_id = wasm_active_scope_id.val
  wasm_active_scope_id.val = scope_id
  let pending_wait_until : Map[Int, Int] = Map([])
  let handler = fn(op, meta, body) {
    self.handle_mock_op(op, meta, body, scope_id, pending_wait_until)
  }
  let prev_handler = @transport.exchange_mock_host(Some(handler))
  defer {
    wasm_active_scope_id.val = prev_scope_id
    cancel_pending_wait_until(pending_wait_until)
    let _ = @transport.exchange_mock_host(prev_handler)
  }
  let work_err : Ref[Error?] = { val: None }
  let completed : Ref[Bool] = { val: false }
  @transport.run_async(async fn() noraise {
    try {
      let env = @runtime.Env::new()
      let ctx = @runtime.ExecutionContext::new(scope_id)
      work(env, ctx)
      completed.val = true
    } catch {
      err => work_err.val = Some(err)
    }
  })
  match work_err.val {
    Some(err) => raise err
    None => ()
  }
  if pending_wait_until.length() > 0 {
    raise @runtime.HostError(
      "TestEnv: unresolved ctx.wait_until background task(s) still pending",
    )
  }
  if !completed.val {
    raise @runtime.HostError(
      "TestEnv::run detected unresolved async work (a suspended continuation). Use TestEnv::run_async for genuinely async test blocks.",
    )
  }
}

///|
/// Run async Worker code with a genuinely awaited async block (Wasm/WasmGC).
/// The in-memory mock host is synchronous, so this behaves like `run` (with the
/// same Wasm/WasmGC scope isolation contract) while participating in an outer
/// async context (e.g. an `async test`).
pub async fn TestEnv::run_async(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  if wasm_scope_depth.val > 0 {
    raise @runtime.HostError(
      "TestEnv::run_async cannot start while another TestEnv scope is active (overlapping / concurrent scopes are not supported)",
    )
  }
  wasm_scope_depth.val += 1
  wasm_async_depth.val += 1
  defer {
    wasm_async_depth.val -= 1
    wasm_scope_depth.val -= 1
  }
  let scope_id = alloc_wasm_scope_id()
  let prev_scope_id = wasm_active_scope_id.val
  wasm_active_scope_id.val = scope_id
  let pending_wait_until : Map[Int, Int] = Map([])
  let handler = fn(op, meta, body) {
    self.handle_mock_op(op, meta, body, scope_id, pending_wait_until)
  }
  let prev_handler = @transport.exchange_mock_host(Some(handler))
  defer {
    wasm_active_scope_id.val = prev_scope_id
    cancel_pending_wait_until(pending_wait_until)
    let _ = @transport.exchange_mock_host(prev_handler)
  }
  let env = @runtime.Env::new()
  let ctx = @runtime.ExecutionContext::new(scope_id)
  let work_err : Ref[Error?] = { val: None }
  work(env, ctx) catch {
    err => work_err.val = Some(err)
  }
  match work_err.val {
    Some(err) => raise err
    None => ()
  }
  if pending_wait_until.length() > 0 {
    raise @runtime.HostError(
      "TestEnv: unresolved ctx.wait_until background task(s) still pending",
    )
  }
}

///|
/// Construct a real `@bindings.DurableObjectContext` for this TestEnv on
/// Wasm/WasmGC. The returned context is bound to the currently active
/// `run` / `run_async` scope so stale `do_ctx.wait_until(...)` calls after
/// scope exit are rejected cleanly.
pub fn TestEnv::do_context(
  self : TestEnv,
  env : @runtime.Env,
  do_id : String,
  class_name~ : String = "TestDO",
  do_name~ : String? = None,
) -> @bindings.DurableObjectContext {
  let _ = (self, env)
  let bound_task_id = if wasm_active_scope_id.val > 0 {
    wasm_active_scope_id.val
  } else {
    -1
  }
  @bindings.DurableObjectContext::from_id(
    class_name,
    do_id,
    do_name~,
    task_id=bound_task_id,
  )
}

///|
/// Dispatch a single HTTP request through a Worker handler using this TestEnv.
pub fn TestEnv::dispatch_request(
  self : TestEnv,
  handler : async (
    @http.Request,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> @http.Response raise Error,
  req : @http.Request,
) -> @http.Response raise Error {
  let response : Ref[@http.Response?] = { val: None }
  self.run(async fn(env, ctx) {
    let resp = handler(req, env, ctx)
    response.val = Some(resp)
  })
  match response.val {
    Some(resp) => resp
    None =>
      raise @runtime.HostError("TestEnv handler did not return a response")
  }
}
