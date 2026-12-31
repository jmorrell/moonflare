///|
extern "js" fn js_global_fetch(
  url : String,
  http_method : String,
  headers : @cf_sys.JsValue,
  body : Bytes,
  cf : @cf_sys.JsValue,
  timeout_ms : @cf_sys.JsValue,
  redirect : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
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
/// Send an outbound HTTP request and return the native streaming `@http.Response`.
pub async fn fetch(
  url : String,
  http_method~ : String = "GET",
  headers? : &@http.ToHeaders,
  body~ : Bytes = b"",
  cf? : @cf_sys.RequestInitCfProperties,
  timeout_ms? : Int32,
  redirect? : String,
) -> @http.Response raise @runtime.HostError {
  let cf_arg = match cf {
    Some(props) => props.to_js_value()
    None => @cf_sys.js_undefined()
  }
  let timeout_arg = match timeout_ms {
    Some(ms) => @cf_sys.js_from_int(ms)
    None => @cf_sys.js_undefined()
  }
  let redirect_arg = match redirect {
    Some(r) => @cf_sys.js_from_string(r)
    None => @cf_sys.js_undefined()
  }
  let resp = @runtime.await_js(
    js_global_fetch(
      url,
      http_method,
      headers_opt_to_js(headers),
      body,
      cf_arg,
      timeout_arg,
      redirect_arg,
    ),
  )
  @http.Response::from_js(resp)
}
