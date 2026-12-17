///|
fn env_json_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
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
fn unconfigured_binding(kind : String, name : String) -> String {
  "No \{kind} binding '\{name}' configured in TestEnv (register it via TestEnv::with_kv / with_r2 / with_d1 / with_queue / with_do_storage first)"
}

///|
fn bytes_slice(bytes : Bytes, start : Int32, length : Int32) -> Bytes {
  let len = bytes.length()
  let mut s = start
  if s < 0 {
    s = 0
  }
  if s > len {
    s = len
  }
  let remaining = len - s
  let end = if length < 0 || length >= remaining { len } else { s + length }
  let buf : FixedArray[Byte] = FixedArray::make(end - s, b'\x00')
  for i = s; i < end; i = i + 1 {
    buf[i - s] = bytes[i]
  }
  Bytes::from_array(buf[:])
}

///|
/// Deterministic 32-bit FNV-1a content-hash ETag matching JS `H.r2Etag`:
/// `"etag-<byte_length>-<8-char-hex>"`.
fn r2_etag_bytes(bytes : Bytes) -> String {
  let mut h : UInt = 0x811c9dc5U
  for i = 0; i < bytes.length(); i = i + 1 {
    h = h ^ bytes[i].to_uint()
    h = h * 0x01000193U
  }
  let hex_digits : FixedArray[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let buf = StringBuilder()
  buf.write_string("etag-")
  buf.write_string(bytes.length().to_string())
  buf.write_char('-')
  for shift = 28; shift >= 0; shift = shift - 4 {
    let nibble = ((h >> shift) & 0xfU).reinterpret_as_int()
    buf.write_char(hex_digits[nibble])
  }
  buf.to_string()
}

///|
fn r2_etag(stored : R2Stored) -> String {
  r2_etag_bytes(stored.body)
}

///|
fn r2_head_meta(stored : R2Stored, key : String) -> Map[String, Json] {
  let out : Map[String, Json] = Map([])
  out.set("key", Json::string(key))
  out.set("size", Json::number(stored.body.length().to_double()))
  out.set("etag", Json::string(r2_etag(stored)))
  let http_meta : Map[String, Json] = Map([])
  if !stored.http_metadata.contains("contentType") {
    http_meta.set("contentType", Json::string("application/octet-stream"))
  }
  stored.http_metadata.each(fn(k, v) { http_meta.set(k, Json::string(v)) })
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
fn kv_key_item(name : String) -> Json {
  let item : Map[String, Json] = Map([])
  item.set("name", Json::string(name))
  item.set("expiration", Json::null())
  item.set("metadata", Json::null())
  Json::object(item)
}

///|
fn wait_until_meta(obj : Map[String, Json]) -> (Int32, Int32, Int32) {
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
fn TestEnv::handle_mock_op(
  self : TestEnv,
  op : String,
  meta : String,
  body : Bytes,
  scope_id : Int32,
  pending_wait_until : Map[Int32, Int32],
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
    "core.now" => {
      let out : Map[String, Json] = Map([])
      out.set("now", Json::number(1700000000000.0))
      wasm_ok(out)
    }
    "core.sleep" | "core.log" | "core.trace_route" => {
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "kv.get" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      let typ = env_json_string_or(obj, "type", "text")
      if !self.kv_stores.contains(binding) {
        return Err(unconfigured_binding("KV", binding))
      }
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
              @runtime.HostError(msg) =>
                return Err(
                  "KV JSON decode failed for '\{key}': \{msg}",
                )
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
      if !self.kv_stores.contains(binding) {
        return Err(unconfigured_binding("KV", binding))
      }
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
      if !self.kv_stores.contains(binding) {
        return Err(unconfigured_binding("KV", binding))
      }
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
      if !self.kv_stores.contains(binding) {
        return Err(unconfigured_binding("KV", binding))
      }
      if limit < 0 {
        return Err("Invalid KV list limit: \{limit}")
      }
      let matched : Array[String] = []
      match self.kv_stores.get(binding) {
        Some(store) => {
          let all = sorted_keys(store)
          for k in all {
            if k.has_prefix(prefix) {
              matched.push(k)
            }
          }
        }
        None => ()
      }
      let cursor_in = env_json_string(obj, "cursor")
      let mut start = 0
      match cursor_in {
        Some(c) =>
          while start < matched.length() && matched[start].compare(c) <= 0 {
            start = start + 1
          }
        None => ()
      }
      let keys : Array[Json] = []
      let mut last_key : String? = None
      let mut i = start
      while i < matched.length() && keys.length() < limit {
        last_key = Some(matched[i])
        keys.push(kv_key_item(matched[i]))
        i = i + 1
      }
      let list_complete = i >= matched.length()
      let cursor_out = if list_complete {
        Json::null()
      } else {
        match last_key {
          Some(k) => Json::string(k)
          None => Json::null()
        }
      }
      let out : Map[String, Json] = Map([])
      out.set("keys", Json::array(keys))
      out.set("list_complete", Json::boolean(list_complete))
      out.set("cursor", cursor_out)
      wasm_ok(out)
    }
    "r2.get" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.r2_stores.contains(binding) {
        return Err(unconfigured_binding("R2", binding))
      }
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
          match obj.get("onlyIf") {
            Some(Object(only_if)) => {
              let want_opt = match only_if.get("etagMatches") {
                Some(String(w)) => Some(w)
                _ =>
                  match only_if.get("etag") {
                    Some(String(w)) => Some(w)
                    _ => None
                  }
              }
              match want_opt {
                Some(want) =>
                  if r2_etag(stored) != want {
                    let out = r2_head_meta(stored, key)
                    out.set("found", Json::boolean(true))
                    out.set("preconditionFailed", Json::boolean(true))
                    return wasm_ok(out)
                  }
                None => ()
              }
            }
            _ => ()
          }
          let out_body = match obj.get("range") {
            Some(Object(range)) => {
              let offset = match range.get("offset") {
                Some(Number(n, ..)) => n.to_int()
                _ => 0
              }
              let length = match range.get("length") {
                Some(Number(n, ..)) => n.to_int()
                _ => -1
              }
              bytes_slice(stored.body, offset, length)
            }
            _ => stored.body
          }
          let out = r2_head_meta(stored, key)
          out.set("found", Json::boolean(true))
          wasm_ok(out, body=out_body)
        }
      }
    }
    "r2.put" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.r2_stores.contains(binding) {
        return Err(unconfigured_binding("R2", binding))
      }
      let http_metadata : Map[String, String] = Map([])
      match obj.get("httpMetadata") {
        Some(Object(hm)) =>
          hm.each(fn(k, v) {
            match v {
              String(s) => http_metadata.set(k, s)
              _ => ()
            }
          })
        _ => ()
      }
      if !http_metadata.contains("contentType") {
        http_metadata.set("contentType", "application/octet-stream")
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
      let stored : R2Stored = { body, http_metadata, custom_metadata: custom }
      match self.r2_stores.get(binding) {
        Some(store) => store.set(key, stored)
        None => ()
      }
      wasm_ok(r2_head_meta(stored, key))
    }
    "r2.head" => {
      let binding = env_json_string_or(obj, "binding", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.r2_stores.contains(binding) {
        return Err(unconfigured_binding("R2", binding))
      }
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
      if !self.r2_stores.contains(binding) {
        return Err(unconfigured_binding("R2", binding))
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
      if !self.r2_stores.contains(binding) {
        return Err(unconfigured_binding("R2", binding))
      }
      if limit < 0 {
        return Err("Invalid R2 list limit: \{limit}")
      }
      let objects : Array[Json] = []
      let delimited : Array[Json] = []
      let matched : Array[String] = []
      match self.r2_stores.get(binding) {
        Some(store) => {
          let all = sorted_keys(store)
          for k in all {
            if k.has_prefix(prefix) {
              matched.push(k)
            }
          }
        }
        None => ()
      }
      let cursor_in = env_json_string(obj, "cursor")
      let mut start = 0
      match cursor_in {
        Some(c) =>
          while start < matched.length() && matched[start].compare(c) <= 0 {
            start = start + 1
          }
        None => ()
      }
      let mut i = start
      let mut last_key : String? = None
      while i < matched.length() && objects.length() < limit {
        let k = matched[i]
        last_key = Some(k)
        let stored_opt : R2Stored? = match self.r2_stores.get(binding) {
          Some(store) => store.get(k)
          None => None
        }
        match stored_opt {
          Some(stored) =>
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
          None => ()
        }
        i = i + 1
      }
      let truncated = i < matched.length()
      let cursor_out = if truncated {
        match last_key {
          Some(k) => Json::string(k)
          None => Json::null()
        }
      } else {
        Json::null()
      }
      let out : Map[String, Json] = Map([])
      out.set("objects", Json::array(objects))
      out.set("truncated", Json::boolean(truncated))
      out.set("cursor", cursor_out)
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
      if !self.d1_mocks.contains(binding) {
        return Err(unconfigured_binding("D1", binding))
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
      if !self.d1_mocks.contains(binding) {
        return Err(unconfigured_binding("D1", binding))
      }
      let rows = self.call_d1_mock(binding, sql, params)
      let out : Map[String, Json] = Map([])
      if rows.length() == 0 {
        out.set("found", Json::boolean(false))
      } else {
        let row = rows[0]
        match obj.get("column") {
          Some(String(col)) =>
            match row {
              Object(row_obj) =>
                match row_obj.get(col) {
                  Some(Null) => out.set("found", Json::boolean(false))
                  Some(v) => {
                    out.set("found", Json::boolean(true))
                    out.set("result", v)
                  }
                  None => out.set("found", Json::boolean(false))
                }
              Null => out.set("found", Json::boolean(false))
              _ => {
                out.set("found", Json::boolean(true))
                out.set("result", row)
              }
            }
          _ =>
            match row {
              Null => out.set("found", Json::boolean(false))
              _ => {
                out.set("found", Json::boolean(true))
                out.set("result", row)
              }
            }
        }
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
      if !self.d1_mocks.contains(binding) {
        return Err(unconfigured_binding("D1", binding))
      }
      let rows = self.call_d1_mock(binding, sql, params)
      wasm_ok(d1_result_meta(rows, rows.length()))
    }
    "d1.exec" => {
      let binding = env_json_string_or(obj, "binding", "")
      let sql = env_json_string_or(obj, "sql", "")
      if !self.d1_mocks.contains(binding) {
        return Err(unconfigured_binding("D1", binding))
      }
      let rows = self.call_d1_mock(binding, sql, [])
      let out : Map[String, Json] = Map([])
      out.set("count", Json::number(rows.length().to_double()))
      out.set("duration", Json::number(0.0))
      wasm_ok(out)
    }
    "d1.batch" => {
      let binding = env_json_string_or(obj, "binding", "")
      if !self.d1_mocks.contains(binding) {
        return Err(unconfigured_binding("D1", binding))
      }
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
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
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
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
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
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      if limit < 0 {
        return Err("Invalid DO storage list limit: \{limit}")
      }
      let entries : Array[Json] = []
      match self.do_storage.get(do_id) {
        Some(store) => {
          let keys = sorted_keys(store)
          for k in keys {
            if entries.length() >= limit {
              break
            }
            if k.has_prefix(prefix) {
              match store.get(k) {
                Some(v) => entries.push(Json::array([Json::string(k), v]))
                None => ()
              }
            }
          }
        }
        None => ()
      }
      let out : Map[String, Json] = Map([])
      out.set("entries", Json::array(entries))
      wasm_ok(out)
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
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "do.storage.get_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let out : Map[String, Json] = Map([])
      match self.do_alarms.get(do_id) {
        Some(ms) => out.set("alarm", Json::number(ms.to_double()))
        None => out.set("alarm", Json::null())
      }
      wasm_ok(out)
    }
    "do.storage.delete_alarm" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      self.do_alarms.remove(do_id)
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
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
          let out : Map[String, Json] = Map([])
          out.set("rows", Json::array(rows))
          out.set("columnNames", Json::array(cols))
          out.set("rowsRead", Json::number(rows.length().to_double()))
          out.set("rowsWritten", Json::number(0.0))
          wasm_ok(out)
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
      let out : Map[String, Json] = Map([])
      out.set("databaseSize", Json::number(0.0))
      wasm_ok(out)
    }
    "do.storage.kv.get" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let out : Map[String, Json] = Map([])
      match self.do_storage_get(do_id, key) {
        Some(v) => {
          out.set("found", Json::boolean(true))
          out.set("value", v)
        }
        None => out.set("found", Json::boolean(false))
      }
      wasm_ok(out)
    }
    "do.storage.kv.put" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let value = match obj.get("value") {
        Some(v) => v
        None => Json::null()
      }
      self.do_storage_put(do_id, key, value)
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "do.storage.kv.delete" => {
      let do_id = env_json_string_or(obj, "doId", "")
      let key = env_json_string_or(obj, "key", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let out : Map[String, Json] = Map([])
      out.set("deleted", Json::boolean(self.do_storage_delete(do_id, key)))
      wasm_ok(out)
    }
    "do.storage.kv.list" => {
      let do_id = env_json_string_or(obj, "doId", "")
      if !self.do_storage.contains(do_id) {
        return Err(unconfigured_binding("Durable Object storage", do_id))
      }
      let prefix : String? = match obj.get("prefix") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let limit : Int32? = match obj.get("limit") {
        Some(Number(n, ..)) => Some(n.to_int())
        _ => None
      }
      match limit {
        Some(n) if n < 0 => return Err("Invalid DO storage list limit: \{n}")
        _ => ()
      }
      let pairs = self.do_storage_list(do_id, prefix?, limit?)
      let entries : Array[Json] = []
      for pair in pairs {
        entries.push(Json::array([Json::string(pair.0), pair.1]))
      }
      let out : Map[String, Json] = Map([])
      out.set("entries", Json::array(entries))
      wasm_ok(out)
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
      let snapshot : Array[(String, Json)] = self.do_storage_list(do_id)
      let rc = @runtime.run_sync_callback(cb_id)
      if rc == 0 {
        self.do_storage_delete_all(do_id)
        for pair in snapshot {
          self.do_storage_put(do_id, pair.0, pair.1)
        }
        let out : Map[String, Json] = Map([])
        out.set("committed", Json::boolean(false))
        wasm_ok(out)
      } else {
        let out : Map[String, Json] = Map([])
        out.set("committed", Json::boolean(true))
        wasm_ok(out)
      }
    }
    "do.block_concurrency_while_begin" => {
      let out : Map[String, Json] = Map([])
      out.set("gateId", Json::number(0.0))
      wasm_ok(out)
    }
    "do.block_concurrency_while_end" => {
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "queue.send" => {
      let binding = env_json_string_or(obj, "binding", "")
      if !self.queue_sent.contains(binding) {
        return Err(unconfigured_binding("Queue", binding))
      }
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
      if !self.queue_sent.contains(binding) {
        return Err(unconfigured_binding("Queue", binding))
      }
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
    "ctx.wait_until_start" => {
      let (task_id, bg_id, _token) = wait_until_meta(obj)
      if task_id != 0 && task_id != scope_id {
        return Err(
          "Stale ctx.wait_until_start from exited TestEnv scope (taskId=\{task_id}, active=\{scope_id})",
        )
      }
      let token = alloc_wasm_bg_token()
      pending_wait_until.set(token, bg_id)
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      out.set("token", Json::number(token.to_double()))
      wasm_ok(out)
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
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    "ctx.pass_through_on_exception" => {
      let (task_id, _bg_id, _token) = wait_until_meta(obj)
      if task_id != scope_id {
        return Err(
          "Stale ctx.pass_through_on_exception from exited TestEnv scope (taskId=\{task_id}, active=\{scope_id})",
        )
      }
      let out : Map[String, Json] = Map([])
      out.set("ok", Json::boolean(true))
      wasm_ok(out)
    }
    _ => Err("Unsupported TestEnv mock host op: \{op}")
  }
}

///|
/// Active TestEnv scope depth (0 = none). Guards against overlapping /
/// concurrent scopes that would clobber each other's mock host.
let wasm_scope_depth : Ref[Int32] = { val: 0 }

///|
/// Nonzero while a `run_async` scope is active. Async scopes must not overlap
/// or nest (they interleave at `await` points and would clobber the host).
let wasm_async_depth : Ref[Int32] = { val: 0 }

///|
/// Currently active TestEnv scope ID (0 when no scope is active), used to bind
/// `TestEnv::do_context` handles to the scope that created them.
let wasm_active_scope_id : Ref[Int32] = { val: 0 }

///|
/// Monotonic scope ID allocated for each `TestEnv::run` / `TestEnv::run_async`
/// scope so stale `ExecutionContext` / `DurableObjectContext` handles from
/// exited scopes cannot match a later scope's `taskId`.
let wasm_next_scope_id : Ref[Int32] = { val: 1 }

///|
fn alloc_wasm_scope_id() -> Int32 {
  let id = wasm_next_scope_id.val
  wasm_next_scope_id.val = if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
/// Monotonic, never-reset background task token returned by
/// `ctx.wait_until_start` and echoed by `ctx.wait_until_end`. Prevents reused
/// `@runtime` `bg_id`s after `@runtime.reset_runtime_for_test()` from removing
/// a later scope's pending DO or Worker background task entry.
let wasm_next_bg_token : Ref[Int32] = { val: 1 }

///|
fn alloc_wasm_bg_token() -> Int32 {
  let id = wasm_next_bg_token.val
  wasm_next_bg_token.val = if id >= 2147483647 { 1 } else { id + 1 }
  id
}

///|
fn cancel_pending_wait_until(pending_wait_until : Map[Int32, Int32]) -> Unit {
  pending_wait_until.each(fn(_token, bg_id) {
    if bg_id != 0 {
      @runtime.cancel_task(bg_id)
    }
  })
}

///|
/// Run async Worker code against this in-memory TestEnv on Wasm/WasmGC.
///
/// Isolation contract on Wasm/WasmGC:
/// - All suspended `@runtime.host_call` operations spawned inside `ctx.wait_until`
///   / `do_ctx.wait_until` are cancelled via `@runtime.cancel_task(bg_id)` when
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
  let pending_wait_until : Map[Int32, Int32] = Map([])
  let handler = fn(op, meta, body) {
    self.handle_mock_op(op, meta, body, scope_id, pending_wait_until)
  }
  let prev_handler = @runtime.exchange_mock_host(Some(handler))
  defer {
    wasm_active_scope_id.val = prev_scope_id
    cancel_pending_wait_until(pending_wait_until)
    let _ = @runtime.exchange_mock_host(prev_handler)
  }
  let work_err : Ref[Error?] = { val: None }
  let completed : Ref[Bool] = { val: false }
  @runtime.run_async_for_test(async fn() noraise {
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
  let pending_wait_until : Map[Int32, Int32] = Map([])
  let handler = fn(op, meta, body) {
    self.handle_mock_op(op, meta, body, scope_id, pending_wait_until)
  }
  let prev_handler = @runtime.exchange_mock_host(Some(handler))
  defer {
    wasm_active_scope_id.val = prev_scope_id
    cancel_pending_wait_until(pending_wait_until)
    let _ = @runtime.exchange_mock_host(prev_handler)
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
    do_name=do_name,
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
