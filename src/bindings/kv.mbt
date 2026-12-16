///|
#derive(Eq)
pub(all) struct KvNamespace {
  binding : String
}

///|
pub fn KvNamespace::new(binding : String) -> KvNamespace {
  { binding, }
}

///|
pub fn kv(env : @runtime.Env, binding : String) -> KvNamespace {
  let _ = env
  KvNamespace::new(binding)
}

///|
pub(all) struct KvKeyInfo {
  name : String
  expiration : Int64?
  metadata : Json?
}

///|
pub(all) struct KvListResult {
  keys : Array[KvKeyInfo]
  list_complete : Bool
  cursor : String?
}

///|
fn kv_meta_get(self : KvNamespace, key : String, typ : String) -> Json {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  m.set("type", Json::string(typ))
  Json::object(m)
}

///|
pub async fn KvNamespace::get(
  self : KvNamespace,
  key : String,
) -> String? raise @runtime.HostError {
  let resp = @runtime.host_call("kv.get", kv_meta_get(self, key, "text"))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    return None
  }
  match obj.get("value") {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
pub async fn KvNamespace::get_bytes(
  self : KvNamespace,
  key : String,
) -> Bytes? raise @runtime.HostError {
  let resp = @runtime.host_call("kv.get", kv_meta_get(self, key, "bytes"))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    Some(resp.body)
  }
}

///|
pub async fn KvNamespace::get_json(
  self : KvNamespace,
  key : String,
) -> Json? raise @runtime.HostError {
  let resp = @runtime.host_call("kv.get", kv_meta_get(self, key, "json"))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    match obj.get("value") {
      Some(String(s)) => parse_json_opt(s)
      Some(v) => Some(v)
      None =>
        if resp.body.length() > 0 {
          parse_json_opt(decode_utf8(resp.body))
        } else {
          None
        }
    }
  }
}

///|
fn kv_put_meta(
  self : KvNamespace,
  key : String,
  expiration_ttl : Int32?,
  expiration : Int64?,
  metadata : Json?,
) -> Json {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  m.set("expirationTtl", opt_int_json(expiration_ttl))
  m.set("expiration", opt_int64_json(expiration))
  m.set("metadata", opt_json(metadata))
  Json::object(m)
}

///|
pub async fn KvNamespace::put(
  self : KvNamespace,
  key : String,
  value : String,
  expiration_ttl? : Int32,
  expiration? : Int64,
  metadata? : Json,
) -> Unit raise @runtime.HostError {
  let meta = kv_put_meta(self, key, expiration_ttl, expiration, metadata)
  let _ = @runtime.host_call("kv.put", meta, body=encode_utf8(value))
  ()
}

///|
pub async fn KvNamespace::put_bytes(
  self : KvNamespace,
  key : String,
  value : Bytes,
  expiration_ttl? : Int32,
  expiration? : Int64,
  metadata? : Json,
) -> Unit raise @runtime.HostError {
  let meta = kv_put_meta(self, key, expiration_ttl, expiration, metadata)
  let _ = @runtime.host_call("kv.put", meta, body=value)
  ()
}

///|
pub async fn KvNamespace::delete(
  self : KvNamespace,
  key : String,
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  let _ = @runtime.host_call("kv.delete", Json::object(m))
  ()
}

///|
fn parse_kv_key_info(j : Json) -> KvKeyInfo {
  match j {
    Object(obj) => {
      let name = obj_get_string_or(obj, "name", "")
      let expiration = match obj.get("expiration") {
        Some(Number(n, ..)) => Some(n.to_int64())
        _ => None
      }
      let metadata = match obj.get("metadata") {
        Some(Null) => None
        Some(v) => Some(v)
        None => None
      }
      { name, expiration, metadata, }
    }
    _ => { name: "", expiration: None, metadata: None, }
  }
}

///|
pub async fn KvNamespace::list(
  self : KvNamespace,
  prefix? : String,
  limit? : Int32,
  cursor? : String,
) -> KvListResult raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("prefix", opt_string_json(prefix))
  m.set("limit", opt_int_json(limit))
  m.set("cursor", opt_string_json(cursor))
  let resp = @runtime.host_call("kv.list", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  let keys : Array[KvKeyInfo] = []
  match obj.get("keys") {
    Some(Array(arr)) =>
      for item in arr {
        keys.push(parse_kv_key_info(item))
      }
    _ => ()
  }
  let list_complete = obj_get_bool_or(obj, "list_complete", true)
  let cursor = obj_get_string(obj, "cursor")
  { keys, list_complete, cursor, }
}
