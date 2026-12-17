///|
extern "js" fn js_r2_get(
  bucket : @runtime.JsAny,
  key : String,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (b, k, opts) => opts != null ? b.get(k, opts) : b.get(k)

///|
extern "js" fn js_r2_obj_bytes(obj : @runtime.JsAny) -> @runtime.JsAny =
  #| (o) => o.arrayBuffer().then((buf) => new Uint8Array(buf))

///|
extern "js" fn js_r2_put(
  bucket : @runtime.JsAny,
  key : String,
  body : Bytes,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (b, k, body, opts) => b.put(k, body, opts)

///|
extern "js" fn js_r2_put_stream(
  bucket : @runtime.JsAny,
  key : String,
  body : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (b, k, body, opts) => b.put(k, body, opts)

///|
extern "js" fn js_r2_head(bucket : @runtime.JsAny, key : String) -> @runtime.JsAny =
  #| (b, k) => b.head(k)

///|
extern "js" fn js_r2_delete(
  bucket : @runtime.JsAny,
  keys : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (b, keys) => b.delete(keys)

///|
extern "js" fn js_r2_list(
  bucket : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (b, opts) => b.list(opts)

///|
pub struct R2Bucket {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn r2(env : @runtime.Env, binding : String) -> R2Bucket {
  { binding, env, }
}

///|
fn parse_js_r2_head(obj : @runtime.JsAny, fallback_key : String) -> R2ObjectHead {
  {
    key: js_prop_str_or(obj, "key", fallback_key),
    size: js_prop_int_or(obj, "size", 0),
    etag: js_prop_str_or(obj, "etag", ""),
    http_metadata: js_obj_to_string_map(js_obj_prop(obj, "httpMetadata")),
    custom_metadata: js_obj_to_string_map(js_obj_prop(obj, "customMetadata")),
  }
}

///|
fn js_obj_to_pairs(obj : @runtime.JsAny) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  js_string_map_for_each(obj, fn(k, v) { out.push((k, v)) })
  out
}

///|
fn js_pairs_to_obj(pairs : Array[(String, String)]) -> @runtime.JsAny {
  let obj = js_obj_new()
  for pair in pairs {
    js_obj_set(obj, pair.0, js_from_string(pair.1))
  }
  obj
}

///|
pub async fn R2Bucket::get(
  self : R2Bucket,
  key : String,
  range_offset? : Int32,
  range_length? : Int32,
  only_if_etag? : String,
) -> R2Object? raise @runtime.HostError {
  let bucket = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  let mut has_options = false
  let has_range = match range_offset {
    Some(_) => true
    None =>
      match range_length {
        Some(_) => true
        None => false
      }
  }
  if has_range {
    let range = js_obj_new()
    match range_offset {
      Some(offset) => js_obj_set(range, "offset", js_from_int(offset))
      None => ()
    }
    match range_length {
      Some(length) => js_obj_set(range, "length", js_from_int(length))
      None => ()
    }
    js_obj_set(opts, "range", range)
    has_options = true
  }
  match only_if_etag {
    Some(etag) => {
      let only_if = js_obj_new()
      js_obj_set(only_if, "etagMatches", js_from_string(etag))
      js_obj_set(opts, "onlyIf", only_if)
      has_options = true
    }
    None => ()
  }
  let opts_arg = if has_options { opts } else { @runtime.js_undefined() }
  let obj = @runtime.await_js(js_r2_get(bucket, key, opts_arg))
  if @runtime.js_is_nullish(obj) {
    None
  } else {
    let head = parse_js_r2_head(obj, key)
    let body_raw = js_obj_prop(obj, "arrayBuffer")
    let precondition_failed = @runtime.js_is_nullish(body_raw)
    let body = if precondition_failed {
      b""
    } else {
      @runtime.js_as_bytes(@runtime.await_js(js_r2_obj_bytes(obj)))
    }
    Some({ head, body, precondition_failed, })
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
  let bucket = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  let mut has_options = false
  let has_range = match range_offset {
    Some(_) => true
    None =>
      match range_length {
        Some(_) => true
        None => false
      }
  }
  if has_range {
    let range = js_obj_new()
    match range_offset {
      Some(offset) =>
        js_obj_set(range, "offset", js_from_double(offset.to_double()))
      None => ()
    }
    match range_length {
      Some(length) =>
        js_obj_set(range, "length", js_from_double(length.to_double()))
      None => ()
    }
    js_obj_set(opts, "range", range)
    has_options = true
  }
  match only_if_etag {
    Some(etag) => {
      let only_if = js_obj_new()
      js_obj_set(only_if, "etagMatches", js_from_string(etag))
      js_obj_set(opts, "onlyIf", only_if)
      has_options = true
    }
    None => ()
  }
  let opts_arg = if has_options { opts } else { @runtime.js_undefined() }
  let obj = @runtime.await_js(js_r2_get(bucket, key, opts_arg))
  if @runtime.js_is_nullish(obj) {
    None
  } else {
    let http_metadata = js_obj_prop(obj, "httpMetadata")
    let raw_body = js_obj_prop(obj, "body")
    let body = if @runtime.js_is_nullish(raw_body) {
      @http.ReadableStream::from_bytes(b"")
    } else {
      @http.ReadableStream::from_js(raw_body)
    }
    Some({
      key: js_prop_str_or(obj, "key", key),
      size: js_prop_int64_or(obj, "size", 0L),
      etag: js_prop_str_or(obj, "etag", ""),
      content_type: js_prop_str_opt(http_metadata, "contentType"),
      custom_metadata: js_obj_to_pairs(js_obj_prop(obj, "customMetadata")),
      body,
    })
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
  let bucket = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  match content_type {
    Some(ct) => {
      let hm = js_obj_new()
      js_obj_set(hm, "contentType", js_from_string(ct))
      js_obj_set(opts, "httpMetadata", hm)
    }
    None => ()
  }
  match custom_metadata {
    Some(cm) => js_obj_set(opts, "customMetadata", js_string_map_to_obj(cm))
    None => ()
  }
  let res = @runtime.await_js(js_r2_put(bucket, key, body, opts))
  parse_js_r2_head(res, key)
}

///|
fn parse_js_r2_meta(
  obj : @runtime.JsAny,
  fallback_key : String,
  requested_content_type : String?,
  requested_custom_metadata : Array[(String, String)],
) -> R2ObjectMeta {
  let http_metadata = js_obj_prop(obj, "httpMetadata")
  let parsed_content_type = js_prop_str_opt(http_metadata, "contentType")
  let content_type = match parsed_content_type {
    Some(ct) => Some(ct)
    None => requested_content_type
  }
  let parsed_custom = js_obj_to_pairs(js_obj_prop(obj, "customMetadata"))
  let custom_metadata = if parsed_custom.length() == 0 {
    requested_custom_metadata
  } else {
    parsed_custom
  }
  {
    key: js_prop_str_or(obj, "key", fallback_key),
    size: js_prop_int64_or(obj, "size", 0L),
    etag: js_prop_str_or(obj, "etag", ""),
    content_type,
    custom_metadata,
  }
}

///|
pub async fn R2Bucket::put_stream(
  self : R2Bucket,
  key : String,
  body : @http.ReadableStream,
  content_type? : String,
  custom_metadata? : Array[(String, String)],
) -> R2ObjectMeta raise @runtime.HostError {
  let bucket = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  match content_type {
    Some(ct) => {
      let hm = js_obj_new()
      js_obj_set(hm, "contentType", js_from_string(ct))
      js_obj_set(opts, "httpMetadata", hm)
    }
    None => ()
  }
  let custom_pairs = match custom_metadata {
    Some(pairs) => pairs
    None => []
  }
  match custom_metadata {
    Some(pairs) => js_obj_set(opts, "customMetadata", js_pairs_to_obj(pairs))
    None => ()
  }
  let res = @runtime.await_js(js_r2_put_stream(bucket, key, body.raw_js(), opts))
  parse_js_r2_meta(res, key, content_type, custom_pairs)
}

///|
pub async fn R2Bucket::put_text(
  self : R2Bucket,
  key : String,
  text : String,
  content_type? : String,
  custom_metadata? : Map[String, String],
) -> R2ObjectHead raise @runtime.HostError {
  self.put(key, @runtime.encode_utf8(text), content_type?, custom_metadata?)
}

///|
pub async fn R2Bucket::head(
  self : R2Bucket,
  key : String,
) -> R2ObjectHead? raise @runtime.HostError {
  let bucket = self.env.js_binding(self.binding)
  let res = @runtime.await_js(js_r2_head(bucket, key))
  if @runtime.js_is_nullish(res) {
    None
  } else {
    Some(parse_js_r2_head(res, key))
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
  let bucket = self.env.js_binding(self.binding)
  let arr = js_array_new()
  for k in keys {
    js_array_push(arr, js_from_string(k))
  }
  let _ = @runtime.await_js(js_r2_delete(bucket, arr))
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
  let bucket = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  match prefix {
    Some(p) => js_obj_set(opts, "prefix", js_from_string(p))
    None => ()
  }
  match limit {
    Some(l) => js_obj_set(opts, "limit", js_from_int(l))
    None => ()
  }
  match cursor {
    Some(c) => js_obj_set(opts, "cursor", js_from_string(c))
    None => ()
  }
  match delimiter {
    Some(d) => js_obj_set(opts, "delimiter", js_from_string(d))
    None => ()
  }
  let res = @runtime.await_js(js_r2_list(bucket, opts))
  let js_objs = js_obj_prop(res, "objects")
  let objects : Array[R2ObjectHead] = []
  let olen = js_array_len(js_objs)
  for i = 0; i < olen; i = i + 1 {
    objects.push(parse_js_r2_head(js_array_get(js_objs, i), ""))
  }
  let js_dps = js_obj_prop(res, "delimitedPrefixes")
  let delimited_prefixes : Array[String] = []
  let dlen = js_array_len(js_dps)
  for i = 0; i < dlen; i = i + 1 {
    delimited_prefixes.push(@runtime.js_as_string(js_array_get(js_dps, i)))
  }
  {
    objects,
    truncated: js_prop_bool_or(res, "truncated", false),
    cursor: js_prop_str_opt(res, "cursor"),
    delimited_prefixes,
  }
}
