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
extern "js" fn js_fetch_unified(
  fetcher : @cf_sys.JsValue,
  input : @cf_sys.JsValue,
  http_method : @cf_sys.JsValue,
  headers : @cf_sys.JsValue,
  body : @cf_sys.JsValue,
  cf : @cf_sys.JsValue,
  timeout_ms : @cf_sys.JsValue,
  redirect : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (fetcher, input, method, headers, body, cf, timeoutMs, redirect) => {
  #|   const callFetch = (target, init) => {
  #|     if (fetcher !== undefined && fetcher !== null) {
  #|       return init === undefined ? fetcher.fetch(target) : fetcher.fetch(target, init);
  #|     }
  #|     return init === undefined ? fetch(target) : fetch(target, init);
  #|   };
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
  #|         return callFetch(input);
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
  #|         return callFetch(input.url, init);
  #|       }
  #|       return callFetch(input, init);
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
  #|     return callFetch(input, init);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
/// Redirect handling policy for `@http.fetch` (`RequestRedirect`: `"follow"`,
/// `"error"`, or `"manual"`).
#derive(Eq, Debug)
pub(all) enum FetchRedirect {
  Follow
  /// Reject the request on redirect responses. In `workerd`, this requires
  /// `compatibilityFlags: ["fetch_redirect_error"]` (or a compatibility date
  /// that enables it by default).
  Error
  Manual
}

///|
pub fn FetchRedirect::to_string(self : FetchRedirect) -> String {
  match self {
    Follow => "follow"
    Error => "error"
    Manual => "manual"
  }
}

///|
pub impl Show for FetchRedirect with output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Send an outbound HTTP request and return the native streaming `Response`.
///
/// Accepts any `&FetchInput` (`String`, `Url`, or `Request`):
/// - For `String` or `Url`: omitting `http_method` defaults to `Get`.
/// - For `Request`: omitting `http_method`, `headers`, or `body` preserves the
///   incoming `Request`'s method, headers, streaming body, and WebSocket
///   upgrade headers untouched; passing `http_method`, `headers`, or `body`
///   overrides them cleanly (matching Web `fetch(request, init)` 1-to-1).
pub async fn fetch(
  input : &FetchInput,
  http_method? : Method,
  headers? : &ToHeaders,
  body? : Bytes,
  cf? : @cf_sys.RequestInitCfProperties,
  timeout_ms? : Int,
  redirect? : FetchRedirect,
) -> Response raise @cf_sys.CfError {
  let js_input = input.to_fetch_js()
  let method_arg = match http_method {
    Some(m) => @cf_sys.js_from_string(m.to_string())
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
    Some(r) => @cf_sys.js_from_string(r.to_string())
    None => @cf_sys.js_undefined()
  }
  let resp = @cf_sys.await_promise(
    js_fetch_unified(
      @cf_sys.js_undefined(),
      js_input,
      method_arg,
      headers_arg,
      body_arg,
      cf_arg,
      timeout_arg,
      redirect_arg,
    ),
  )
  Response::from_js(resp)
}

///|
/// Send an HTTP request through a Cloudflare `@cf_sys.Fetcher` binding and
/// return the native streaming `Response`. Accepts any `&FetchInput` (`String`,
/// `Url`, or `Request`).
pub async fn fetch_via(
  fetcher : @cf_sys.Fetcher,
  input : &FetchInput,
  http_method? : Method,
  headers? : &ToHeaders,
  body? : Bytes,
) -> Response raise @cf_sys.CfError {
  let js_input = input.to_fetch_js()
  let method_arg = match http_method {
    Some(m) => @cf_sys.js_from_string(m.to_string())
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
  let resp = @cf_sys.await_promise(
    js_fetch_unified(
      fetcher.as_js_value(),
      js_input,
      method_arg,
      headers_arg,
      body_arg,
      @cf_sys.js_undefined(),
      @cf_sys.js_undefined(),
      @cf_sys.js_undefined(),
    ),
  )
  Response::from_js(resp)
}

///|
/// Look up a cached response in a Cloudflare `@cf_sys.Cache` using any
/// `&FetchInput` (`String`, `Url`, or `Request`).
pub async fn cache_match(
  cache : @cf_sys.Cache,
  input : &FetchInput,
  options? : @cf_sys.CacheQueryOptions,
) -> Response? raise @cf_sys.CfError {
  let js_input = input.to_fetch_js()
  match cache.match_(js_input, options?) {
    Some(resp) => Some(Response::from_cf(resp))
    None => None
  }
}

///|
/// Store an `@http.Response` in a Cloudflare `@cf_sys.Cache` under any
/// `&FetchInput` (`String`, `Url`, or `Request`).
pub async fn cache_put(
  cache : @cf_sys.Cache,
  input : &FetchInput,
  resp : Response,
) -> Unit raise @cf_sys.CfError {
  let js_input = input.to_fetch_js()
  cache.put(js_input, resp.to_cf())
}
