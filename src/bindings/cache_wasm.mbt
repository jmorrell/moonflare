///|
fn cache_meta(self : Cache) -> Map[String, Json] {
  let m = meta_map()
  m.set("name", opt_string_json(self.name))
  m
}

///|
pub async fn cache_open(name : String) -> Cache raise @runtime.HostError {
  let m = meta_map()
  m.set("name", Json::string(name))
  let _ = @runtime.host_call("cache.open", Json::object(m))
  { name: Some(name) }
}

///|
pub async fn Cache::match_url(
  self : Cache,
  url : String,
) -> FetchResponse? raise @runtime.HostError {
  let m = cache_meta(self)
  m.set("url", Json::string(url))
  let resp = @runtime.host_call("cache.match", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    let headers = match obj.get("headers") {
      Some(j) => pairs_from_json(j)
      None => []
    }
    Some({
      status: obj_get_int_or(obj, "status", 200),
      headers,
      body: resp.body,
    })
  }
}

///|
pub async fn Cache::put_url(
  self : Cache,
  url : String,
  status~ : Int32 = 200,
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> Unit raise @runtime.HostError {
  let m = cache_meta(self)
  m.set("url", Json::string(url))
  m.set("status", Json::number(status.to_double()))
  m.set("headers", pairs_to_json(headers))
  let _ = @runtime.host_call("cache.put", Json::object(m), body~)
  ()
}

///|
pub async fn Cache::delete_url(
  self : Cache,
  url : String,
) -> Bool raise @runtime.HostError {
  let m = cache_meta(self)
  m.set("url", Json::string(url))
  let resp = @runtime.host_call("cache.delete", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  obj_get_bool_or(obj, "deleted", false)
}
