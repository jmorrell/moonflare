///|
extern "js" fn js_ws_msg_is_string(msg : @cf_sys.JsValue) -> Bool =
  #| (msg) => typeof msg === "string"

///|
extern "js" fn js_do_namespace_from_exports(
  ctx : @cf_sys.JsValue,
  export_name : String,
) -> @cf_sys.JsValue =
  #| (ctx, exportName) => {
  #|   try {
  #|     const exportsObj = (ctx && ctx.exports) || (globalThis.__mf_cf_workers && globalThis.__mf_cf_workers.exports);
  #|     const ns = exportsObj ? exportsObj[exportName] : undefined;
  #|     if (ns == null) {
  #|       return { ok: false, error: `[moonflare] Missing Cloudflare Durable Object export "${exportName}"` };
  #|     }
  #|     return { ok: true, value: ns };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_resolve_stub(
  ns : @cf_sys.JsValue,
  name : @cf_sys.JsValue,
  id : @cf_sys.JsValue,
  location_hint : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (ns, name, id, locationHint) => {
  #|   try {
  #|     const doId = id != null ? ns.idFromString(id) : ns.idFromName(name ?? "default");
  #|     const opts = locationHint != null ? { locationHint: String(locationHint) } : undefined;
  #|     return { ok: true, value: opts ? ns.get(doId, opts) : ns.get(doId) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_dispose_rpc_value(v : @cf_sys.JsValue) -> Unit =
  #| (v) => {
  #|   if (v != null && typeof Symbol !== "undefined" && typeof v[Symbol.dispose] === "function") {
  #|     try { v[Symbol.dispose](); } catch {}
  #|   }
  #| }

///|
extern "js" fn js_do_new_unique_id(
  ns : @cf_sys.JsValue,
  jurisdiction : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (ns, jurisdiction) => {
  #|   try {
  #|     if (typeof ns.newUniqueId !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object namespace does not implement newUniqueId()" };
  #|     }
  #|     const id = jurisdiction != null
  #|       ? ns.newUniqueId({ jurisdiction: String(jurisdiction) })
  #|       : ns.newUniqueId();
  #|     return { ok: true, value: String(id) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_storage_get(
  storage : @cf_sys.JsValue,
  key : String,
) -> @cf_sys.JsPromise =
  #| (s, k) => {
  #|   try { return s.get(k); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_put(
  storage : @cf_sys.JsValue,
  key : String,
  value : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, k, v) => {
  #|   try { return s.put(k, v); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_delete(
  storage : @cf_sys.JsValue,
  key : String,
) -> @cf_sys.JsPromise =
  #| (s, k) => {
  #|   try { return s.delete(k); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_delete_many(
  storage : @cf_sys.JsValue,
  keys : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, keys, opts) => {
  #|   try { return opts !== undefined ? s.delete(keys, opts) : s.delete(keys); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_delete_all(
  storage : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, opts) => {
  #|   try { return opts !== undefined ? s.deleteAll(opts) : s.deleteAll(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_list(
  storage : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, opts) => {
  #|   try { return s.list(opts).then((map) => Array.from(map.entries())); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_set_alarm(
  storage : @cf_sys.JsValue,
  ms : Double,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, ms, opts) => {
  #|   try { return opts !== undefined ? s.setAlarm(ms, opts) : s.setAlarm(ms); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_get_alarm(
  storage : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, opts) => {
  #|   try { return opts !== undefined ? s.getAlarm(opts) : s.getAlarm(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_delete_alarm(
  storage : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (s, opts) => {
  #|   try { return opts !== undefined ? s.deleteAlarm(opts) : s.deleteAlarm(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_sql_exec_sync(
  storage : @cf_sys.JsValue,
  query : String,
  params : @cf_sys.JsValue,
  raw_mode : Bool,
) -> @cf_sys.JsValue =
  #| (s, query, params, rawMode) => {
  #|   try {
  #|     if (!s || !s.sql || typeof s.sql.exec !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")" };
  #|     }
  #|     const cur = s.sql.exec(query, ...params);
  #|     const rows = rawMode
  #|       ? Array.from(cur.raw(), (row) => (Array.isArray(row) ? row : Array.from(row)))
  #|       : cur.toArray();
  #|     return {
  #|       ok: true,
  #|       value: {
  #|         rows,
  #|         columnNames: Array.isArray(cur.columnNames) ? cur.columnNames : [],
  #|         rowsRead: Number(cur.rowsRead || 0),
  #|         rowsWritten: Number(cur.rowsWritten || 0),
  #|       },
  #|     };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_sql_decode_cell(
  v : @cf_sys.JsValue,
  mk_null : () -> SqlValue,
  mk_int_f64 : (Double) -> SqlValue,
  mk_int_hi_lo : (Int32, Int32) -> SqlValue,
  mk_real : (Double) -> SqlValue,
  mk_text : (String) -> SqlValue,
  mk_blob : (Bytes) -> SqlValue,
) -> SqlValue =
  #| (v, mkNull, mkIntF64, mkIntHiLo, mkReal, mkText, mkBlob) => {
  #|   if (v === null || v === undefined) return mkNull();
  #|   const t = typeof v;
  #|   if (t === "string") return mkText(v);
  #|   if (t === "bigint") {
  #|     const i64 = BigInt.asIntN(64, v);
  #|     const hi = Number((i64 >> 32n) & 0xffffffffn) | 0;
  #|     const lo = Number(i64 & 0xffffffffn) | 0;
  #|     return mkIntHiLo(hi, lo);
  #|   }
  #|   if (t === "number") return Number.isSafeInteger(v) ? mkIntF64(v) : mkReal(v);
  #|   if (t === "boolean") return mkIntF64(v ? 1 : 0);
  #|   if (v instanceof ArrayBuffer) return mkBlob(new Uint8Array(v).slice());
  #|   if (ArrayBuffer.isView(v)) {
  #|     return mkBlob(new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice());
  #|   }
  #|   return mkText(typeof v === "object" ? JSON.stringify(v) : String(v));
  #| }

///|
extern "js" fn js_do_sql_database_size_sync(
  storage : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (s) => {
  #|   try {
  #|     if (!s || !s.sql) {
  #|       return { ok: false, error: "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")" };
  #|     }
  #|     return { ok: true, value: Number(s.sql.databaseSize || 0) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_kv_list_sync(
  kv : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (kv, opts) => {
  #|   try {
  #|     const res = kv.list(opts);
  #|     let entries;
  #|     if (res && typeof res[Symbol.iterator] === "function") entries = Array.from(res);
  #|     else if (res && typeof res.entries === "function") entries = Array.from(res.entries());
  #|     else if (res && typeof res === "object") entries = Object.entries(res);
  #|     else entries = [];
  #|     return { ok: true, value: entries };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_storage_transaction_sync(
  storage : @cf_sys.JsValue,
  callback : () -> Int32,
) -> @cf_sys.JsValue =
  #| (s, cb) => {
  #|   if (!s || typeof s.transactionSync !== "function") {
  #|     return { ok: false, error: "[moonflare] Durable Object storage.transactionSync requires a SQLite-backed Durable Object" };
  #|   }
  #|   const SENTINEL = "__mf_tx_sync_rollback__";
  #|   let rolledBack = false;
  #|   try {
  #|     s.transactionSync(() => {
  #|       if (cb() === 0) {
  #|         rolledBack = true;
  #|         throw new Error(SENTINEL);
  #|       }
  #|     });
  #|     return { ok: true, value: true };
  #|   } catch (err) {
  #|     if (rolledBack && err && err.message === SENTINEL) {
  #|       return { ok: true, value: false };
  #|     }
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_state_id(state : @cf_sys.JsValue) -> String =
  #| (state) => state && state.id ? String(state.id.toString()) : ""

///|
extern "js" fn js_do_state_name(state : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (state) => state && state.id && state.id.name != null ? String(state.id.name) : null

///|
extern "js" fn js_do_state_accept_websocket(
  state : @cf_sys.JsValue,
  ws : @cf_sys.JsValue,
  tags : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, ws, tags) => {
  #|   try {
  #|     if (typeof state.acceptWebSocket !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement acceptWebSocket()" };
  #|     }
  #|     state.acceptWebSocket(ws, tags);
  #|     return { ok: true, value: undefined };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_get_websockets(
  state : @cf_sys.JsValue,
  tag : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, tag) => {
  #|   try {
  #|     if (typeof state.getWebSockets !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement getWebSockets()" };
  #|     }
  #|     const list = tag != null ? state.getWebSockets(String(tag)) : state.getWebSockets();
  #|     return { ok: true, value: Array.from(list || []) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_get_tags(
  state : @cf_sys.JsValue,
  ws : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, ws) => {
  #|   try {
  #|     if (typeof state.getTags !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement getTags()" };
  #|     }
  #|     return { ok: true, value: Array.from(state.getTags(ws) || []) };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_set_ws_auto_response(
  state : @cf_sys.JsValue,
  request : String,
  response : String,
) -> @cf_sys.JsValue =
  #| (state, request, response) => {
  #|   try {
  #|     if (typeof state.setWebSocketAutoResponse !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement setWebSocketAutoResponse()" };
  #|     }
  #|     const PairCtor = typeof WebSocketRequestResponsePair === "function"
  #|       ? WebSocketRequestResponsePair
  #|       : (globalThis && globalThis.WebSocketRequestResponsePair);
  #|     const pair = typeof PairCtor === "function"
  #|       ? new PairCtor(request, response)
  #|       : { request, response };
  #|     state.setWebSocketAutoResponse(pair);
  #|     return { ok: true, value: undefined };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_abort(
  state : @cf_sys.JsValue,
  reason : @cf_sys.JsValue,
) -> Unit =
  #| (state, reason) => {
  #|   if (state && typeof state.abort === "function") {
  #|     if (reason !== undefined) state.abort(reason);
  #|     else state.abort();
  #|   }
  #| }

///|
extern "js" fn js_do_state_get_ws_auto_response_timestamp(
  state : @cf_sys.JsValue,
  ws : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, ws) => {
  #|   try {
  #|     if (typeof state.getWebSocketAutoResponseTimestamp !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement getWebSocketAutoResponseTimestamp()" };
  #|     }
  #|     const ts = state.getWebSocketAutoResponseTimestamp(ws);
  #|     if (ts == null) return { ok: true, value: null };
  #|     if (ts instanceof Date) return { ok: true, value: ts.getTime() };
  #|     if (typeof ts === "number") return { ok: true, value: ts };
  #|     return { ok: true, value: null };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_set_hibernatable_ws_event_timeout(
  state : @cf_sys.JsValue,
  timeout_ms : Int32,
) -> @cf_sys.JsValue =
  #| (state, timeoutMs) => {
  #|   try {
  #|     if (typeof state.setHibernatableWebSocketEventTimeout !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement setHibernatableWebSocketEventTimeout()" };
  #|     }
  #|     state.setHibernatableWebSocketEventTimeout(timeoutMs);
  #|     return { ok: true, value: undefined };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_broadcast_text(
  state : @cf_sys.JsValue,
  text : String,
  tag : @cf_sys.JsValue,
  exclude : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, text, tag, exclude) => {
  #|   try {
  #|     if (typeof state.getWebSockets !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object state does not implement getWebSockets()" };
  #|     }
  #|     const list = tag !== undefined ? state.getWebSockets(String(tag)) : state.getWebSockets();
  #|     let sent = 0;
  #|     for (const ws of list || []) {
  #|       if (exclude !== undefined && ws === exclude) continue;
  #|       try {
  #|         ws.send(text);
  #|         sent += 1;
  #|       } catch {}
  #|     }
  #|     return { ok: true, value: sent };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn js_do_state_block_concurrency_while(
  state : @cf_sys.JsValue,
  run : () -> @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (state, run) => {
  #|   try {
  #|     if (typeof state.blockConcurrencyWhile !== "function") {
  #|       return Promise.reject(new Error("[moonflare] Durable Object state does not implement blockConcurrencyWhile()"));
  #|     }
  #|     return state.blockConcurrencyWhile(() => run());
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_do_state_wait_until(
  state : @cf_sys.JsValue,
  promise : @cf_sys.JsValue,
) -> Unit =
  #| (state, promise) => {
  #|   if (state && typeof state.waitUntil === "function") state.waitUntil(promise);
  #| }

///|
extern "js" fn js_do_has_cached_instance(owner : @cf_sys.JsValue) -> Bool =
  #| (owner) => Boolean(owner && typeof owner === "object" && Object.prototype.hasOwnProperty.call(owner, "__mf_do_instance"))

///|
extern "js" fn js_do_get_cached_instance(
  owner : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (owner) => owner.__mf_do_instance

///|
extern "js" fn js_do_set_cached_instance(
  owner : @cf_sys.JsValue,
  inst : @cf_sys.JsValue,
) -> Unit =
  #| (owner, inst) => {
  #|   if (owner && typeof owner === "object") {
  #|     Object.defineProperty(owner, "__mf_do_instance", {
  #|       value: inst,
  #|       writable: true,
  #|       configurable: true,
  #|       enumerable: false,
  #|     });
  #|   }
  #| }

///|
extern "js" fn js_do_state_is_stale(state : @cf_sys.JsValue) -> Bool =
  #| (s) => Boolean(s && typeof s.__mf_is_stale === "function" && s.__mf_is_stale())

///|
pub struct DurableObjectNamespace {
  binding : String
  priv env : Env
  priv ctx : @cf_sys.JsValue?
  priv export_name : String?
}

///|
pub fn durable_object(env : Env, binding : String) -> DurableObjectNamespace {
  { binding, env, ctx: None, export_name: None, }
}

///|
pub fn DurableObjectNamespace::from_exports(
  ctx : &ExportsContext,
  export_name : String,
) -> DurableObjectNamespace {
  {
    binding: "",
    env: Env::new(),
    ctx: Some(ctx.raw_exports_ctx()),
    export_name: Some(export_name),
  }
}

///|
pub fn DurableObjectNamespace::from_ambient_exports(
  export_name : String,
) -> DurableObjectNamespace {
  { binding: "", env: Env::new(), ctx: None, export_name: Some(export_name) }
}

///|
fn resolve_do_namespace_js(
  binding : String,
  env : Env,
  ctx : @cf_sys.JsValue?,
  export_name : String?,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  match export_name {
    Some(name) => {
      let raw_ctx = match ctx {
        Some(c) => c
        None => @cf_sys.js_undefined()
      }
      unwrap_sync_envelope(js_do_namespace_from_exports(raw_ctx, name))
    }
    None => env.js_binding(binding)
  }
}

///|
fn resolve_do_stub_js(
  binding : String,
  env : Env,
  ctx : @cf_sys.JsValue?,
  export_name : String?,
  name : String?,
  id : String?,
  location_hint : String?,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  let ns = resolve_do_namespace_js(binding, env, ctx, export_name)
  let name_arg = match name {
    Some(n) => @cf_sys.js_from_string(n)
    None => @cf_sys.js_undefined()
  }
  let id_arg = match id {
    Some(i) => @cf_sys.js_from_string(i)
    None => @cf_sys.js_undefined()
  }
  let location_arg = match location_hint {
    Some(h) => @cf_sys.js_from_string(h)
    None => @cf_sys.js_undefined()
  }
  unwrap_sync_envelope(js_do_resolve_stub(ns, name_arg, id_arg, location_arg))
}

///|
pub struct DurableObjectStub {
  binding : String
  name : String?
  id : String?
  location_hint : String?
  priv env : Env
  priv ctx : @cf_sys.JsValue?
  priv export_name : String?
  priv mut cached_stub : @cf_sys.JsValue?
}

///|
pub fn DurableObjectNamespace::get_by_name(
  self : DurableObjectNamespace,
  name : String,
  location_hint? : String,
) -> DurableObjectStub {
  let cached_stub : @cf_sys.JsValue? = Some(
    resolve_do_stub_js(
      self.binding,
      self.env,
      self.ctx,
      self.export_name,
      Some(name),
      None,
      location_hint,
    ),
  ) catch {
    _ => None
  }
  {
    binding: self.binding,
    name: Some(name),
    id: None,
    location_hint,
    env: self.env,
    ctx: self.ctx,
    export_name: self.export_name,
    cached_stub,
  }
}

///|
pub fn DurableObjectNamespace::get_by_id(
  self : DurableObjectNamespace,
  id : String,
  location_hint? : String,
) -> DurableObjectStub {
  let cached_stub : @cf_sys.JsValue? = Some(
    resolve_do_stub_js(
      self.binding,
      self.env,
      self.ctx,
      self.export_name,
      None,
      Some(id),
      location_hint,
    ),
  ) catch {
    _ => None
  }
  {
    binding: self.binding,
    name: None,
    id: Some(id),
    location_hint,
    env: self.env,
    ctx: self.ctx,
    export_name: self.export_name,
    cached_stub,
  }
}

///|
pub fn DurableObjectNamespace::new_unique_id(
  self : DurableObjectNamespace,
  jurisdiction? : String,
) -> String raise @cf_sys.CfError {
  let ns = resolve_do_namespace_js(
    self.binding,
    self.env,
    self.ctx,
    self.export_name,
  )
  let jurisdiction_arg = match jurisdiction {
    Some(j) => @cf_sys.js_from_string(j)
    None => @cf_sys.js_undefined()
  }
  @cf_sys.js_as_string(
    unwrap_sync_envelope(js_do_new_unique_id(ns, jurisdiction_arg)),
  )
}

///|
fn DurableObjectStub::resolve_stub_js(
  self : DurableObjectStub,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  match self.cached_stub {
    Some(stub) => stub
    None => {
      let stub = resolve_do_stub_js(
        self.binding,
        self.env,
        self.ctx,
        self.export_name,
        self.name,
        self.id,
        self.location_hint,
      )
      self.cached_stub = Some(stub)
      stub
    }
  }
}

///|
/// Forward an HTTP request (accepting any `&@http.FetchInput` — `String`,
/// `@http.Url`, or `@http.Request`, including WebSocket 101 upgrades and
/// streaming responses) to this Durable Object and return `@http.Response`.
///
/// When `input` is an `@http.Request`, omitting `http_method`, `headers`, or
/// `body` preserves the incoming request's method, headers, streaming body,
/// and WebSocket upgrade headers untouched; passing them overrides cleanly.
pub async fn DurableObjectStub::fetch(
  self : DurableObjectStub,
  input : &@http.FetchInput,
  http_method? : @http.Method,
  headers? : &@http.ToHeaders,
  body? : Bytes,
) -> @http.Response raise @cf_sys.CfError {
  errdefer {
    self.cached_stub = None
  }
  fetcher_fetch_unified(
    self.resolve_stub_js(),
    input,
    http_method,
    headers,
    body,
  )
}

///|
/// Invoke a Workers RPC method on this Durable Object stub with raw lossless
/// `@cf_sys.JsValue` arguments and return the raw `@cf_sys.JsValue` result.
pub async fn DurableObjectStub::rpc_js(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[@cf_sys.JsValue] = [],
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  errdefer {
    self.cached_stub = None
  }
  let stub = self.resolve_stub_js()
  @cf_sys.await_promise(
    js_service_rpc(stub, method_name, @cf_sys.js_array_from_values(args)),
  )
}

///|
/// Retry a Durable Object RPC or fetch call with exponential backoff ONLY
/// when it raises a `@cf_sys.CfError` where `is_retryable() && !is_overloaded()`.
pub async fn[T] retry_do_rpc(
  max_attempts~ : Int32 = 3,
  base_delay_ms~ : Int32 = 25,
  work : async () -> T raise Error,
) -> T raise Error {
  let limit = if max_attempts < 1 { 1 } else { max_attempts }
  let base : Int64 = if base_delay_ms > 0 {
    base_delay_ms.to_int64()
  } else {
    0L
  }
  for attempt = 1; attempt <= limit; attempt = attempt + 1 {
    try {
      return work()
    } catch {
      @cf_sys.CfError::_ as err if attempt < limit &&
        err.is_retryable() &&
        !err.is_overloaded() => {
        let shift = if attempt - 1 > 10 { 10 } else { attempt - 1 }
        let delay64 = base * (1L << shift)
        let delay : Int32 = if delay64 > 2_147_483_647L {
          2_147_483_647
        } else {
          delay64.to_int()
        }
        sleep_ms(delay)
      }
      err => raise err
    }
  }
  raise @cf_sys.CfError::from_message(
    "[moonflare] retry_do_rpc exhausted without result",
  )
}

///|
/// Invoke a Workers RPC method on this Durable Object stub using lossless
/// `StructuredValue` arguments and return value.
pub async fn DurableObjectStub::rpc_structured(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[StructuredValue] = [],
) -> StructuredValue raise @cf_sys.CfError {
  let js_args : Array[@cf_sys.JsValue] = Array(capacity=args.length())
  for a in args {
    js_args.push(a.to_js_value())
  }
  let res = self.rpc_js(method_name, args=js_args)
  defer js_dispose_rpc_value(res)
  StructuredValue::from_js_value(res)
}

///|
pub async fn DurableObjectStub::rpc(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[Json] = [],
) -> Json raise @cf_sys.CfError {
  let js_args : Array[@cf_sys.JsValue] = Array(capacity=args.length())
  for a in args {
    js_args.push(@cf_sys.json_to_js_value(a))
  }
  let res = self.rpc_js(method_name, args=js_args)
  defer js_dispose_rpc_value(res)
  @cf_sys.js_to_json_checked(res)
}

///|
pub struct SqlStorage {
  do_id : String
  priv raw_storage : @cf_sys.JsValue
}

///|
fn SqlStorage::exec_objects(
  self : SqlStorage,
  query : String,
  js_params : @cf_sys.JsValue,
) -> SqlStorageResult raise @cf_sys.CfError {
  let res = unwrap_sync_envelope(
    js_do_sql_exec_sync(self.raw_storage, query, js_params, false),
  )
  {
    rows: decode_json_array_checked(@cf_sys.js_object_get(res, "rows")),
    column_names: decode_string_array(@cf_sys.js_object_get(res, "columnNames")),
    rows_read: js_prop_int64_or(res, "rowsRead", 0L),
    rows_written: js_prop_int64_or(res, "rowsWritten", 0L),
  }
}

///|
/// Execute a synchronous SQLite query inside a SQLite-backed Durable Object.
pub fn SqlStorage::exec(
  self : SqlStorage,
  query : String,
  params~ : Array[Json] = [],
) -> SqlStorageResult raise @cf_sys.CfError {
  let js_params = @cf_sys.js_array_from_values(
    params.map(@cf_sys.json_to_js_value),
  )
  self.exec_objects(query, js_params)
}

///|
fn sql_values_to_js_array(
  params : Array[SqlValue],
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  let arr = @cf_sys.js_array_new()
  for v in params {
    @cf_sys.js_array_push(arr, @cf_sys.sql_value_to_js(v))
  }
  arr
}

///|
fn js_val_to_sql_value(value : @cf_sys.JsValue) -> SqlValue {
  js_sql_decode_cell(
    value,
    fn() { SqlValue::Null },
    fn(n) { SqlValue::Int(n.to_int64()) },
    fn(hi, lo) {
      let high = hi.to_int64() << 32
      let low = lo.reinterpret_as_uint().to_int64()
      SqlValue::Int(high | low)
    },
    fn(r) { SqlValue::Real(r) },
    fn(s) { SqlValue::Text(s) },
    fn(b) { SqlValue::Blob(b) },
  )
}

///|
/// Execute a synchronous SQLite query inside a SQLite-backed Durable Object
/// and return typed positional row arrays (`cursor.raw()`), preserving
/// duplicate column names from JOINs and lossless SQLite `BLOB` / `Int64`
/// values.
pub fn SqlStorage::exec_raw(
  self : SqlStorage,
  query : String,
  params~ : Array[SqlValue] = [],
) -> SqlStorageRawResult raise @cf_sys.CfError {
  let js_params = sql_values_to_js_array(params)
  let res = unwrap_sync_envelope(
    js_do_sql_exec_sync(self.raw_storage, query, js_params, true),
  )
  let raw_rows = @cf_sys.js_object_get(res, "rows")
  let row_len = @cf_sys.js_array_length(raw_rows)
  let rows : Array[Array[SqlValue]] = Array(capacity=row_len)
  for i = 0; i < row_len; i = i + 1 {
    let raw_row = @cf_sys.js_array_get(raw_rows, i)
    let cell_len = @cf_sys.js_array_length(raw_row)
    let row : Array[SqlValue] = Array(capacity=cell_len)
    for j = 0; j < cell_len; j = j + 1 {
      row.push(js_val_to_sql_value(@cf_sys.js_array_get(raw_row, j)))
    }
    rows.push(row)
  }
  {
    rows,
    column_names: decode_string_array(@cf_sys.js_object_get(res, "columnNames")),
    rows_read: js_prop_int64_or(res, "rowsRead", 0L),
    rows_written: js_prop_int64_or(res, "rowsWritten", 0L),
  }
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` (built via `<+`) synchronously
/// against a SQLite-backed Durable Object, returning object rows.
pub fn SqlStorage::exec_query(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> SqlStorageResult raise @cf_sys.CfError {
  q.validate()
  let js_params = sql_values_to_js_array(q.params())
  self.exec_objects(q.sql(), js_params)
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` (built via `<+`) synchronously
/// against a SQLite-backed Durable Object, returning lossless positional
/// `Array[SqlValue]` rows (`cursor.raw()`).
pub fn SqlStorage::exec_query_raw(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> SqlStorageRawResult raise @cf_sys.CfError {
  q.validate()
  self.exec_raw(q.sql(), params=q.params())
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` (built via `<+`) synchronously
/// against a SQLite-backed Durable Object, returning object rows.
pub fn SqlStorage::run_query(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> SqlStorageResult raise @cf_sys.CfError {
  self.exec_query(q)
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` and decode every row into `T`.
pub fn[T : @json.FromJson] SqlStorage::query_as(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> Array[T] raise Error {
  self.exec_query(q).rows_as()
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` and decode the first row into `T`.
pub fn[T : @json.FromJson] SqlStorage::first_as(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> T? raise Error {
  self.exec_query(q).one_as()
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` and return the first column of
/// the first row as `Int64?` (`None` if no row or `NULL`).
pub fn SqlStorage::scalar_int64(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> Int64? raise @cf_sys.CfError {
  match self.exec_query_raw(q).one() {
    Some(row) if row.length() > 0 =>
      match row[0] {
        SqlValue::Null => None
        SqlValue::Int(n) => Some(n)
        SqlValue::Text(s) =>
          match @cf_sys.parse_int64(s) {
            Some(n) => Some(n)
            None =>
              raise @cf_sys.CfError::from_message(
                "SqlStorage::scalar_int64 expected integer text, got \"\{s}\"",
              )
          }
        other =>
          raise @cf_sys.CfError::from_message(
            "SqlStorage::scalar_int64 expected integer or NULL, got \{other.to_json().stringify()}",
          )
      }
    _ => None
  }
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` and return the first column of
/// the first row as `Int32?` (`None` if no row or `NULL`).
pub fn SqlStorage::scalar_int(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> Int32? raise @cf_sys.CfError {
  match self.scalar_int64(q) {
    None => None
    Some(n) =>
      if n < -2_147_483_648L || n > 2_147_483_647L {
        raise @cf_sys.CfError::from_message(
          "SqlStorage::scalar_int value out of Int32 range: \{n}",
        )
      } else {
        Some(n.to_int())
      }
  }
}

///|
/// Execute a parameterized `@cf_sys.SqlQuery` and return the first column of
/// the first row as `String?` (`None` if no row or `NULL`).
pub fn SqlStorage::scalar_text(
  self : SqlStorage,
  q : @cf_sys.SqlQuery,
) -> String? raise @cf_sys.CfError {
  match self.exec_query_raw(q).one() {
    Some(row) if row.length() > 0 =>
      match row[0] {
        SqlValue::Null => None
        SqlValue::Text(s) => Some(s)
        other =>
          raise @cf_sys.CfError::from_message(
            "SqlStorage::scalar_text expected text or NULL, got \{other.to_json().stringify()}",
          )
      }
    _ => None
  }
}

///|
/// Execute a synchronous SQLite query with heterogeneous `ToSqlValue`
/// parameters, returning lossless positional `Array[SqlValue]` rows.
pub fn SqlStorage::exec_params(
  self : SqlStorage,
  sql : String,
  params : Array[&@cf_sys.ToSqlValue],
) -> SqlStorageRawResult raise @cf_sys.CfError {
  let typed : Array[SqlValue] = Array(capacity=params.length())
  for p in params {
    typed.push(p.to_sql_value())
  }
  self.exec_raw(sql, params=typed)
}

///|
/// Return the synchronous SQLite database size in bytes.
pub fn SqlStorage::database_size(
  self : SqlStorage,
) -> Int64 raise @cf_sys.CfError {
  let v = unwrap_sync_envelope(js_do_sql_database_size_sync(self.raw_storage))
  @cf_sys.js_as_double(v).to_int64()
}

///|
fn build_storage_list_opts(
  prefix : String?,
  start : String?,
  start_after : String?,
  end : String?,
  reverse : Bool?,
  limit : Int32?,
  allow_concurrency : Bool?,
  no_cache : Bool?,
) -> @cf_sys.JsValue {
  let opts = @cf_sys.js_object_new()
  match prefix {
    Some(p) => @cf_sys.js_object_set(opts, "prefix", @cf_sys.js_from_string(p))
    None => ()
  }
  match start {
    Some(s) => @cf_sys.js_object_set(opts, "start", @cf_sys.js_from_string(s))
    None => ()
  }
  match start_after {
    Some(sa) =>
      @cf_sys.js_object_set(opts, "startAfter", @cf_sys.js_from_string(sa))
    None => ()
  }
  match end {
    Some(e) => @cf_sys.js_object_set(opts, "end", @cf_sys.js_from_string(e))
    None => ()
  }
  match reverse {
    Some(r) => @cf_sys.js_object_set(opts, "reverse", @cf_sys.js_from_bool(r))
    None => ()
  }
  match limit {
    Some(n) => @cf_sys.js_object_set(opts, "limit", @cf_sys.js_from_int(n))
    None => ()
  }
  match allow_concurrency {
    Some(ac) =>
      @cf_sys.js_object_set(opts, "allowConcurrency", @cf_sys.js_from_bool(ac))
    None => ()
  }
  match no_cache {
    Some(nc) => @cf_sys.js_object_set(opts, "noCache", @cf_sys.js_from_bool(nc))
    None => ()
  }
  opts
}

///|
fn decode_kv_entries(
  entries : @cf_sys.JsValue,
) -> Array[(String, Json)] raise @cf_sys.CfError {
  let len = @cf_sys.js_array_length(entries)
  let out : Array[(String, Json)] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    let pair = @cf_sys.js_array_get(entries, i)
    let k = @cf_sys.js_as_string(@cf_sys.js_array_get(pair, 0))
    let v = @cf_sys.js_to_json_checked(@cf_sys.js_array_get(pair, 1))
    out.push((k, v))
  }
  out
}

///|
/// Synchronous KV API (`state.storage.kv`) available on SQLite-backed Durable
/// Objects, backed directly by `@cf_sys.SyncKvStorage`.
pub struct SyncKvStorage {
  do_id : String
  priv raw_storage : @cf_sys.JsValue
}

///|
fn SyncKvStorage::raw_kv(
  self : SyncKvStorage,
) -> @cf_sys.SyncKvStorage raise @cf_sys.CfError {
  let kv = @cf_sys.js_object_get(self.raw_storage, "kv")
  if @cf_sys.js_is_nullish(kv) {
    raise @cf_sys.CfError::from_message(
      "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object",
    )
  }
  @cf_sys.SyncKvStorage::from_js_value(kv)
}

///|
fn SyncKvStorage::get_raw(
  self : SyncKvStorage,
  key : String,
) -> @cf_sys.JsValue raise @cf_sys.CfError {
  let kv = self.raw_kv()
  kv.get(key)
}

///|
fn SyncKvStorage::put_raw(
  self : SyncKvStorage,
  key : String,
  value : @cf_sys.JsValue,
) -> Unit raise @cf_sys.CfError {
  let kv = self.raw_kv()
  kv.put(key, value)
}

///|
pub fn SyncKvStorage::get(
  self : SyncKvStorage,
  key : String,
) -> Json? raise @cf_sys.CfError {
  let v = self.get_raw(key)
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(@cf_sys.js_to_json_checked(v))
  }
}

///|
pub fn SyncKvStorage::put(
  self : SyncKvStorage,
  key : String,
  value : Json,
) -> Unit raise @cf_sys.CfError {
  self.put_raw(key, @cf_sys.json_to_js_value(value))
}

///|
/// Synchronously read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from
/// SQLite DO `storage.kv`. Raises `CfError` if the stored value is non-binary.
pub fn SyncKvStorage::get_bytes(
  self : SyncKvStorage,
  key : String,
) -> Bytes? raise @cf_sys.CfError {
  let v = self.get_raw(key)
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(js_as_bytes_checked(v, "SyncKvStorage::get_bytes(\"\{key}\")"))
  }
}

///|
/// Synchronously store raw binary `Bytes` directly as a V8 `Uint8Array` in
/// SQLite DO `storage.kv`.
pub fn SyncKvStorage::put_bytes(
  self : SyncKvStorage,
  key : String,
  value : Bytes,
) -> Unit raise @cf_sys.CfError {
  self.put_raw(key, @cf_sys.js_from_bytes(value))
}

///|
/// Synchronously read a lossless V8 Structured Clone value from SQLite DO `storage.kv`.
pub fn SyncKvStorage::get_structured(
  self : SyncKvStorage,
  key : String,
) -> StructuredValue? raise @cf_sys.CfError {
  let v = self.get_raw(key)
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(StructuredValue::from_js_value(v))
  }
}

///|
/// Synchronously store a lossless V8 Structured Clone value in SQLite DO `storage.kv`.
pub fn SyncKvStorage::put_structured(
  self : SyncKvStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @cf_sys.CfError {
  self.put_raw(key, value.to_js_value())
}

///|
pub fn SyncKvStorage::delete(
  self : SyncKvStorage,
  key : String,
) -> Bool raise @cf_sys.CfError {
  let kv = self.raw_kv()
  kv.delete(key)
}

///|
pub fn SyncKvStorage::list(
  self : SyncKvStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int32,
) -> Array[(String, Json)] raise @cf_sys.CfError {
  let kv = self.raw_kv()
  let opts = build_storage_list_opts(
    prefix,
    start,
    start_after,
    end,
    reverse,
    limit,
    None,
    None,
  )
  let entries = unwrap_sync_envelope(js_do_kv_list_sync(kv.as_js_value(), opts))
  decode_kv_entries(entries)
}

///|
/// Synchronously scan and decode typed JSON entries from SQLite DO `storage.kv`.
pub fn[T : @json.FromJson] SyncKvStorage::list_as(
  self : SyncKvStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int32,
) -> Array[(String, T)] raise Error {
  let raw = self.list(prefix?, start?, start_after?, end?, reverse?, limit?)
  let out : Array[(String, T)] = Array(capacity=raw.length())
  for pair in raw {
    let decoded : T = @json.from_json(pair.1)
    out.push((pair.0, decoded))
  }
  out
}

///|
/// Synchronously delete multiple keys from SQLite DO `storage.kv` and return
/// the number of keys that existed and were deleted.
pub fn SyncKvStorage::delete_many(
  self : SyncKvStorage,
  keys : Array[String],
) -> Int32 raise @cf_sys.CfError {
  let kv = self.raw_kv()
  let mut deleted = 0
  for key in keys {
    if kv.delete(key) {
      deleted = deleted + 1
    }
  }
  deleted
}

///|
pub struct DurableObjectStorage {
  do_id : String
  sql : SqlStorage
  kv : SyncKvStorage
  priv raw_storage : @cf_sys.JsValue
}

///|
pub async fn DurableObjectStorage::get(
  self : DurableObjectStorage,
  key : String,
) -> Json? raise @cf_sys.CfError {
  let v = @cf_sys.await_promise(js_do_storage_get(self.raw_storage, key))
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(@cf_sys.js_to_json_checked(v))
  }
}

///|
pub async fn DurableObjectStorage::put(
  self : DurableObjectStorage,
  key : String,
  value : Json,
) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(
    js_do_storage_put(self.raw_storage, key, @cf_sys.json_to_js_value(value)),
  )
  ()
}

///|
/// Read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from Durable Object
/// storage. Raises `CfError` if the stored value is non-binary.
pub async fn DurableObjectStorage::get_bytes(
  self : DurableObjectStorage,
  key : String,
) -> Bytes? raise @cf_sys.CfError {
  let v = @cf_sys.await_promise(js_do_storage_get(self.raw_storage, key))
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(js_as_bytes_checked(v, "DurableObjectStorage::get_bytes(\"\{key}\")"))
  }
}

///|
/// Store raw binary `Bytes` directly as a V8 `Uint8Array` in Durable Object storage.
pub async fn DurableObjectStorage::put_bytes(
  self : DurableObjectStorage,
  key : String,
  value : Bytes,
) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(
    js_do_storage_put(self.raw_storage, key, @cf_sys.js_from_bytes(value)),
  )
  ()
}

///|
/// Read a lossless V8 Structured Clone value from Durable Object storage.
pub async fn DurableObjectStorage::get_structured(
  self : DurableObjectStorage,
  key : String,
) -> StructuredValue? raise @cf_sys.CfError {
  let v = @cf_sys.await_promise(js_do_storage_get(self.raw_storage, key))
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(StructuredValue::from_js_value(v))
  }
}

///|
/// Store a lossless V8 Structured Clone value in Durable Object storage.
pub async fn DurableObjectStorage::put_structured(
  self : DurableObjectStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(
    js_do_storage_put(self.raw_storage, key, value.to_js_value()),
  )
  ()
}

///|
pub async fn DurableObjectStorage::delete(
  self : DurableObjectStorage,
  key : String,
) -> Bool raise @cf_sys.CfError {
  @cf_sys.js_as_bool(
    @cf_sys.await_promise(js_do_storage_delete(self.raw_storage, key)),
  )
}

///|
fn build_storage_write_opts(
  allow_concurrency : Bool?,
  allow_unconfirmed : Bool?,
) -> @cf_sys.JsValue {
  match (allow_concurrency, allow_unconfirmed) {
    (None, None) => @cf_sys.js_undefined()
    _ => {
      let opts = @cf_sys.js_object_new()
      match allow_concurrency {
        Some(ac) =>
          @cf_sys.js_object_set(
            opts,
            "allowConcurrency",
            @cf_sys.js_from_bool(ac),
          )
        None => ()
      }
      match allow_unconfirmed {
        Some(au) =>
          @cf_sys.js_object_set(
            opts,
            "allowUnconfirmed",
            @cf_sys.js_from_bool(au),
          )
        None => ()
      }
      opts
    }
  }
}

///|
pub async fn DurableObjectStorage::delete_many(
  self : DurableObjectStorage,
  keys : Array[String],
  allow_concurrency? : Bool,
  allow_unconfirmed? : Bool,
) -> Int32 raise @cf_sys.CfError {
  if keys.is_empty() {
    return 0
  }
  let js_keys = @cf_sys.js_array_from_values(keys.map(@cf_sys.js_from_string))
  let opts = build_storage_write_opts(allow_concurrency, allow_unconfirmed)
  let count = @cf_sys.await_promise(
    js_do_storage_delete_many(self.raw_storage, js_keys, opts),
  )
  @cf_sys.js_as_double(count).to_int()
}

///|
pub async fn DurableObjectStorage::delete_all(
  self : DurableObjectStorage,
  allow_concurrency? : Bool,
  allow_unconfirmed? : Bool,
) -> Unit raise @cf_sys.CfError {
  let opts = build_storage_write_opts(allow_concurrency, allow_unconfirmed)
  let _ = @cf_sys.await_promise(
    js_do_storage_delete_all(self.raw_storage, opts),
  )
  ()
}

///|
pub async fn DurableObjectStorage::list(
  self : DurableObjectStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int32,
  allow_concurrency? : Bool,
  no_cache? : Bool,
) -> Array[(String, Json)] raise @cf_sys.CfError {
  let opts = build_storage_list_opts(
    prefix, start, start_after, end, reverse, limit, allow_concurrency, no_cache,
  )
  let entries = @cf_sys.await_promise(
    js_do_storage_list(self.raw_storage, opts),
  )
  decode_kv_entries(entries)
}

///|
pub async fn DurableObjectStorage::set_alarm(
  self : DurableObjectStorage,
  scheduled_time_ms : Int64,
  allow_concurrency? : Bool,
  allow_unconfirmed? : Bool,
) -> Unit raise @cf_sys.CfError {
  let opts = build_storage_write_opts(allow_concurrency, allow_unconfirmed)
  let _ = @cf_sys.await_promise(
    js_do_storage_set_alarm(
      self.raw_storage,
      scheduled_time_ms.to_double(),
      opts,
    ),
  )
  ()
}

///|
pub async fn DurableObjectStorage::get_alarm(
  self : DurableObjectStorage,
  allow_concurrency? : Bool,
  allow_unconfirmed? : Bool,
) -> Int64? raise @cf_sys.CfError {
  let opts = build_storage_write_opts(allow_concurrency, allow_unconfirmed)
  let v = @cf_sys.await_promise(js_do_storage_get_alarm(self.raw_storage, opts))
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    Some(@cf_sys.js_as_double(v).to_int64())
  }
}

///|
pub async fn DurableObjectStorage::delete_alarm(
  self : DurableObjectStorage,
  allow_concurrency? : Bool,
  allow_unconfirmed? : Bool,
) -> Unit raise @cf_sys.CfError {
  let opts = build_storage_write_opts(allow_concurrency, allow_unconfirmed)
  let _ = @cf_sys.await_promise(
    js_do_storage_delete_alarm(self.raw_storage, opts),
  )
  ()
}

///|
/// Set an alarm at `scheduled_time_ms` only if no alarm is currently scheduled
/// or the existing alarm is later than `scheduled_time_ms`. Returns `true` if
/// the alarm was updated.
pub async fn DurableObjectStorage::set_alarm_if_earlier(
  self : DurableObjectStorage,
  scheduled_time_ms : Int64,
) -> Bool raise @cf_sys.CfError {
  match self.get_alarm() {
    Some(existing) if existing <= scheduled_time_ms => false
    _ => {
      self.set_alarm(scheduled_time_ms)
      true
    }
  }
}

///|
/// Run ordered `(version, ddl)` SQLite schema migrations once inside
/// `transaction_sync`, persisting the highest applied version in `storage.kv`
/// under `version_key`. Returns the number of migrations applied.
pub fn DurableObjectStorage::migrate_sql(
  self : DurableObjectStorage,
  migrations : Array[(Int32, String)],
  version_key~ : String = "schema_version",
) -> Int32 raise Error {
  self.transaction_sync(() => {
    let mut current : Int32 = match self.kv.get(version_key) {
      None => 0
      Some(Json::Null) => 0
      Some(Json::Number(n, ..)) => n.to_int()
      Some(Json::String(s)) =>
        match parse_int(s) {
          Some(n) => n
          None =>
            raise @cf_sys.CfError::from_message(
              "Invalid schema version stored at \"\{version_key}\": \"\{s}\"",
            )
        }
      Some(other) =>
        raise @cf_sys.CfError::from_message(
          "Invalid schema version value stored at \"\{version_key}\": \{other.stringify()}",
        )
    }
    let ordered = migrations.copy()
    ordered.sort_by_key(fn(entry) { entry.0 })
    let mut applied = 0
    for entry in ordered {
      let (version, ddl) = entry
      if version > current {
        let _ = self.sql.exec(ddl)
        current = version
        self.kv.put(version_key, Json::number(current.to_double()))
        applied = applied + 1
      }
    }
    applied
  })
}

///|
/// Execute a synchronous atomic SQLite + sync KV transaction (`storage.transactionSync`).
/// If `work` raises an error, all writes inside the callback are rolled back automatically.
pub fn[T] DurableObjectStorage::transaction_sync(
  self : DurableObjectStorage,
  work : () -> T raise Error,
) -> T raise Error {
  let result : Ref[T?] = { val: None, }
  let err : Ref[Error?] = { val: None, }
  let _ = unwrap_sync_envelope(
    js_do_storage_transaction_sync(self.raw_storage, fn() {
      let v = work() catch {
        e => {
          err.val = Some(e)
          return 0
        }
      }
      result.val = Some(v)
      1
    }),
  )
  match err.val {
    Some(e) => raise e
    None => ()
  }
  match result.val {
    Some(value) => value
    None =>
      raise @cf_sys.CfError::from_message(
        "Durable Object storage.transactionSync did not complete",
      )
  }
}

///|
/// Metadata passed by Cloudflare to a Durable Object `alarm(alarmInfo)` hook.
#derive(Eq, Debug)
pub(all) struct AlarmInfo {
  retry_count : Int32
  is_retry : Bool
}

///|
pub struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
  priv raw_state : @cf_sys.JsValue
  priv raw_owner : @cf_sys.JsValue
  priv raw_alarm_info : @cf_sys.JsValue?
}

///|
pub impl ExportsContext for DurableObjectContext with raw_exports_ctx(self) {
  self.raw_state
}

///|
fn DurableObjectContext::from_js_state_owner(
  class_name : String,
  state : @cf_sys.JsValue,
  owner : @cf_sys.JsValue,
  alarm_info? : @cf_sys.JsValue,
) -> DurableObjectContext {
  let do_id = js_do_state_id(state)
  let name_v = js_do_state_name(state)
  let do_name = if @cf_sys.js_is_nullish(name_v) {
    None
  } else {
    Some(@cf_sys.js_as_string(name_v))
  }
  let raw_storage = @cf_sys.js_object_get(state, "storage")
  let sql : SqlStorage = { do_id, raw_storage, }
  let kv : SyncKvStorage = { do_id, raw_storage, }
  let storage : DurableObjectStorage = { do_id, sql, kv, raw_storage, }
  let resolved_owner = if @cf_sys.js_is_nullish(owner) { state } else { owner }
  {
    class_name,
    do_id,
    do_name,
    storage,
    raw_state: state,
    raw_owner: resolved_owner,
    raw_alarm_info: alarm_info,
  }
}

///|
pub fn DurableObjectContext::from_js_state(
  class_name : String,
  state : @cf_sys.JsValue,
) -> DurableObjectContext {
  DurableObjectContext::from_js_state_owner(class_name, state, state)
}

///|
/// Return the Cloudflare Container handle attached to this Durable Object
/// context (`ctx.container`), or `None` if no container is configured for this
/// Durable Object class.
pub fn DurableObjectContext::container(
  self : DurableObjectContext,
) -> @cf_sys.Container? {
  let c = @cf_sys.js_object_get(self.raw_state, "container")
  if @cf_sys.js_is_nullish(c) {
    None
  } else {
    Some(@cf_sys.Container::from_js_value(c))
  }
}

///|
/// Return the Cloudflare `AlarmInvocationInfo` (`retryCount`, `isRetry`) when
/// called inside a Durable Object `alarm()` invocation, or `None` otherwise
/// (or when the host did not supply `alarmInfo`).
pub fn DurableObjectContext::alarm_info(
  self : DurableObjectContext,
) -> AlarmInfo? {
  match self.raw_alarm_info {
    None => None
    Some(raw) =>
      if @cf_sys.js_is_nullish(raw) {
        None
      } else {
        Some({
          retry_count: js_prop_int_or(raw, "retryCount", 0),
          is_retry: js_prop_bool_or(raw, "isRetry", false),
        })
      }
  }
}

///|
/// Get or lazily initialize the MoonBit Durable Object instance scoped to this
/// JS Durable Object's lifetime (`this`), using `block_concurrency_while` for
/// single-flight initialization. When `workerd` evicts or resets the Durable
/// Object, its JS host instance and cached MoonBit state are GC'd together.
pub async fn[T] DurableObjectContext::get_or_init(
  self : DurableObjectContext,
  init : async () -> T raise Error,
) -> T raise Error {
  if js_do_has_cached_instance(self.raw_owner) {
    return unsafe_js_cast(js_do_get_cached_instance(self.raw_owner))
  }
  self.block_concurrency_while(async fn() {
    if js_do_has_cached_instance(self.raw_owner) {
      return unsafe_js_cast(js_do_get_cached_instance(self.raw_owner))
    }
    let inst = init()
    js_do_set_cached_instance(self.raw_owner, unsafe_js_cast(inst))
    inst
  })
}

///|
/// Synchronously get or lazily initialize the MoonBit Durable Object instance
/// scoped to this JS Durable Object's lifetime (`this`).
pub fn[T] DurableObjectContext::get_or_init_sync(
  self : DurableObjectContext,
  init : () -> T raise Error,
) -> T raise Error {
  if js_do_has_cached_instance(self.raw_owner) {
    return unsafe_js_cast(js_do_get_cached_instance(self.raw_owner))
  }
  let inst = init()
  js_do_set_cached_instance(self.raw_owner, unsafe_js_cast(inst))
  inst
}

///|
/// Immediately abort this Durable Object instance (`state.abort(reason)`),
/// resetting in-memory state and aborting any pending output gates.
pub fn DurableObjectContext::abort(
  self : DurableObjectContext,
  reason? : String,
) -> Unit {
  let reason_arg = match reason {
    Some(r) => @cf_sys.js_from_string(r)
    None => @cf_sys.js_undefined()
  }
  js_do_state_abort(self.raw_state, reason_arg)
}

///|
pub fn DurableObjectContext::accept_websocket(
  self : DurableObjectContext,
  ws : @http.WebSocket,
  tags~ : Array[String] = [],
) -> Unit raise @cf_sys.CfError {
  let tags_js = @cf_sys.js_array_from_values(tags.map(@cf_sys.js_from_string))
  let _ = unwrap_sync_envelope(
    js_do_state_accept_websocket(self.raw_state, ws.raw().as_js_value(), tags_js),
  )
  ()
}

///|
pub fn DurableObjectContext::get_websockets(
  self : DurableObjectContext,
  tag? : String,
) -> Array[@http.WebSocket] raise @cf_sys.CfError {
  let tag_arg = match tag {
    Some(t) => @cf_sys.js_from_string(t)
    None => @cf_sys.js_undefined()
  }
  let list = unwrap_sync_envelope(
    js_do_state_get_websockets(self.raw_state, tag_arg),
  )
  let len = @cf_sys.js_array_length(list)
  let out : Array[@http.WebSocket] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    out.push(@http.WebSocket::from_js(@cf_sys.js_array_get(list, i)))
  }
  out
}

///|
pub fn DurableObjectContext::get_tags(
  self : DurableObjectContext,
  ws : @http.WebSocket,
) -> Array[String] raise @cf_sys.CfError {
  let list = unwrap_sync_envelope(
    js_do_state_get_tags(self.raw_state, ws.raw().as_js_value()),
  )
  decode_string_array(list)
}

///|
pub fn DurableObjectContext::set_websocket_auto_response(
  self : DurableObjectContext,
  request : String,
  response : String,
) -> Unit raise @cf_sys.CfError {
  let _ = unwrap_sync_envelope(
    js_do_state_set_ws_auto_response(self.raw_state, request, response),
  )
  ()
}

///|
/// Return the Unix timestamp (ms) when `ws` last received an auto-response
/// frame, or `None` if it has never matched one.
pub fn DurableObjectContext::get_websocket_auto_response_timestamp(
  self : DurableObjectContext,
  ws : @http.WebSocket,
) -> Int64? raise @cf_sys.CfError {
  let v = unwrap_sync_envelope(
    js_do_state_get_ws_auto_response_timestamp(
      self.raw_state,
      ws.raw().as_js_value(),
    ),
  )
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    Some(@cf_sys.js_as_double(v).to_int64())
  }
}

///|
/// Configure the maximum duration (in ms) for hibernatable WebSocket event
/// handlers (`state.setHibernatableWebSocketEventTimeout(timeoutMs)`).
pub fn DurableObjectContext::set_hibernatable_websocket_event_timeout(
  self : DurableObjectContext,
  timeout_ms : Int32,
) -> Unit raise @cf_sys.CfError {
  let _ = unwrap_sync_envelope(
    js_do_state_set_hibernatable_ws_event_timeout(self.raw_state, timeout_ms),
  )
  ()
}

///|
/// Broadcast a text frame to every accepted WebSocket (optionally filtered by
/// `tag` and excluding `exclude` by JS identity `===`). Individual send errors
/// are skipped so one closed socket cannot abort the broadcast. Returns the
/// number of sockets sent to.
pub fn DurableObjectContext::broadcast_text(
  self : DurableObjectContext,
  text : String,
  tag? : String,
  exclude? : @http.WebSocket,
) -> Int32 raise @cf_sys.CfError {
  let tag_arg = match tag {
    Some(t) => @cf_sys.js_from_string(t)
    None => @cf_sys.js_undefined()
  }
  let exclude_arg = match exclude {
    Some(ws) => ws.raw().as_js_value()
    None => @cf_sys.js_undefined()
  }
  let sent = unwrap_sync_envelope(
    js_do_state_broadcast_text(self.raw_state, text, tag_arg, exclude_arg),
  )
  @cf_sys.js_as_double(sent).to_int()
}

///|
/// Broadcast a JSON payload as a text frame to accepted WebSockets.
pub fn DurableObjectContext::broadcast_json(
  self : DurableObjectContext,
  payload : @json.Json,
  tag? : String,
  exclude? : @http.WebSocket,
) -> Int32 raise @cf_sys.CfError {
  self.broadcast_text(stringify_json(payload), tag?, exclude?)
}

///|
/// Broadcast any `@json.ToJson` value as a JSON text frame to accepted WebSockets.
pub fn[T : @json.ToJson] DurableObjectContext::broadcast_value(
  self : DurableObjectContext,
  payload : T,
  tag? : String,
  exclude? : @http.WebSocket,
) -> Int32 raise @cf_sys.CfError {
  self.broadcast_json(ToJson::to_json(payload), tag?, exclude?)
}

///|
pub async fn[T] DurableObjectContext::block_concurrency_while(
  self : DurableObjectContext,
  work : async () -> T raise Error,
) -> T raise Error {
  let result : Ref[T?] = { val: None, }
  let err : Ref[Error?] = { val: None, }
  let promise = js_do_state_block_concurrency_while(self.raw_state, fn() {
    run_js_promise(async fn() {
      let outcome : Result[T, Error] = try Ok(work()) catch { e => Err(e) }
      match outcome {
        Ok(val) => {
          result.val = Some(val)
          @cf_sys.js_undefined()
        }
        Err(e) => {
          err.val = Some(e)
          raise e
        }
      }
    })
  })
  let _ = @cf_sys.await_promise(promise) catch {
    host_err =>
      match err.val {
        Some(orig) => raise orig
        None => raise host_err
      }
  }
  match err.val {
    Some(e) => raise e
    None => ()
  }
  match result.val {
    Some(value) => value
    None =>
      raise @cf_sys.CfError::from_message(
        "Durable Object blockConcurrencyWhile did not complete",
      )
  }
}

///|
pub fn DurableObjectContext::wait_until(
  self : DurableObjectContext,
  work : async () -> Unit noraise,
) -> Unit {
  if js_do_state_is_stale(self.raw_state) {
    return
  }
  let promise = run_js_promise(async fn() {
    work()
    @cf_sys.js_undefined()
  })
  js_do_state_wait_until(self.raw_state, promise)
}

///|
pub fn on_durable_object_fetch(
  class_name : String,
  handler : async (DurableObjectContext, @http.Request) -> @http.Response raise Error,
) -> Unit {
  on_durable_object_fetch_with_env(class_name, async fn(ctx, _env, req) {
    handler(ctx, req)
  })
}

///|
pub fn on_durable_object_fetch_with_env(
  class_name : String,
  handler : async (DurableObjectContext, Env, @http.Request) -> @http.Response raise Error,
) -> Unit {
  js_set_class_sink("doFetch", class_name, fn(
    state : @cf_sys.JsValue,
    raw_req : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let req = @http.Request::from_js(raw_req)
      let resp = handler(ctx, Env::from_js(env), req)
      resp.to_js_response()
    })
  })
}

///|
pub fn on_durable_object_alarm(
  class_name : String,
  handler : async (DurableObjectContext) -> Unit raise Error,
) -> Unit {
  on_durable_object_alarm_with_env(class_name, async fn(ctx, _env) {
    handler(ctx)
  })
}

///|
pub fn on_durable_object_alarm_with_env(
  class_name : String,
  handler : async (DurableObjectContext, Env) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doAlarm", class_name, fn(
    state : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
    raw_alarm_info : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let alarm_info = if @cf_sys.js_is_nullish(raw_alarm_info) {
        None
      } else {
        Some(raw_alarm_info)
      }
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name,
        state,
        owner,
        alarm_info?,
      )
      handler(ctx, Env::from_js(env))
      @cf_sys.js_undefined()
    })
  })
}

///|
pub fn on_durable_object_rpc(
  class_name : String,
  handler : async (DurableObjectContext, Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  js_set_class_sink("doRpc", class_name, fn(
    state : @cf_sys.JsValue,
    method_name : String,
    raw_args : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let args = decode_json_array_checked(raw_args)
      let result = handler(ctx, Env::from_js(env), method_name, args)
      @cf_sys.json_to_js_value(result)
    })
  })
}

///|
pub fn on_durable_object_ws_message(
  class_name : String,
  handler : async (
    DurableObjectContext,
    Env,
    @http.WebSocket,
    @http.WebSocketMessage,
  ) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doWsMessage", class_name, fn(
    state : @cf_sys.JsValue,
    raw_ws : @cf_sys.JsValue,
    raw_msg : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let ws = @http.WebSocket::from_js(raw_ws)
      let message = if js_ws_msg_is_string(raw_msg) {
        @http.WebSocketMessage::Text(@cf_sys.js_as_string(raw_msg))
      } else {
        @http.WebSocketMessage::Binary(@cf_sys.js_as_bytes(raw_msg))
      }
      handler(ctx, Env::from_js(env), ws, message)
      @cf_sys.js_undefined()
    })
  })
}

///|
pub fn on_durable_object_ws_close(
  class_name : String,
  handler : async (
    DurableObjectContext,
    Env,
    @http.WebSocket,
    Int32,
    String,
    Bool,
  ) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doWsClose", class_name, fn(
    state : @cf_sys.JsValue,
    raw_ws : @cf_sys.JsValue,
    code : Int32,
    reason : String,
    was_clean : Bool,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let ws = @http.WebSocket::from_js(raw_ws)
      handler(ctx, Env::from_js(env), ws, code, reason, was_clean)
      @cf_sys.js_undefined()
    })
  })
}

///|
pub fn on_durable_object_ws_error(
  class_name : String,
  handler : async (DurableObjectContext, Env, @http.WebSocket, String) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doWsError", class_name, fn(
    state : @cf_sys.JsValue,
    raw_ws : @cf_sys.JsValue,
    err_msg : String,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let ws = @http.WebSocket::from_js(raw_ws)
      handler(ctx, Env::from_js(env), ws, err_msg)
      @cf_sys.js_undefined()
    })
  })
}
