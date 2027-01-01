///|
/// Trait implemented by inputs accepted by `@http.fetch`,
/// `@workers.DurableObjectStub::fetch`, and `@workers.ServiceFetcher::fetch`
/// (`String`, `Url`, and `Request`).
pub(open) trait FetchInput {
  to_fetch_js(Self) -> @cf_sys.JsValue raise @cf_sys.CfError
}

///|
pub impl FetchInput for String with to_fetch_js(self) {
  @cf_sys.js_from_string(self)
}

///|
pub impl FetchInput for Url with to_fetch_js(self) {
  let href = if self.scheme.length() > 0 && self.host.length() > 0 {
    let inner_path = self.inner.pathname() catch { _ => self.pathname }
    if inner_path == self.pathname {
      self.inner.href() catch {
        _ => "\{self.scheme}://\{self.host}\{self.pathname}\{self.search}"
      }
    } else {
      "\{self.scheme}://\{self.host}\{self.pathname}\{self.search}"
    }
  } else {
    "\{self.pathname}\{self.search}"
  }
  @cf_sys.js_from_string(href)
}

///|
pub impl FetchInput for Request with to_fetch_js(self) {
  self.to_js_request()
}

///|
extern "js" fn js_global_fetch_unified(
  input : @cf_sys.JsValue,
  http_method : @cf_sys.JsValue,
  headers : @cf_sys.JsValue,
  body : @cf_sys.JsValue,
  cf : @cf_sys.JsValue,
  timeout_ms : @cf_sys.JsValue,
  redirect : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (input, method, headers, body, cf, timeoutMs, redirect) => {
  #|   try {
  #|     const isReq =
  #|       (typeof Request === "function" && input instanceof Request) ||
  #|       (input !== null &&
  #|         input !== undefined &&
  #|         typeof input === "object" &&
  #|         !(typeof URL === "function" && input instanceof URL) &&
  #|         typeof input.url === "string");
  #|     const hasMethod = method !== undefined;
  #|     const hasHeaders = headers !== undefined;
  #|     const hasBody = body !== undefined;
  #|     const hasCf = cf !== undefined && cf !== null;
  #|     const hasTimeout = timeoutMs !== undefined && timeoutMs !== null;
  #|     const hasRedirect = typeof redirect === "string" && redirect.length > 0;
  #|     if (isReq) {
  #|       if (!hasMethod && !hasHeaders && !hasBody && !hasCf && !hasTimeout && !hasRedirect) {
  #|         return fetch(input);
  #|       }
  #|       const init = {};
  #|       const m = hasMethod ? String(method).toUpperCase() : undefined;
  #|       if (hasMethod) init.method = m;
  #|       if (hasHeaders) init.headers = headers;
  #|       if (hasBody) {
  #|         const effectiveMethod = m || String(input.method || "GET").toUpperCase();
  #|         if (effectiveMethod !== "GET" && effectiveMethod !== "HEAD") {
  #|           init.body = body;
  #|         } else if (body.byteLength > 0) {
  #|           init.body = body;
  #|         }
  #|       }
  #|       if (hasCf) init.cf = cf;
  #|       if (hasTimeout) init.signal = AbortSignal.timeout(Number(timeoutMs));
  #|       if (hasRedirect) init.redirect = redirect;
  #|       if (hasMethod && (m === "GET" || m === "HEAD") && !hasBody && input.body != null) {
  #|         if (!hasHeaders && input.headers) init.headers = input.headers;
  #|         return fetch(input.url, init);
  #|       }
  #|       return fetch(input, init);
  #|     }
  #|     const m = (hasMethod ? String(method) : "GET").toUpperCase();
  #|     const init = { method: m };
  #|     if (hasHeaders) init.headers = headers;
  #|     if (hasBody && m !== "GET" && m !== "HEAD" && body.byteLength > 0) {
  #|       init.body = body;
  #|     }
  #|     if (hasCf) init.cf = cf;
  #|     if (hasTimeout) init.signal = AbortSignal.timeout(Number(timeoutMs));
  #|     if (hasRedirect) init.redirect = redirect;
  #|     return fetch(input, init);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
/// Send an outbound HTTP request and return the native streaming `Response`.
///
/// Accepts any `&FetchInput` (`String`, `Url`, or `Request`):
/// - For `String` or `Url`: `http_method=None` defaults to `"GET"`.
/// - For `Request`: omitting `http_method`, `headers`, or `body` preserves the
///   incoming `Request`'s method, headers, streaming body, and WebSocket
///   upgrade headers untouched; passing `http_method`, `headers`, or `body`
///   overrides them cleanly (matching Web `fetch(request, init)` 1-to-1).
pub async fn fetch(
  input : &FetchInput,
  http_method? : String,
  headers? : &ToHeaders,
  body? : Bytes,
  cf? : @cf_sys.RequestInitCfProperties,
  timeout_ms? : Int,
  redirect? : String,
) -> Response raise @cf_sys.CfError {
  let js_input = input.to_fetch_js()
  let method_arg = match http_method {
    Some(m) => @cf_sys.js_from_string(m)
    None => @cf_sys.js_undefined()
  }
  let headers_arg = match headers {
    Some(h) => @cf_sys.headers_init_to_js(h.to_header_pairs())
    None => @cf_sys.js_undefined()
  }
  let body_arg = match body {
    Some(b) => @cf_sys.js_from_bytes(b)
    None => @cf_sys.js_undefined()
  }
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
  let resp = @cf_sys.await_promise(
    js_global_fetch_unified(
      js_input, method_arg, headers_arg, body_arg, cf_arg, timeout_arg, redirect_arg,
    ),
  )
  Response::from_js(resp)
}
