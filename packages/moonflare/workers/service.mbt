///|
extern "js" fn js_service_rpc(
  svc : @cf_sys.JsValue,
  method_name : String,
  args : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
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
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
/// Wrap an existing `@cf_sys.Fetcher` handle (for example from a service
/// binding, loopback export, or test stub) as a `ServiceFetcher`.
pub fn ServiceFetcher::from_fetcher(
  fetcher : @cf_sys.Fetcher,
) -> ServiceFetcher {
  {
    binding: "",
    env: Env::new(),
    export_ctx: None,
    export_name: None,
    props: None,
    raw_fetcher: Some(fetcher.as_js_value()),
  }
}

///|
pub fn ServiceFetcher::from_exports(
  ctx : &ExportsContext,
  export_name : String,
  props? : Json,
) -> ServiceFetcher {
  {
    binding: "",
    env: Env::new(),
    export_ctx: Some(ctx.raw_exports_ctx()),
    export_name: Some(export_name),
    props,
    raw_fetcher: None,
  }
}

///|
pub fn ServiceFetcher::from_ambient_exports(
  export_name : String,
  props? : Json,
) -> ServiceFetcher {
  {
    binding: "",
    env: Env::new(),
    export_ctx: None,
    export_name: Some(export_name),
    props,
    raw_fetcher: None,
  }
}

///|
fn ServiceFetcher::resolve_js(
  self : ServiceFetcher,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  match self.raw_fetcher {
    Some(f) => return f
    None => ()
  }
  match self.export_name {
    Some(name) => {
      let raw_ctx = match self.export_ctx {
        Some(ctx) => ctx
        None => @cf_sys.js_undefined()
      }
      let props_js = match self.props {
        Some(p) => @cf_sys.json_to_js_value(p)
        None => @cf_sys.js_undefined()
      }
      unwrap_sync_envelope(js_service_resolve_export(raw_ctx, name, props_js))
    }
    None => self.env.js_binding(self.binding)
  }
}

///|
/// Return the underlying `@cf_sys.Fetcher` handle for this service binding.
pub fn ServiceFetcher::raw_fetcher(
  self : ServiceFetcher,
) -> @cf_sys.Fetcher raise @cf_sys.CfError {
  @cf_sys.Fetcher::from_js_value(self.resolve_js())
}

///|
/// Send an HTTP request (accepting any `&@http.FetchInput` — `String`,
/// `@http.Url`, or `@http.Request`, including WebSocket upgrades and streaming
/// bodies) to this Service binding and return the native streaming
/// `@http.Response`.
///
/// When `input` is an `@http.Request`, omitting `http_method`, `headers`, or
/// `body` preserves the incoming request's method, headers, streaming body,
/// and WebSocket upgrade headers untouched; passing them overrides cleanly.
pub async fn ServiceFetcher::fetch(
  self : ServiceFetcher,
  input : &@http.FetchInput,
  http_method? : @http.Method,
  headers? : &@http.ToHeaders,
  body? : Bytes,
) -> @http.Response raise @cf_sys.CfError {
  fetcher_fetch_unified(self.resolve_js(), input, http_method, headers, body)
}

///|
/// Invoke a Workers RPC method on this Service binding with raw lossless
/// `@cf_sys.JsValue` arguments and return the raw `@cf_sys.JsValue` result.
pub async fn ServiceFetcher::rpc_js(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[@cf_sys.JsValue] = [],
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  let svc = self.resolve_js()
  @cf_sys.await_promise(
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
) -> StructuredValue raise @cf_sys.CfError {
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
) -> Json raise @cf_sys.CfError {
  let js_args : Array[@cf_sys.JsValue] = Array(capacity=args.length())
  for arg in args {
    js_args.push(@cf_sys.json_to_js_value(arg))
  }
  let res = self.rpc_js(method_name, args=js_args)
  defer js_dispose_rpc_value(res)
  @cf_sys.js_to_json_checked(res)
}

///|
pub fn on_service_fetch(
  class_name : String,
  handler : async (ExecutionContext, Env, @http.Request) -> @http.Response raise Error,
) -> Unit {
  js_set_class_sink("serviceFetch", class_name, fn(
    raw_req : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let req = @http.Request::from_js(raw_req)
      let resp = handler(ExecutionContext::from_js(ctx), Env::from_js(env), req)
      resp.to_js_response()
    })
  })
}

///|
pub fn on_service_rpc(
  class_name : String,
  handler : async (ExecutionContext, Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  js_set_class_sink("serviceRpc", class_name, fn(
    method_name : String,
    raw_args : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let args = decode_json_array_checked(raw_args)
      let result = handler(
        ExecutionContext::from_js(ctx),
        Env::from_js(env),
        method_name,
        args,
      )
      @cf_sys.json_to_js_value(result)
    })
  })
}
