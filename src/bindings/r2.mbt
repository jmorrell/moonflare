///|
#derive(Eq)
pub(all) struct R2Bucket {
  binding : String
}

///|
pub fn r2(env : @runtime.Env, binding : String) -> R2Bucket {
  let _ = env
  { binding, }
}

///|
pub(all) struct R2ObjectHead {
  key : String
  size : Int32
  etag : String
  http_metadata : Map[String, String]
  custom_metadata : Map[String, String]
}

///|
pub(all) struct R2Object {
  head : R2ObjectHead
  body : Bytes
}

///|
pub fn R2Object::text(self : R2Object) -> String {
  decode_utf8(self.body)
}

///|
pub(all) struct R2ListResult {
  objects : Array[R2ObjectHead]
  truncated : Bool
  cursor : String?
  delimited_prefixes : Array[String]
}

///|
fn parse_r2_head_obj(
  obj : Map[String, Json],
  fallback_key : String,
) -> R2ObjectHead {
  let key = obj_get_string_or(obj, "key", fallback_key)
  let size = obj_get_int_or(obj, "size", 0)
  let etag = obj_get_string_or(obj, "etag", "")
  let http_metadata = match obj.get("httpMetadata") {
    Some(j) => string_map_from_json(j)
    None => Map([])
  }
  let custom_metadata = match obj.get("customMetadata") {
    Some(j) => string_map_from_json(j)
    None => Map([])
  }
  { key, size, etag, http_metadata, custom_metadata, }
}

///|
pub async fn R2Bucket::get(
  self : R2Bucket,
  key : String,
) -> R2Object? raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  let resp = @runtime.host_call("r2.get", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    Some({ head: parse_r2_head_obj(obj, key), body: resp.body, })
  }
}

///|
pub async fn R2Bucket::get_text(
  self : R2Bucket,
  key : String,
) -> String? raise @runtime.HostError {
  match self.get(key) {
    Some(obj) => Some(obj.text())
    None => None
  }
}

///|
pub async fn R2Bucket::put(
  self : R2Bucket,
  key : String,
  body : Bytes,
  content_type? : String,
  custom_metadata? : Map[String, String],
) -> R2ObjectHead raise @runtime.HostError {
  let http_metadata : Map[String, String] = Map([])
  match content_type {
    Some(ct) => http_metadata.set("contentType", ct)
    None => ()
  }
  let custom_meta = match custom_metadata {
    Some(m) => m
    None => Map([])
  }
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  m.set("httpMetadata", string_map_to_json(http_metadata))
  m.set("customMetadata", string_map_to_json(custom_meta))
  let resp = @runtime.host_call("r2.put", Json::object(m), body~)
  let obj = parse_meta_object(resp.meta)
  parse_r2_head_obj(obj, key)
}

///|
pub async fn R2Bucket::put_text(
  self : R2Bucket,
  key : String,
  text : String,
  content_type? : String,
  custom_metadata? : Map[String, String],
) -> R2ObjectHead raise @runtime.HostError {
  self.put(key, encode_utf8(text), content_type?, custom_metadata?)
}

///|
pub async fn R2Bucket::head(
  self : R2Bucket,
  key : String,
) -> R2ObjectHead? raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  let resp = @runtime.host_call("r2.head", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    Some(parse_r2_head_obj(obj, key))
  }
}

///|
pub async fn R2Bucket::delete(
  self : R2Bucket,
  key : String,
) -> Unit raise @runtime.HostError {
  self.delete_many([key])
}

///|
pub async fn R2Bucket::delete_many(
  self : R2Bucket,
  keys : Array[String],
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("keys", string_array_to_json(keys))
  let _ = @runtime.host_call("r2.delete", Json::object(m))
  ()
}

///|
pub async fn R2Bucket::list(
  self : R2Bucket,
  prefix? : String,
  limit? : Int32,
  cursor? : String,
  delimiter? : String,
) -> R2ListResult raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("prefix", opt_string_json(prefix))
  m.set("limit", opt_int_json(limit))
  m.set("cursor", opt_string_json(cursor))
  m.set("delimiter", opt_string_json(delimiter))
  let resp = @runtime.host_call("r2.list", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  let objects : Array[R2ObjectHead] = []
  match obj.get("objects") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Object(entry) => objects.push(parse_r2_head_obj(entry, ""))
          _ => ()
        }
      }
    _ => ()
  }
  let delimited_prefixes = match obj.get("delimitedPrefixes") {
    Some(j) => string_array_from_json(j)
    None => []
  }
  {
    objects,
    truncated: obj_get_bool_or(obj, "truncated", false),
    cursor: obj_get_string(obj, "cursor"),
    delimited_prefixes,
  }
}
