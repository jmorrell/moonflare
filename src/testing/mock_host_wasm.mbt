///|
fn env_json_opt_json(obj : Map[String, Json], key : String) -> Json {
  match obj.get(key) {
    Some(v) => v
    _ => Json::null()
  }
}

///|
fn env_json_string_array(json : Json) -> Array[String] {
  let out : Array[String] = []
  match json {
    Array(arr) =>
      for item in arr {
        match item {
          String(s) => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn cache_key_of(name : String?) -> String {
  match name {
    Some(n) => n
    None => "__default__"
  }
}

///|
fn wasm_ok(meta : Map[String, Json], body~ : Bytes = b"") -> Result[@runtime.HostResponse, String] {
  Ok({
    meta: @runtime.stringify_json(Json::object(meta)),
    body,
  })
}

///|
fn r2_head_meta(stored : R2Stored, key : String) -> Map[String, Json] {
  let out : Map[String, Json] = Map([])
  out.set("key", Json::string(key))
  out.set("size", Json::number(stored.body.length().to_double()))
  out.set("etag", Json::string("etag-\{stored.body.length()}"))
  let http_meta : Map[String, Json] = Map([])
  http_meta.set("contentType", Json::string(stored.content_type))
  out.set("httpMetadata", Json::object(http_meta))
  let custom : Map[String, Json] = Map([])
  stored.custom_metadata.each(fn(k, v) { custom.set(k, Json::string(v)) })
  out.set("customMetadata", Json::object(custom))
  out
}

///|
fn d1_result_meta(
  rows : Array[Json],
  changes : Int32,
) -> Map[String, Json] {
  let out : Map[String, Json] = Map([])
  out.set("results", Json::array(rows))
  out.set("success", Json::boolean(true))
  let meta : Map[String, Json] = Map([])
  meta.set("changes", Json::number(changes.to_double()))
  meta.set("last_row_id", Json::number(0.0))
  meta.set("duration", Json::number(0.0))
  out.set("meta", Json::object(meta))
  out
}

///|
fn TestEnv::handle_mock_op(
  self : TestEnv,
  op : String,
  meta : String,
  body : Bytes,
) -> Result[@runtime.HostResponse, String] {
  let obj = env_parse_object(meta)
  match op {
    "env.var" => {
      let name = env_json_string_or(obj, "name", "")
      let out : Map[String, Json] = Map([])
      match self.vars.get(name) {
        Some(v) => out.set("value", Json::string(v))
        None => out.set("value", Json::null())
      }
      wasm_ok(out)
    }
    "kv.get" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      let typ = env_json_string_or(obj, "type", "text")
      let bytes_opt : Bytes? = match self.kv_stores.get(binding) {
        Some(store) => store.get(key)
        None => None
      }
      match bytes_opt {
        None => {
          let out : Map[String, Json] = Map([])
          out.set("found", Json::boolean(false))
          wasm_ok(out)
        }
        Some(bytes) =>
          if typ == "bytes" {
            let out : Map[String, Json] = Map([])
            out.set("found", Json::boolean(true))
            wasm_ok(out, body=bytes)
          } else if typ == "json" {
            let parsed = @runtime.parse_json(
              @runtime.decode_utf8_lossy(bytes),
            ) catch {
              _ => Json::null()
            }
            let out : Map[String, Json] = Map([])
            out.set("found", Json::boolean(true))
            out.set("value", parsed)
            wasm_ok(out)
          } else {
            let out : Map[String, Json] = Map([])
            out.set("found", Json::boolean(true))
            out.set("value", Json::string(@runtime.decode_utf8_lossy(bytes)))
            wasm_ok(out)
          }
      }
    }
    "kv.put" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      let _ = self.with_kv(binding)
      match self.kv_stores.get(binding) {
        Some(store) => store.set(key, body)
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "kv.delete" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      match self.kv_stores.get(binding) {
        Some(store) => store.remove(key)
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "kv.list" => {
      let binding = env_json_string_or(obj, "binding", "")
      let prefix = env_json_string_or(obj, "prefix", "")
      let limit = match obj.get("limit") {
        Some(Number(n, ..)) => n.to_int()
        _ => 1000
      }
      let keys : Array[Json] = []
      match self.kv_stores.get(binding) {
        Some(store) =>
          store.each(fn(k, _v) {
            if k.has_prefix(prefix) && keys.length() < limit {
              let item : Map[String, Json] = Map([])
              item.set("name", Json::string(k))
              item.set("expiration", Json::null())
              item.set("metadata", Json::null())
              keys.push(Json::object(item))
            }
          })
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("keys", Json::array(keys))
      out.set("list_complete", Json::boolean(true))
      out.set("cursor", Json::null())
      wasm_ok(out)
    }
    "r2.get" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      let stored_opt : R2Stored? = match self.r2_stores.get(binding) {
        Some(store) => store.get(key)
        None => None
      }
      match stored_opt {
        None => {
          let out : Map[String, Json] = Map([])
          out.set("found", Json::boolean(false))
          wasm_ok(out)
        }
        Some(stored) => {
          let out = r2_head_meta(stored, key)
          out.set("found", Json::boolean(true))
          wasm_ok(out, body=stored.body)
        }
      }
    }
    "r2.put" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      let content_type = match obj.get("httpMetadata") {
        Some(Object(hm)) => env_json_string_or(hm, "contentType", "application/octet-stream")
        _ => "application/octet-stream"
      }
      let custom : Map[String, String] = Map([])
      match obj.get("customMetadata") {
        Some(Object(cm)) =>
          cm.each(fn(k, v) {
            match v {
              String(s) => custom.set(k, s)
              _ => ()
            }
          })
        _ => ()
      }
      let _ = self.with_r2(binding)
      let stored : R2Stored = { body, content_type, custom_metadata: custom }
      match self.r2_stores.get(binding) {
        Some(store) => store.set(key, stored)
        None => ()
      }
      wasm_ok(r2_head_meta(stored, key))
    }
    "r2.head" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      let stored_opt : R2Stored? = match self.r2_stores.get(binding) {
        Some(store) => store.get(key)
        None => None
      }
      match stored_opt {
        None => {
          let out : Map[String, Json] = Map([])
          out.set("found", Json::boolean(false))
          wasm_ok(out)
        }
        Some(stored) => {
          let out = r2_head_meta(stored, key)
          out.set("found", Json::boolean(true))
          wasm_ok(out)
        }
      }
    }
    "r2.delete" => {
      let binding = env_json_string_or(obj, "binding", "")
      let keys = match obj.get("keys") {
        Some(j) => env_json_string_array(j)
        None => []
      }
      match self.r2_stores.get(binding) {
        Some(store) =>
          for key in keys {
            store.remove(key)
          }
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "r2.list" => {
      let binding = env_json_string_or(obj, "binding", "")
      let prefix = env_json_string_or(obj, "prefix", "")
      let delimiter = env_json_string_or(obj, "delimiter", "")
      let limit = match obj.get("limit") {
        Some(Number(n, ..)) => n.to_int()
        _ => 1000
      }
      let objects : Array[Json] = []
      let delimited : Array[Json] = []
      match self.r2_stores.get(binding) {
        Some(store) =>
          store.each(fn(k, stored) {
            if k.has_prefix(prefix) && objects.length() < limit {
              if delimiter.length() > 0 {
                let rest = k[prefix.length():].to_owned()
                match rest.find(delimiter) {
                  Some(idx) => {
                    let dp = prefix + rest[:idx].to_owned() + delimiter
                    let mut exists = false
                    for d in delimited {
                      match d {
                        String(s) => if s == dp { exists = true }
                        _ => ()
                      }
                    }
                    if !exists {
                      delimited.push(Json::string(dp))
                    }
                  }
                  None => objects.push(Json::object(r2_head_meta(stored, k)))
                }
              } else {
                objects.push(Json::object(r2_head_meta(stored, k)))
              }
            }
          })
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("objects", Json::array(objects))
      out.set("truncated", Json::boolean(false))
      out.set("cursor", Json::null())
      out.set("delimitedPrefixes", Json::array(delimited))
      wasm_ok(out)
    }
    "d1.all" => {
      let binding = env_json_string_or(obj, "binding", "")
      let sql = env_json_string_or(obj, "sql", "")
      let params = match obj.get("params") {
        Some(j) => env_json_array(j)
        None => []
      }
      let rows = self.call_d1_mock(binding, sql, params)
      wasm_ok(d1_result_meta(rows, 0))
    }
    "d1.first" => {
      let binding = env_json_string_or(obj, "binding", "")
      let sql = env_json_string_or(obj, "sql", "")
      let params = match obj.get("params") {
        Some(j) => env_json_array(j)
        None => []
      }
      let rows = self.call_d1_mock(binding, sql, params)
      let out : Map[String, Json] = Map([])
      if rows.length() == 0 {
        out.set("found", Json::boolean(false))
      } else {
        let row = rows[0]
        let result = match obj.get("column") {
          Some(String(col)) =>
            match row {
              Object(row_obj) =>
                match row_obj.get(col) {
                  Some(v) => v
                  None => Json::null()
                }
              _ => row
            }
          _ => row
        }
        out.set("found", Json::boolean(true))
        out.set("result", result)
      }
      wasm_ok(out)
    }
    "d1.run" => {
      let binding = env_json_string_or(obj, "binding", "")
      let sql = env_json_string_or(obj, "sql", "")
      let params = match obj.get("params") {
        Some(j) => env_json_array(j)
        None => []
      }
      let rows = self.call_d1_mock(binding, sql, params)
      wasm_ok(d1_result_meta(rows, rows.length()))
    }
    "d1.exec" => {
      let binding = env_json_string_or(obj, "binding", "")
      let sql = env_json_string_or(obj, "sql", "")
      let rows = self.call_d1_mock(binding, sql, [])
      let out : Map[String, Json] = Map([])
      out.set("count", Json::number(rows.length().to_double()))
      out.set("duration", Json::number(0.0))
      wasm_ok(out)
    }
    "d1.batch" => {
      let binding = env_json_string_or(obj, "binding", "")
      let results : Array[Json] = []
      match obj.get("statements") {
        Some(Array(stmts)) =>
          for stmt in stmts {
            match stmt {
              Object(stmt_obj) => {
                let sql = env_json_string_or(stmt_obj, "sql", "")
                let params = match stmt_obj.get("params") {
                  Some(j) => env_json_array(j)
                  None => []
                }
                let rows = self.call_d1_mock(binding, sql, params)
                results.push(Json::object(d1_result_meta(rows, 0)))
              }
              _ => ()
            }
          }
        _ => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("results", Json::array(results))
      wasm_ok(out)
    }
    "do.storage.get" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      let out : Map[String, Json] = Map([])
      match self.do_storage.get(do_id) {
        Some(store) =>
          match store.get(key) {
            Some(value) => {
              out.set("found", Json::boolean(true))
              out.set("value", value)
            }
            None => out.set("found", Json::boolean(false))
          }
        None => out.set("found", Json::boolean(false))
      }
      wasm_ok(out)
    }
    "do.storage.put" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      let _ = self.with_do_storage(do_id)
      match self.do_storage.get(do_id) {
        Some(store) => store.set(key, env_json_opt_json(obj, "value"))
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "do.storage.delete" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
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
      let out : Map[String, Json] = Map([])
      out.set("deleted", Json::boolean(deleted))
      wasm_ok(out)
    }
    "do.storage.list" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let prefix = env_json_string_or(obj, "prefix", "")
      let limit = match obj.get("limit") {
        Some(Number(n, ..)) => n.to_int()
        _ => 1000
      }
      let entries : Array[Json] = []
      match self.do_storage.get(do_id) {
        Some(store) =>
          store.each(fn(k, v) {
            if k.has_prefix(prefix) && entries.length() < limit {
              entries.push(Json::array([Json::string(k), v]))
            }
          })
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("entries", Json::array(entries))
      wasm_ok(out)
    }
    "do.storage.set_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      match obj.get("scheduledTime") {
        Some(Number(n, ..)) => self.do_alarms.set(do_id, n.to_int64())
        _ => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "do.storage.get_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let out : Map[String, Json] = Map([])
      match self.do_alarms.get(do_id) {
        Some(ms) => out.set("alarm", Json::number(ms.to_double()))
        None => out.set("alarm", Json::null())
      }
      wasm_ok(out)
    }
    "do.storage.delete_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      self.do_alarms.remove(do_id)
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "do.storage.sql.exec" => {
      let out : Map[String, Json] = Map([])
      out.set("rows", Json::array([]))
      out.set("columnNames", Json::array([]))
      out.set("rowsRead", Json::number(0.0))
      out.set("rowsWritten", Json::number(0.0))
      wasm_ok(out)
    }
    "do.storage.sql.database_size" => {
      let out : Map[String, Json] = Map([])
      out.set("databaseSize", Json::number(0.0))
      wasm_ok(out)
    }
    "queue.send" => {
      let binding = env_json_string_or(obj, "binding", "")
      let _ = self.with_queue(binding)
      match self.queue_sent.get(binding) {
        Some(messages) => {
          match obj.get("body") {
            Some(v) => messages.push(v)
            None => messages.push(Json::null())
          }
        }
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "queue.send_batch" => {
      let binding = env_json_string_or(obj, "binding", "")
      let _ = self.with_queue(binding)
      match self.queue_sent.get(binding) {
        Some(messages) =>
          match obj.get("messages") {
            Some(Array(msgs)) =>
              for msg in msgs {
                match msg {
                  Object(item) => {
                    match item.get("body") {
                      Some(v) => messages.push(v)
                      None => messages.push(Json::null())
                    }
                  }
                  _ => ()
                }
              }
            _ => ()
          }
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "fetch" => {
      let url = env_json_string_or(obj, "url", "")
      let http_method = env_json_string_or(obj, "method", "GET")
      let headers = match obj.get("headers") {
        Some(j) => env_json_pairs(j)
        None => []
      }
      let (status, resp_headers, resp_body) = self.call_fetch_mock(
        url,
        http_method,
        headers,
        body,
      )
      let out : Map[String, Json] = Map([])
      out.set("status", Json::number(status.to_double()))
      out.set("headers", env_pairs_json(resp_headers))
      wasm_ok(out, body=resp_body)
    }
    "cache.open" => {
      let name = match obj.get("name") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let key = cache_key_of(name)
      if !self.cache_entries.contains(key) {
        self.cache_entries.set(key, Map([]))
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "cache.put" => {
      let name = match obj.get("name") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let url = env_json_string_or(obj, "url", "")
      let status = match obj.get("status") {
        Some(Number(n, ..)) => n.to_int()
        _ => 200
      }
      let headers = match obj.get("headers") {
        Some(j) => env_json_pairs(j)
        None => []
      }
      let key = cache_key_of(name)
      if !self.cache_entries.contains(key) {
        self.cache_entries.set(key, Map([]))
      }
      match self.cache_entries.get(key) {
        Some(store) => store.set(url, (status, headers, body))
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "cache.match" => {
      let name = match obj.get("name") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let url = env_json_string_or(obj, "url", "")
      let key = cache_key_of(name)
      let entry_opt : (Int32, Array[(String, String)], Bytes)? = match self.cache_entries.get(key) {
        Some(store) => store.get(url)
        None => None
      }
      match entry_opt {
        None => {
          let out : Map[String, Json] = Map([])
          out.set("found", Json::boolean(false))
          wasm_ok(out)
        }
        Some(entry) => {
          let (status, headers, entry_body) = entry
          let out : Map[String, Json] = Map([])
          out.set("found", Json::boolean(true))
          out.set("status", Json::number(status.to_double()))
          out.set("headers", env_pairs_json(headers))
          wasm_ok(out, body=entry_body)
        }
      }
    }
    "cache.delete" => {
      let name = match obj.get("name") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let url = env_json_string_or(obj, "url", "")
      let key = cache_key_of(name)
      let deleted = match self.cache_entries.get(key) {
        Some(store) =>
          if store.contains(url) {
            store.remove(url)
            true
          } else {
            false
          }
        None => false
      }
      let out : Map[String, Json] = Map([])
      out.set("deleted", Json::boolean(deleted))
      wasm_ok(out)
    }
    "ctx.wait_until_start" | "ctx.wait_until_end" | "ctx.pass_through_on_exception" => {
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    _ => Err("Unsupported TestEnv mock host op: \{op}")
  }
}

///|
let test_host_stack : Array[
  (String, String, Bytes) -> Result[@runtime.HostResponse, String],
] = []

///|
/// Run async Worker code against this in-memory TestEnv on Wasm/WasmGC.
pub fn TestEnv::run(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let handler = fn(op, meta, body) { self.handle_mock_op(op, meta, body) }
  test_host_stack.push(handler)
  @runtime.set_mock_host(Some(handler))
  let err_msg : Ref[String?] = { val: None }
  @runtime.run_async_for_test(async fn() noraise {
    try {
      let env = @runtime.Env::new()
      let ctx = @runtime.ExecutionContext::new(1)
      work(env, ctx)
    } catch {
      err => err_msg.val = Some("\{err}")
    }
  })
  let _ = test_host_stack.pop()
  match test_host_stack.last() {
    Some(previous) => @runtime.set_mock_host(Some(previous))
    None => @runtime.set_mock_host(None)
  }
  match err_msg.val {
    Some(msg) => raise @runtime.HostError(msg)
    None => ()
  }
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
