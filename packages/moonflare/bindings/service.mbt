///|
extern "js" fn js_service_rpc(
  svc : @cf_sys.JsValue,
  method_name : String,
  args : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (svc, methodName, args) => Promise.resolve().then(() => svc[methodName](...args))

///|
extern "js" fn js_service_resolve_export(
  ctx : @cf_sys.JsValue,
  export_name : String,
  props : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (ctx, exportName, props) => {
  #|   try {
  #|     const exportsObj = (ctx && ctx.exports) || (globalThis.__mf_cf_workers && globalThis.__mf_cf_workers.exports);
  #|     const target = exportsObj ? exportsObj[exportName] : undefined;
  #|     if (target == null) {
  #|       return { ok: false, error: `[moonflare] Missing Cloudflare export "${exportName}"` };
  #|     }
  #|     if (props !== undefined) {
  #|       if (typeof target !== "function") {
  #|         return { ok: false, error: `[moonflare] Cloudflare export "${exportName}" is not callable for props` };
  #|       }
  #|       return { ok: true, value: target({ props }) };
  #|     }
  #|     return { ok: true, value: target };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
pub fn ServiceFetcher::from_exports(
  ctx : @runtime.ExecutionContext,
  export_name : String,
  props? : Json,
) -> ServiceFetcher {
  {
    binding: "",
    env: @runtime.Env::new(),
    export_ctx: Some(ctx),
    export_name: Some(export_name),
    props,
  }
}

///|
fn ServiceFetcher::resolve_js(
  self : ServiceFetcher,
) -> @cf_sys.JsValue raise @runtime.HostError {
  match self.export_name {
    Some(name) =>
      match self.export_ctx {
        Some(ctx) => {
          let props_js = match self.props {
            Some(p) => @runtime.json_to_js_val(p)
            None => @cf_sys.js_undefined()
          }
          unwrap_sync_envelope(
            js_service_resolve_export(ctx.raw_js(), name, props_js),
          )
        }
        None =>
          raise @runtime.HostError(
            "Missing ExecutionContext for export binding",
          )
      }
    None => self.env.js_binding(self.binding)
  }
}

///|
/// Return the underlying `@cf_sys.Fetcher` handle for this service binding.
pub fn ServiceFetcher::raw_fetcher(
  self : ServiceFetcher,
) -> @cf_sys.Fetcher raise @runtime.HostError {
  @cf_sys.Fetcher::from_js_value(self.resolve_js())
}

///|
/// Send an HTTP request to this Service binding via `@cf_sys.Fetcher::fetch`
/// and return the native streaming `@http.Response`.
pub async fn ServiceFetcher::fetch(
  self : ServiceFetcher,
  url : String,
  http_method~ : String = "GET",
  headers? : &@http.ToHeaders,
  body~ : Bytes = b"",
) -> @http.Response raise @runtime.HostError {
  let fetcher = self.raw_fetcher()
  let init = build_request_init(http_method, headers, body)
  let resp = fetcher.fetch(@cf_sys.js_from_string(url), init~) catch {
    err => raise to_host_err(err)
  }
  @http.Response::from_js(resp.as_js_value())
}

///|
/// Forward an incoming `@http.Request` (method, headers, streaming body,
/// WebSocket upgrade) directly to this Service binding.
pub async fn ServiceFetcher::fetch_request(
  self : ServiceFetcher,
  req : @http.Request,
) -> @http.Response raise @runtime.HostError {
  let fetcher = self.raw_fetcher()
  let js_req = req.to_js_request()
  let resp = fetcher.fetch(js_req) catch {
    err => raise to_host_err(err)
  }
  @http.Response::from_js(resp.as_js_value())
}

///|
/// Invoke a Workers RPC method on this Service binding with raw lossless
/// `@cf_sys.JsValue` arguments and return the raw `@cf_sys.JsValue` result.
pub async fn ServiceFetcher::rpc_js(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[@cf_sys.JsValue] = [],
) -> @cf_sys.JsValue raise @runtime.HostError {
  let svc = self.resolve_js()
  @runtime.await_js(
    js_service_rpc(svc, method_name, @cf_sys.js_array_from_values(args)),
  )
}

///|
/// Invoke a Workers RPC method on this Service binding using lossless
/// `StructuredValue` arguments and return value.
pub async fn ServiceFetcher::rpc_structured(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[StructuredValue] = [],
) -> StructuredValue raise @runtime.HostError {
  let js_args : Array[@cf_sys.JsValue] = Array(capacity=args.length())
  for arg in args {
    js_args.push(arg.to_js_value())
  }
  let res = self.rpc_js(method_name, args=js_args)
  defer js_dispose_rpc_value(res)
  StructuredValue::from_js_value(res)
}

///|
pub async fn ServiceFetcher::rpc(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[Json] = [],
) -> Json raise @runtime.HostError {
  let js_args : Array[@cf_sys.JsValue] = Array(capacity=args.length())
  for arg in args {
    js_args.push(@runtime.json_to_js_val(arg))
  }
  let res = self.rpc_js(method_name, args=js_args)
  defer js_dispose_rpc_value(res)
  @runtime.js_val_to_json_checked(res)
}

///|
pub fn on_service_fetch(
  class_name : String,
  handler : async (@runtime.ExecutionContext, @runtime.Env, @http.Request) -> @http.Response raise Error,
) -> Unit {
  js_set_class_sink("serviceFetch", class_name, fn(
    raw_req : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let req = @http.Request::from_js(raw_req)
      let resp = handler(
        @runtime.ExecutionContext::from_js(ctx),
        @runtime.Env::from_js(env),
        req,
      )
      resp.to_js_response()
    })
  })
}

///|
pub fn on_service_rpc(
  class_name : String,
  handler : async (@runtime.ExecutionContext, @runtime.Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  js_set_class_sink("serviceRpc", class_name, fn(
    method_name : String,
    raw_args : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let args = decode_json_array_checked(raw_args)
      let result = handler(
        @runtime.ExecutionContext::from_js(ctx),
        @runtime.Env::from_js(env),
        method_name,
        args,
      )
      @runtime.json_to_js_val(result)
    })
  })
}
