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
fn r2_custom_pairs_from_json(j : Json) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  match j {
    Object(obj) =>
      obj.each(fn(k, v) {
        match v {
          String(s) => out.push((k, s))
          _ => ()
        }
      })
    Array(arr) =>
      for item in arr {
        match item {
          Array(pair) =>
            if pair.length() >= 2 {
              match (pair[0], pair[1]) {
                (String(k), String(s)) => out.push((k, s))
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
fn r2_meta_content_type(obj : Map[String, Json]) -> String? {
  match obj_get_string(obj, "contentType") {
    Some(ct) => Some(ct)
    None =>
      match obj.get("httpMetadata") {
        Some(Object(hm)) => obj_get_string(hm, "contentType")
        _ => None
      }
  }
}

///|
fn parse_r2_meta_obj(
  obj : Map[String, Json],
  fallback_key : String,
  requested_content_type : String?,
  requested_custom_metadata : Array[(String, String)],
) -> R2ObjectMeta {
  let parsed_content_type = r2_meta_content_type(obj)
  let content_type = match parsed_content_type {
    Some(ct) => Some(ct)
    None => requested_content_type
  }
  let parsed_custom = match obj.get("customMetadata") {
    Some(j) => r2_custom_pairs_from_json(j)
    None => []
  }
  let custom_metadata = if parsed_custom.length() == 0 {
    requested_custom_metadata
  } else {
    parsed_custom
  }
  {
    key: obj_get_string_or(obj, "key", fallback_key),
    size: obj_get_int64_or(obj, "size", 0L),
    etag: obj_get_string_or(obj, "etag", ""),
    content_type,
    custom_metadata,
  }
}

///|
pub async fn R2Bucket::get_stream(
  self : R2Bucket,
  key : String,
  range_offset? : Int64,
  range_length? : Int64,
  only_if_etag? : String,
) -> R2StreamObject? raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  m.set("rangeOffset", opt_int64_json(range_offset))
  m.set("rangeLength", opt_int64_json(range_length))
  m.set("onlyIfEtag", opt_string_json(only_if_etag))
  let has_range = match range_offset {
    Some(_) => true
    None =>
      match range_length {
        Some(_) => true
        None => false
      }
  }
  if has_range {
    let range = meta_map()
    match range_offset {
      Some(offset) => range.set("offset", Json::number(offset.to_double()))
      None => ()
    }
    match range_length {
      Some(length) => range.set("length", Json::number(length.to_double()))
      None => ()
    }
    m.set("range", Json::object(range))
  }
  match only_if_etag {
    Some(etag) => {
      let only_if = meta_map()
      only_if.set("etagMatches", Json::string(etag))
      m.set("onlyIf", Json::object(only_if))
    }
    None => ()
  }
  let resp = @runtime.host_call("r2.get_stream", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    let stream_handle = obj_get_int_or(obj, "streamHandle", 0)
    let custom_metadata = match obj.get("customMetadata") {
      Some(j) => r2_custom_pairs_from_json(j)
      None => []
    }
    Some({
      key: obj_get_string_or(obj, "key", key),
      size: obj_get_int64_or(obj, "size", 0L),
      etag: obj_get_string_or(obj, "etag", ""),
      content_type: r2_meta_content_type(obj),
      custom_metadata,
      body: @http.ReadableStream::from_handle(stream_handle),
    })
  }
}

///|
pub async fn R2Bucket::get(
  self : R2Bucket,
  key : String,
  range_offset? : Int32,
  range_length? : Int32,
  only_if_etag? : String,
) -> R2Object? raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  m.set("rangeOffset", opt_int_json(range_offset))
  m.set("rangeLength", opt_int_json(range_length))
  m.set("onlyIfEtag", opt_string_json(only_if_etag))
  let has_range = match range_offset {
    Some(_) => true
    None =>
      match range_length {
        Some(_) => true
        None => false
      }
  }
  if has_range {
    let range = meta_map()
    match range_offset {
      Some(offset) => range.set("offset", Json::number(offset.to_double()))
      None => ()
    }
    match range_length {
      Some(length) => range.set("length", Json::number(length.to_double()))
      None => ()
    }
    m.set("range", Json::object(range))
  }
  match only_if_etag {
    Some(etag) => {
      let only_if = meta_map()
      only_if.set("etagMatches", Json::string(etag))
      m.set("onlyIf", Json::object(only_if))
    }
    None => ()
  }
  let resp = @runtime.host_call("r2.get", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    Some(
      {
        head: parse_r2_head_obj(obj, key),
        body: resp.body,
        precondition_failed: obj_get_bool_or(obj, "preconditionFailed", false),
      },
    )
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
pub async fn R2Bucket::put_stream(
  self : R2Bucket,
  key : String,
  body : @http.ReadableStream,
  content_type? : String,
  custom_metadata? : Array[(String, String)],
) -> R2ObjectMeta raise @runtime.HostError {
  let http_metadata : Map[String, String] = Map([])
  match content_type {
    Some(ct) => http_metadata.set("contentType", ct)
    None => ()
  }
  let custom_pairs = match custom_metadata {
    Some(pairs) => pairs
    None => []
  }
  let custom_map : Map[String, String] = Map([])
  for pair in custom_pairs {
    custom_map.set(pair.0, pair.1)
  }
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("key", Json::string(key))
  m.set("httpMetadata", string_map_to_json(http_metadata))
  m.set("customMetadata", string_map_to_json(custom_map))
  let handle = body.handle_id()
  let resp = if handle != 0 {
    m.set("streamHandle", Json::number(handle.to_double()))
    @runtime.host_call("r2.put_stream", Json::object(m))
  } else {
    let bytes = body.read_all()
    @runtime.host_call("r2.put_stream", Json::object(m), body=bytes)
  }
  let obj = parse_meta_object(resp.meta)
  parse_r2_meta_obj(obj, key, content_type, custom_pairs)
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
