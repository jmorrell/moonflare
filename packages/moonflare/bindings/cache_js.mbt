///|
extern "js" fn js_cache_open(name : String) -> @runtime.JsAny =
  #| (name) => (async () => {
  #|   const cachesApi = globalThis.caches;
  #|   if (!cachesApi) throw new Error("Global caches API is not available");
  #|   await cachesApi.open(name);
  #| })();

///|
extern "js" fn js_cache_match(name : @runtime.JsAny, url : String) -> @runtime.JsAny =
  #| (name, url) => (async () => {
  #|   const cachesApi = globalThis.caches;
  #|   if (!cachesApi) throw new Error("Global caches API is not available");
  #|   const cache = name === null || name === undefined ? cachesApi.default : await cachesApi.open(String(name));
  #|   const response = await cache.match(url);
  #|   if (response === null || response === undefined) return null;
  #|   const buf = await response.arrayBuffer();
  #|   return {
  #|     status: response.status,
  #|     headers: response.headers,
  #|     body: new Uint8Array(buf),
  #|   };
  #| })();

///|
extern "js" fn js_cache_put(
  name : @runtime.JsAny,
  url : String,
  status : Int32,
  headers : @runtime.JsAny,
  body : Bytes,
) -> @runtime.JsAny =
  #| (name, url, status, headers, body) => (async () => {
  #|   const cachesApi = globalThis.caches;
  #|   if (!cachesApi) throw new Error("Global caches API is not available");
  #|   const cache = name === null || name === undefined ? cachesApi.default : await cachesApi.open(String(name));
  #|   const init = { status: status | 0, headers: new Headers(headers) };
  #|   const payload = status === 204 || status === 205 || status === 304 ? null : body;
  #|   await cache.put(url, new Response(payload, init));
  #| })();

///|
extern "js" fn js_cache_delete(name : @runtime.JsAny, url : String) -> @runtime.JsAny =
  #| (name, url) => (async () => {
  #|   const cachesApi = globalThis.caches;
  #|   if (!cachesApi) throw new Error("Global caches API is not available");
  #|   const cache = name === null || name === undefined ? cachesApi.default : await cachesApi.open(String(name));
  #|   return Boolean(await cache.delete(url));
  #| })();

///|
fn cache_name_arg(name : String?) -> @runtime.JsAny {
  match name {
    Some(n) => js_from_string(n)
    None => @runtime.js_undefined()
  }
}

///|
pub async fn cache_open(name : String) -> Cache raise @runtime.HostError {
  let _ = @runtime.await_js(js_cache_open(name))
  { name: Some(name) }
}

///|
pub async fn Cache::match_url(
  self : Cache,
  url : String,
) -> FetchResponse? raise @runtime.HostError {
  let res = @runtime.await_js(js_cache_match(cache_name_arg(self.name), url))
  if @runtime.js_is_nullish(res) {
    None
  } else {
    let body = @runtime.js_as_bytes(js_obj_prop(res, "body"))
    Some({
      status: js_prop_int_or(res, "status", 200),
      headers: js_headers_to_pairs(js_obj_prop(res, "headers")),
      body,
    })
  }
}

///|
pub async fn Cache::put_url(
  self : Cache,
  url : String,
  status~ : Int32 = 200,
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_cache_put(
      cache_name_arg(self.name),
      url,
      status,
      js_pairs_to_js_headers(headers),
      body,
    ),
  )
  ()
}

///|
pub async fn Cache::delete_url(
  self : Cache,
  url : String,
) -> Bool raise @runtime.HostError {
  let res = @runtime.await_js(js_cache_delete(cache_name_arg(self.name), url))
  @runtime.js_as_bool(res)
}
