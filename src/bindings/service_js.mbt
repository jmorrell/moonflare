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
  #| (svc, methodName, args) => {
  #|   return Promise.resolve().then(async () => {
  #|     const result = await svc[methodName](...args);
  #|     if (result == null) return null;
  #|     let snapshot;
  #|     try {
  #|       // Snapshot BEFORE disposing so the RPC value's contents survive.
  #|       const json = JSON.stringify(result);
  #|       snapshot = json === undefined ? null : JSON.parse(json);
  #|     } finally {
  #|       if (typeof result[Symbol.dispose] === "function") {
  #|         try {
  #|           result[Symbol.dispose]();
  #|         } catch {
  #|           // ignore dispose errors
  #|         }
  #|       }
  #|     }
  #|     return snapshot;
  #|   });
  #| }

///|
pub async fn ServiceFetcher::fetch(
  self : ServiceFetcher,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> FetchResponse raise @runtime.HostError {
  let svc = self.env.js_binding(self.binding)
  let resp = @runtime.await_js(
    js_service_fetch(
      svc,
      url,
      http_method,
      js_pairs_to_js_headers(headers),
      body,
    ),
  )
  let bytes = @runtime.js_as_bytes(@runtime.await_js(js_resp_bytes(resp)))
  {
    status: js_resp_status(resp),
    headers: js_headers_to_pairs(js_resp_headers(resp)),
    body: bytes,
  }
}

///|
pub async fn ServiceFetcher::rpc(
  self : ServiceFetcher,
  method_name : String,
  args~ : Array[Json] = [],
) -> Json raise @runtime.HostError {
  let svc = self.env.js_binding(self.binding)
  let js_args = js_array_new()
  for arg in args {
    js_array_push(js_args, @runtime.json_to_js_val(arg))
  }
  let res = @runtime.await_js(js_service_rpc(svc, method_name, js_args))
  @runtime.js_val_to_json(res)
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
  @runtime.register_js_service_rpc(class_name, async fn(
    method_name,
    raw_args,
    env,
    ctx,
  ) {
    let args : Array[Json] = []
    let len = js_array_len(raw_args)
    for i = 0; i < len; i = i + 1 {
      args.push(@runtime.js_val_to_json(js_array_get(raw_args, i)))
    }
    let result = handler(ctx, env, method_name, args)
    @runtime.json_to_js_val(result)
  })
}
