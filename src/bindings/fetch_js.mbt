///|
extern "js" fn js_global_fetch(
  url : String,
  http_method : String,
  headers : @runtime.JsAny,
  body : Bytes,
  cf : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (url, method, headers, body, cf) => {
  #|   const m = method.toUpperCase();
  #|   const init = { method: m, headers };
  #|   if (m !== "GET" && m !== "HEAD" && body && body.byteLength > 0) {
  #|     init.body = body;
  #|   }
  #|   if (cf !== undefined && cf !== null) {
  #|     init.cf = cf;
  #|   }
  #|   return fetch(url, init);
  #| }

///|
pub async fn fetch(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
  cf? : Json,
) -> FetchResponse raise @runtime.HostError {
  let cf_arg = match cf {
    Some(j) => @runtime.json_to_js_val(j)
    None => @runtime.js_undefined()
  }
  let resp = @runtime.await_js(
    js_global_fetch(
      url,
      http_method,
      js_pairs_to_js_headers(headers),
      body,
      cf_arg,
    ),
  )
  let bytes = @runtime.js_as_bytes(@runtime.await_js(js_resp_bytes(resp)))
  {
    status: js_resp_status(resp),
    headers: js_headers_to_pairs(js_resp_headers(resp)),
    body: bytes,
  }
}
