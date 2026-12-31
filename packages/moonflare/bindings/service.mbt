///|
extern "js" fn js_service_fetch(
  svc : @runtime.JsAny,
  url : String,
  http_method : String,
  headers : @runtime.JsAny,
  body : Bytes,
) -> @runtime.JsAny =
  #| (svc, url, method, headers, body) => {
  #|   const m = method.toUpperCase();
  #|   const init = { method: m, headers };
  #|   if (m !== "GET" && m !== "HEAD" && body && body.byteLength > 0) {
  #|     init.body = body;
  #|   }
  #|   return svc.fetch(url, init);
  #| }

///|
extern "js" fn js_service_rpc(
  svc : @runtime.JsAny,
  method_name : String,
  args : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (svc, methodName, args) => Promise.resolve().then(() => svc[methodName](...args))

///|
extern "js" fn js_service_resolve_export(
  ctx : @runtime.JsAny,
  export_name : String,
  props : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ctx, exportName, props) => {
  #|   const exportsObj = (ctx && ctx.exports) || (globalThis.__mf_cf_workers && globalThis.__mf_cf_workers.exports);
  #|   const target = exportsObj ? exportsObj[exportName] : undefined;
  #|   if (target == null) {
  #|     throw new Error(`[moonflare] Missing Cloudflare export "${exportName}"`);
  #|   }
  #|   if (props !== undefined) {
  #|     if (typeof target !== "function") {
  #|       throw new Error(`[moonflare] Cloudflare export "${exportName}" is not callable for props`);
  #|     }
  #|     return target({ props });
  #|   }
  #|   return target;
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
fn ServiceFetcher::resolve_js(self : ServiceFetcher) -> @runtime.JsAny raise @runtime.HostError {
  match self.export_name {
    Some(name) =>
      match self.export_ctx {
        Some(ctx) => {
          let props_js = match self.props {
            Some(p) => @runtime.json_to_js_val(p)
            None => @js_ffi.js_undefined()
          }
          js_service_resolve_export(ctx.raw_js(), name, props_js)
        }
        None =>
          raise @runtime.HostError("Missing ExecutionContext for export binding")
      }
    None => self.env.js_binding(self.binding)
  }
}

///|
pub async fn ServiceFetcher::fetch(
  self : ServiceFetcher,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> FetchResponse raise @runtime.HostError {
  let svc = self.resolve_js()
  let resp = @runtime.await_js(
    js_service_fetch(
      svc,
      url,
      http_method,
      js_pairs_to_js_headers(headers),
      body,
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
/// Invoke a Workers RPC method on this Service binding with raw lossless
/// `@cf_sys.JsValue` arguments and return the raw `@cf_sys.JsValue` result.
pub async fn ServiceFetcher::rpc_js(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[@cf_sys.JsValue] = [],
) -> @cf_sys.JsValue raise @runtime.HostError {
  let svc = self.resolve_js()
  let js_args = @js_ffi.js_array_new()
  for arg in args {
    @js_ffi.js_array_push(js_args, arg)
  }
  @runtime.await_js(js_service_rpc(svc, method_name, js_args))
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
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    @http.Request,
  ) -> @http.Response raise Error,
) -> Unit {
  register_js_service_fetch(class_name, async fn(raw_req, env, ctx) {
    let req = @http.Request::from_js(raw_req)
    let resp = handler(ctx, env, req)
    resp.to_js_response()
  })
}

///|
pub fn on_service_rpc(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    String,
    Array[Json],
  ) -> Json raise Error,
) -> Unit {
  register_js_service_rpc(class_name, async fn(
    method_name,
    raw_args,
    env,
    ctx,
  ) {
    let args : Array[Json] = []
    let len = @js_ffi.js_array_len(raw_args)
    for i = 0; i < len; i = i + 1 {
      args.push(
        @runtime.js_val_to_json_checked(@js_ffi.js_array_get(raw_args, i)),
      )
    }
    let result = handler(ctx, env, method_name, args)
    @runtime.json_to_js_val(result)
  })
}
