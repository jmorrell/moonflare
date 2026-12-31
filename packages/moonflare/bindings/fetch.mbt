///|
extern "js" fn js_global_fetch(
  url : String,
  http_method : String,
  headers : @runtime.JsAny,
  body : Bytes,
  cf : @runtime.JsAny,
  timeout_ms : @runtime.JsAny,
  redirect : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (url, method, headers, body, cf, timeoutMs, redirect) => {
  #|   const m = method.toUpperCase();
  #|   const init = { method: m, headers };
  #|   if (m !== "GET" && m !== "HEAD" && body && body.byteLength > 0) {
  #|     init.body = body;
  #|   }
  #|   if (cf !== undefined && cf !== null) {
  #|     init.cf = cf;
  #|   }
  #|   if (timeoutMs !== undefined && timeoutMs !== null) {
  #|     init.signal = AbortSignal.timeout(Number(timeoutMs));
  #|   }
  #|   if (typeof redirect === "string" && redirect.length > 0) {
  #|     init.redirect = redirect;
  #|   }
  #|   return fetch(url, init);
  #| }

///|
fn opt_timeout_js(v : Int?) -> @runtime.JsAny {
  match v {
    Some(ms) => @js_ffi.js_int(ms)
    None => @js_ffi.js_undefined()
  }
}

///|
fn opt_redirect_js(v : String?) -> @runtime.JsAny {
  match v {
    Some(redirect) => @js_ffi.js_str(redirect)
    None => @js_ffi.js_undefined()
  }
}

///|
pub async fn fetch(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
  cf? : @cf_sys.RequestInitCfProperties,
  timeout_ms? : Int,
  redirect? : String,
) -> FetchResponse raise @runtime.HostError {
  let cf_arg = match cf {
    Some(props) => props.to_js_value()
    None => @js_ffi.js_undefined()
  }
  let resp = @runtime.await_js(
    js_global_fetch(
      url,
      http_method,
      js_pairs_to_js_headers(headers),
      body,
      cf_arg,
      opt_timeout_js(timeout_ms),
      opt_redirect_js(redirect),
    ),
  )
  let bytes = @js_ffi.js_as_bytes(@runtime.await_js(js_resp_bytes(resp)))
  {
    status: js_resp_status(resp),
    headers: js_headers_to_pairs(js_resp_headers(resp)),
    body: bytes,
  }
}

///|
pub async fn fetch_stream(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
  cf? : @cf_sys.RequestInitCfProperties,
  timeout_ms? : Int,
  redirect? : String,
) -> StreamingFetchResponse raise @runtime.HostError {
  let cf_arg = match cf {
    Some(props) => props.to_js_value()
    None => @js_ffi.js_undefined()
  }
  let resp = @runtime.await_js(
    js_global_fetch(
      url,
      http_method,
      js_pairs_to_js_headers(headers),
      body,
      cf_arg,
      opt_timeout_js(timeout_ms),
      opt_redirect_js(redirect),
    ),
  )
  let raw_body = js_resp_body(resp)
  let body = if @js_ffi.js_is_nullish(raw_body) {
    @http.ReadableStream::from_bytes(b"")
  } else {
    @http.ReadableStream::from_js(raw_body)
  }
  {
    status: js_resp_status(resp),
    url: js_prop_str_or(resp, "url", ""),
    redirected: js_prop_bool_or(resp, "redirected", false),
    headers: streaming_headers_from_pairs(
      js_headers_to_pairs(js_resp_headers(resp)),
    ),
    body,
  }
}
