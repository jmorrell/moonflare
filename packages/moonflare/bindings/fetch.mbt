///|
pub async fn fetch(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
  cf? : Json,
  timeout_ms? : Int32,
  redirect? : String,
) -> FetchResponse raise @runtime.HostError {
  let m = meta_map()
  m.set("url", Json::string(url))
  m.set("method", Json::string(http_method))
  m.set("headers", pairs_to_json(headers))
  m.set("cf", opt_json(cf))
  m.set("timeoutMs", opt_int_json(timeout_ms))
  m.set("redirect", opt_string_json(redirect))
  let resp = @runtime.host_call("fetch", Json::object(m), body~)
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
pub async fn fetch_stream(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
  cf? : Json,
  timeout_ms? : Int32,
  redirect? : String,
) -> StreamingFetchResponse raise @runtime.HostError {
  let m = meta_map()
  m.set("url", Json::string(url))
  m.set("method", Json::string(http_method))
  m.set("headers", pairs_to_json(headers))
  m.set("cf", opt_json(cf))
  m.set("timeoutMs", opt_int_json(timeout_ms))
  m.set("redirect", opt_string_json(redirect))
  m.set("streamResponse", Json::boolean(true))
  let resp = @runtime.host_call("fetch", Json::object(m), body~)
  let obj = parse_meta_object(resp.meta)
  let response_headers = match obj.get("headers") {
    Some(j) => pairs_from_json(j)
    None => []
  }
  let stream_handle = obj_get_int_or(obj, "streamHandle", 0)
  {
    status: obj_get_int_or(obj, "status", 200),
    url: obj_get_string_or(obj, "url", ""),
    redirected: obj_get_bool_or(obj, "redirected", false),
    headers: streaming_headers_from_pairs(response_headers),
    body: @http.ReadableStream::from_handle(stream_handle),
  }
}
