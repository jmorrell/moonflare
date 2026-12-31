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
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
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
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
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
  #| (ns, jurisdiction) => Promise.resolve().then(() => {
  #|   if (typeof ns.newUniqueId !== "function") {
  #|     throw new Error("[moonflare] Durable Object namespace does not implement newUniqueId()");
  #|   }
  #|   const id = jurisdiction != null
  #|     ? ns.newUniqueId({ jurisdiction: String(jurisdiction) })
  #|     : ns.newUniqueId();
  #|   return String(id);
  #| })

///|
extern "js" fn js_do_storage_get(
  storage : @cf_sys.JsValue,
  key : String,
) -> @cf_sys.JsValue =
  #| (s, k) => {
  #|   try { return s.get(k); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_put(
  storage : @cf_sys.JsValue,
  key : String,
  value : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (s, k, v) => {
  #|   try { return s.put(k, v); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_delete(
  storage : @cf_sys.JsValue,
  key : String,
) -> @cf_sys.JsValue =
  #| (s, k) => {
  #|   try { return s.delete(k); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_list(
  storage : @cf_sys.JsValue,
  opts : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (s, opts) => {
  #|   try { return s.list(opts).then((map) => Array.from(map.entries())); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_set_alarm(
  storage : @cf_sys.JsValue,
  ms : Double,
) -> @cf_sys.JsValue =
  #| (s, ms) => {
  #|   try { return s.setAlarm(ms); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_get_alarm(
  storage : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (s) => {
  #|   try { return s.getAlarm(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_do_storage_delete_alarm(
  storage : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (s) => {
  #|   try { return s.deleteAlarm(); }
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
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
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
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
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
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_bigint_from_string(s : String) -> @cf_sys.JsValue =
  #| (s) => BigInt(s)

///|
extern "js" fn js_map_new() -> @cf_sys.JsValue =
  #| () => new Map()

///|
extern "js" fn js_map_set(
  m : @cf_sys.JsValue,
  k : @cf_sys.JsValue,
  v : @cf_sys.JsValue,
) -> Unit =
  #| (m, k, v) => { m.set(k, v); }

///|
extern "js" fn js_set_new() -> @cf_sys.JsValue =
  #| () => new Set()

///|
extern "js" fn js_set_add(s : @cf_sys.JsValue, v : @cf_sys.JsValue) -> Unit =
  #| (s, v) => { s.add(v); }

///|
extern "js" fn js_conv_to_structured_value(
  root : @cf_sys.JsValue,
  mk_null : () -> StructuredValue,
  mk_bool : (Bool) -> StructuredValue,
  mk_bigint : (String) -> StructuredValue,
  mk_num : (Double) -> StructuredValue,
  mk_str : (String) -> StructuredValue,
  mk_bytes : (Bytes) -> StructuredValue,
  mk_date : (Double) -> StructuredValue,
  arr_new : () -> Array[StructuredValue],
  arr_push : (Array[StructuredValue], StructuredValue) -> Unit,
  arr_done : (Array[StructuredValue]) -> StructuredValue,
  obj_new : () -> Map[String, StructuredValue],
  obj_set : (Map[String, StructuredValue], String, StructuredValue) -> Unit,
  obj_done : (Map[String, StructuredValue]) -> StructuredValue,
  map_new : () -> Array[(StructuredValue, StructuredValue)],
  map_push : (
    Array[(StructuredValue, StructuredValue)],
    StructuredValue,
    StructuredValue,
  ) -> Unit,
  map_done : (Array[(StructuredValue, StructuredValue)]) -> StructuredValue,
  set_done : (Array[StructuredValue]) -> StructuredValue,
  set_err : (String) -> Unit,
) -> StructuredValue =
  #| (root, mkNull, mkBool, mkBigInt, mkNum, mkStr, mkBytes, mkDate, arrNew, arrPush, arrDone, objNew, objSet, objDone, mapNew, mapPush, mapDone, setDone, setErr) => {
  #|   let failed = false;
  #|   const visiting = new Set();
  #|   const fail = (msg) => {
  #|     if (!failed) { failed = true; setErr(msg); }
  #|     return mkNull();
  #|   };
  #|   const getTag = (x) => {
  #|     try { return Object.prototype.toString.call(x); } catch { return ""; }
  #|   };
  #|   const conv = (v) => {
  #|     if (failed) return mkNull();
  #|     if (v === null || v === undefined) return mkNull();
  #|     const t = typeof v;
  #|     if (t === "boolean") return mkBool(v);
  #|     if (t === "number") return mkNum(v);
  #|     if (t === "string") return mkStr(v);
  #|     if (t === "bigint") return mkBigInt(v.toString());
  #|     if (t !== "object") return fail(`Unsupported JS type "${t}" for StructuredValue`);
  #|     if (v instanceof Uint8Array) return mkBytes(v.slice());
  #|     if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|       return mkBytes(new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice());
  #|     }
  #|     if (
  #|       (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|       (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer)
  #|     ) {
  #|       return mkBytes(new Uint8Array(v).slice());
  #|     }
  #|     if (v instanceof Date) {
  #|       const ms = v.getTime();
  #|       if (!Number.isFinite(ms)) return fail("Invalid Date cannot be converted to StructuredValue::Date");
  #|       return mkDate(ms);
  #|     }
  #|     let isMap = v instanceof Map;
  #|     let isSet = v instanceof Set;
  #|     if (!isMap && !isSet && !Array.isArray(v)) {
  #|       let isPlain = false;
  #|       try { isPlain = v.constructor === Object || Object.getPrototypeOf(v) === null; } catch {}
  #|       if (!isPlain) {
  #|         const tag = getTag(v);
  #|         if (tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]") {
  #|           return mkBytes(new Uint8Array(v).slice());
  #|         }
  #|         if (tag === "[object Date]" && typeof v.getTime === "function") {
  #|           const ms = v.getTime();
  #|           if (!Number.isFinite(ms)) return fail("Invalid Date cannot be converted to StructuredValue::Date");
  #|           return mkDate(ms);
  #|         }
  #|         if (tag === "[object Map]") isMap = true;
  #|         else if (tag === "[object Set]") isSet = true;
  #|       }
  #|     }
  #|     if (visiting.has(v)) return fail("Circular reference cannot be converted to StructuredValue");
  #|     visiting.add(v);
  #|     try {
  #|       if (isMap) {
  #|         const entries = mapNew();
  #|         for (const [k, val] of v.entries()) {
  #|           const ck = conv(k);
  #|           if (failed) return mkNull();
  #|           const cv = conv(val);
  #|           if (failed) return mkNull();
  #|           mapPush(entries, ck, cv);
  #|         }
  #|         return mapDone(entries);
  #|       }
  #|       if (isSet) {
  #|         const items = arrNew();
  #|         for (const item of v.values()) {
  #|           arrPush(items, conv(item));
  #|           if (failed) return mkNull();
  #|         }
  #|         return setDone(items);
  #|       }
  #|       if (Array.isArray(v)) {
  #|         const a = arrNew();
  #|         for (let i = 0; i < v.length; i++) {
  #|           arrPush(a, conv(v[i]));
  #|           if (failed) return mkNull();
  #|         }
  #|         return arrDone(a);
  #|       }
  #|       const m = objNew();
  #|       const keys = Object.keys(v);
  #|       for (let i = 0; i < keys.length; i++) {
  #|         const k = keys[i];
  #|         objSet(m, k, conv(v[k]));
  #|         if (failed) return mkNull();
  #|       }
  #|       return objDone(m);
  #|     } finally {
  #|       visiting.delete(v);
  #|     }
  #|   };
  #|   return conv(root);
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
  #|       return Promise.reject(new Error("[moonflare] Durable Object state does not implement acceptWebSocket()"));
  #|     }
  #|     state.acceptWebSocket(ws, tags);
  #|     return Promise.resolve();
  #|   } catch (err) {
  #|     return Promise.reject(err);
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
  #|       return Promise.reject(new Error("[moonflare] Durable Object state does not implement getWebSockets()"));
  #|     }
  #|     const list = tag != null ? state.getWebSockets(String(tag)) : state.getWebSockets();
  #|     return Promise.resolve(Array.from(list || []));
  #|   } catch (err) {
  #|     return Promise.reject(err);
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
  #|       return Promise.reject(new Error("[moonflare] Durable Object state does not implement getTags()"));
  #|     }
  #|     return Promise.resolve(Array.from(state.getTags(ws) || []));
  #|   } catch (err) {
  #|     return Promise.reject(err);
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
  #|       return Promise.reject(new Error("[moonflare] Durable Object state does not implement setWebSocketAutoResponse()"));
  #|     }
  #|     const PairCtor = typeof WebSocketRequestResponsePair === "function"
  #|       ? WebSocketRequestResponsePair
  #|       : (globalThis && globalThis.WebSocketRequestResponsePair);
  #|     const pair = typeof PairCtor === "function"
  #|       ? new PairCtor(request, response)
  #|       : { request, response };
  #|     state.setWebSocketAutoResponse(pair);
  #|     return Promise.resolve();
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_do_state_block_concurrency_while(
  state : @cf_sys.JsValue,
  run : () -> @cf_sys.JsValue,
) -> @cf_sys.JsValue =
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
  priv env : @runtime.Env
  priv ctx : @runtime.ExecutionContext?
  priv export_name : String?
}

///|
pub fn durable_object(
  env : @runtime.Env,
  binding : String,
) -> DurableObjectNamespace {
  { binding, env, ctx: None, export_name: None, }
}

///|
pub fn DurableObjectNamespace::from_exports(
  ctx : @runtime.ExecutionContext,
  export_name : String,
) -> DurableObjectNamespace {
  {
    binding: "",
    env: @runtime.Env::new(),
    ctx: Some(ctx),
    export_name: Some(export_name),
  }
}

///|
fn resolve_do_namespace_js(
  binding : String,
  env : @runtime.Env,
  ctx : @runtime.ExecutionContext?,
  export_name : String?,
) -> @cf_sys.JsValue raise @runtime.HostError {
  match export_name {
    Some(name) =>
      match ctx {
        Some(c) =>
          unwrap_sync_envelope(js_do_namespace_from_exports(c.raw_js(), name))
        None =>
          raise @runtime.HostError(
            "Missing ExecutionContext for export binding",
          )
      }
    None => env.js_binding(binding)
  }
}

///|
fn resolve_do_stub_js(
  binding : String,
  env : @runtime.Env,
  ctx : @runtime.ExecutionContext?,
  export_name : String?,
  name : String?,
  id : String?,
  location_hint : String?,
) -> @cf_sys.JsValue raise @runtime.HostError {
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
  priv env : @runtime.Env
  priv ctx : @runtime.ExecutionContext?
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
pub async fn DurableObjectNamespace::new_unique_id(
  self : DurableObjectNamespace,
  jurisdiction? : String,
) -> String raise @runtime.HostError {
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
    @runtime.await_js(js_do_new_unique_id(ns, jurisdiction_arg)),
  )
}

///|
fn DurableObjectStub::resolve_stub_js(
  self : DurableObjectStub,
) -> @cf_sys.JsValue raise @runtime.HostError {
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
/// Forward an HTTP request (including WebSocket 101 upgrades and streaming
/// responses) to this Durable Object and return `@http.Response` directly.
pub async fn DurableObjectStub::fetch(
  self : DurableObjectStub,
  url : String,
  http_method~ : String = "GET",
  headers? : &@http.ToHeaders,
  body~ : Bytes = b"",
) -> @http.Response raise @runtime.HostError {
  let fetcher = @cf_sys.Fetcher::from_js_value(self.resolve_stub_js())
  let init = build_request_init(http_method, headers, body)
  let resp = fetcher.fetch(@cf_sys.js_from_string(url), init~) catch {
    err => raise to_host_err(err)
  }
  @http.Response::from_js(resp.as_js_value())
}

///|
/// Forward an incoming `@http.Request` (method, headers, streaming body,
/// WebSocket upgrade) directly to this Durable Object stub.
pub async fn DurableObjectStub::fetch_request(
  self : DurableObjectStub,
  req : @http.Request,
) -> @http.Response raise @runtime.HostError {
  let fetcher = @cf_sys.Fetcher::from_js_value(self.resolve_stub_js())
  let js_req = req.to_js_request()
  let resp = fetcher.fetch(js_req) catch {
    err => raise to_host_err(err)
  }
  @http.Response::from_js(resp.as_js_value())
}

///|
/// Invoke a Workers RPC method on this Durable Object stub with raw lossless
/// `@cf_sys.JsValue` arguments and return the raw `@cf_sys.JsValue` result.
pub async fn DurableObjectStub::rpc_js(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[@cf_sys.JsValue] = [],
) -> @cf_sys.JsValue raise @runtime.HostError {
  let stub = self.resolve_stub_js()
  @runtime.await_js(
    js_service_rpc(stub, method_name, @cf_sys.js_array_from_values(args)),
  )
}

///|
/// Invoke a Workers RPC method on this Durable Object stub using lossless
/// `StructuredValue` arguments and return value.
pub async fn DurableObjectStub::rpc_structured(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[StructuredValue] = [],
) -> StructuredValue raise @runtime.HostError {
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
) -> Json raise @runtime.HostError {
  let js_args : Array[@cf_sys.JsValue] = Array(capacity=args.length())
  for a in args {
    js_args.push(@runtime.json_to_js_val(a))
  }
  let res = self.rpc_js(method_name, args=js_args)
  defer js_dispose_rpc_value(res)
  @runtime.js_val_to_json_checked(res)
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
) -> SqlStorageResult raise @runtime.HostError {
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
) -> SqlStorageResult raise @runtime.HostError {
  let js_params = @cf_sys.js_array_from_values(
    params.map(@runtime.json_to_js_val),
  )
  self.exec_objects(query, js_params)
}

///|
fn sql_values_to_js_array(
  params : Array[SqlValue],
) -> @cf_sys.JsValue raise @runtime.HostError {
  let arr = @cf_sys.js_array_new()
  for v in params {
    let jv = @cf_sys.sql_value_to_js(v) catch { err => raise to_host_err(err) }
    @cf_sys.js_array_push(arr, jv)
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
) -> SqlStorageRawResult raise @runtime.HostError {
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
) -> SqlStorageResult raise @runtime.HostError {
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
) -> SqlStorageRawResult raise @runtime.HostError {
  self.exec_raw(q.sql(), params=q.params())
}

///|
/// Execute a synchronous SQLite query with heterogeneous `ToSqlValue`
/// parameters, returning lossless positional `Array[SqlValue]` rows.
pub fn SqlStorage::exec_params(
  self : SqlStorage,
  sql : String,
  params : Array[&@cf_sys.ToSqlValue],
) -> SqlStorageRawResult raise @runtime.HostError {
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
) -> Int64 raise @runtime.HostError {
  let v = unwrap_sync_envelope(js_do_sql_database_size_sync(self.raw_storage))
  @cf_sys.js_as_double(v).to_int64()
}

///|
fn structured_value_to_js(
  value : StructuredValue,
) -> @cf_sys.JsValue raise @runtime.HostError {
  match value {
    Null => @cf_sys.js_null()
    Bool(b) => @cf_sys.js_from_bool(b)
    BigInt(n) => js_bigint_from_string(n.to_string())
    Number(d) => @cf_sys.js_from_double(d)
    String(s) => @cf_sys.js_from_string(s)
    Bytes(b) => @cf_sys.js_from_bytes(b)
    Date(ms) => {
      if ms < -8_640_000_000_000_000L || ms > 8_640_000_000_000_000L {
        raise @runtime.HostError("Out-of-range Date timestamp: \{ms}")
      }
      @cf_sys.JsDate::from_epoch_ms(ms.to_double()).as_js_value()
    }
    Array(items) => {
      let out = @cf_sys.js_array_new()
      for item in items {
        @cf_sys.js_array_push(out, structured_value_to_js(item))
      }
      out
    }
    Object(map) => {
      let out = @cf_sys.js_object_new()
      for k, v in map {
        @cf_sys.js_object_set(out, k, structured_value_to_js(v))
      }
      out
    }
    Map(entries) => {
      let out = js_map_new()
      for pair in entries {
        js_map_set(
          out,
          structured_value_to_js(pair.0),
          structured_value_to_js(pair.1),
        )
      }
      out
    }
    Set(items) => {
      let out = js_set_new()
      for item in items {
        js_set_add(out, structured_value_to_js(item))
      }
      out
    }
  }
}

///|
fn js_val_to_structured_value(
  value : @cf_sys.JsValue,
) -> StructuredValue raise @runtime.HostError {
  let err_msg : Ref[String?] = { val: None, }
  let out = js_conv_to_structured_value(
    value,
    fn() { StructuredValue::Null },
    fn(b) { StructuredValue::Bool(b) },
    fn(s) {
      let bi = @string.parse_bigint(s) catch {
        _ => {
          err_msg.val = Some("Invalid BigInt value: \{s}")
          return StructuredValue::Null
        }
      }
      StructuredValue::BigInt(bi)
    },
    fn(d) { StructuredValue::Number(d) },
    fn(s) { StructuredValue::String(s) },
    fn(b) { StructuredValue::Bytes(b) },
    fn(ms) { StructuredValue::Date(ms.to_int64()) },
    fn() { [] },
    fn(a, v) { a.push(v) },
    fn(a) { StructuredValue::Array(a) },
    fn() { Map([]) },
    fn(m, k, v) { m.set(k, v) },
    fn(m) { StructuredValue::Object(m) },
    fn() { [] },
    fn(a, k, v) { a.push((k, v)) },
    fn(a) { StructuredValue::Map(a) },
    fn(a) { StructuredValue::Set(a) },
    fn(msg) { err_msg.val = Some(msg) },
  )
  match err_msg.val {
    Some(msg) => raise @runtime.HostError(msg)
    None => out
  }
}

///|
/// Convert a `StructuredValue` losslessly into a native V8 `@cf_sys.JsValue`.
pub fn StructuredValue::to_js_value(
  self : StructuredValue,
) -> @cf_sys.JsValue raise @runtime.HostError {
  structured_value_to_js(self)
}

///|
/// Decode a native V8 `@cf_sys.JsValue` losslessly into a `StructuredValue`.
pub fn StructuredValue::from_js_value(
  value : @cf_sys.JsValue,
) -> StructuredValue raise @runtime.HostError {
  js_val_to_structured_value(value)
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
) -> Array[(String, Json)] raise @runtime.HostError {
  let len = @cf_sys.js_array_length(entries)
  let out : Array[(String, Json)] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    let pair = @cf_sys.js_array_get(entries, i)
    let k = @cf_sys.js_as_string(@cf_sys.js_array_get(pair, 0))
    let v = @runtime.js_val_to_json_checked(@cf_sys.js_array_get(pair, 1))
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
) -> @cf_sys.SyncKvStorage raise @runtime.HostError {
  let kv = @cf_sys.js_object_get(self.raw_storage, "kv")
  if @cf_sys.js_is_nullish(kv) {
    raise @runtime.HostError(
      "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object",
    )
  }
  @cf_sys.SyncKvStorage::from_js_value(kv)
}

///|
fn SyncKvStorage::get_raw(
  self : SyncKvStorage,
  key : String,
) -> @cf_sys.JsValue raise @runtime.HostError {
  let kv = self.raw_kv()
  kv.get(key) catch {
    err => raise to_host_err(err)
  }
}

///|
fn SyncKvStorage::put_raw(
  self : SyncKvStorage,
  key : String,
  value : @cf_sys.JsValue,
) -> Unit raise @runtime.HostError {
  let kv = self.raw_kv()
  kv.put(key, value) catch {
    err => raise to_host_err(err)
  }
}

///|
pub fn SyncKvStorage::get(
  self : SyncKvStorage,
  key : String,
) -> Json? raise @runtime.HostError {
  let v = self.get_raw(key)
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(@runtime.js_val_to_json_checked(v))
  }
}

///|
pub fn SyncKvStorage::put(
  self : SyncKvStorage,
  key : String,
  value : Json,
) -> Unit raise @runtime.HostError {
  self.put_raw(key, @runtime.json_to_js_val(value))
}

///|
/// Synchronously read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from
/// SQLite DO `storage.kv`. Raises `HostError` if the stored value is non-binary.
pub fn SyncKvStorage::get_bytes(
  self : SyncKvStorage,
  key : String,
) -> Bytes? raise @runtime.HostError {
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
) -> Unit raise @runtime.HostError {
  self.put_raw(key, @cf_sys.js_from_bytes(value))
}

///|
/// Synchronously read a lossless V8 Structured Clone value from SQLite DO `storage.kv`.
pub fn SyncKvStorage::get_structured(
  self : SyncKvStorage,
  key : String,
) -> StructuredValue? raise @runtime.HostError {
  let v = self.get_raw(key)
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(js_val_to_structured_value(v))
  }
}

///|
/// Synchronously store a lossless V8 Structured Clone value in SQLite DO `storage.kv`.
pub fn SyncKvStorage::put_structured(
  self : SyncKvStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  self.put_raw(key, structured_value_to_js(value))
}

///|
pub fn SyncKvStorage::delete(
  self : SyncKvStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  let kv = self.raw_kv()
  kv.delete(key) catch {
    err => raise to_host_err(err)
  }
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
) -> Array[(String, Json)] raise @runtime.HostError {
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
) -> Json? raise @runtime.HostError {
  let v = @runtime.await_js(js_do_storage_get(self.raw_storage, key))
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(@runtime.js_val_to_json_checked(v))
  }
}

///|
pub async fn DurableObjectStorage::put(
  self : DurableObjectStorage,
  key : String,
  value : Json,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_do_storage_put(self.raw_storage, key, @runtime.json_to_js_val(value)),
  )
  ()
}

///|
/// Read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from Durable Object
/// storage. Raises `HostError` if the stored value is non-binary.
pub async fn DurableObjectStorage::get_bytes(
  self : DurableObjectStorage,
  key : String,
) -> Bytes? raise @runtime.HostError {
  let v = @runtime.await_js(js_do_storage_get(self.raw_storage, key))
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
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_do_storage_put(self.raw_storage, key, @cf_sys.js_from_bytes(value)),
  )
  ()
}

///|
/// Read a lossless V8 Structured Clone value from Durable Object storage.
pub async fn DurableObjectStorage::get_structured(
  self : DurableObjectStorage,
  key : String,
) -> StructuredValue? raise @runtime.HostError {
  let v = @runtime.await_js(js_do_storage_get(self.raw_storage, key))
  if @cf_sys.js_is_undefined(v) {
    None
  } else {
    Some(js_val_to_structured_value(v))
  }
}

///|
/// Store a lossless V8 Structured Clone value in Durable Object storage.
pub async fn DurableObjectStorage::put_structured(
  self : DurableObjectStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_do_storage_put(self.raw_storage, key, structured_value_to_js(value)),
  )
  ()
}

///|
pub async fn DurableObjectStorage::delete(
  self : DurableObjectStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  @cf_sys.js_as_bool(
    @runtime.await_js(js_do_storage_delete(self.raw_storage, key)),
  )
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
) -> Array[(String, Json)] raise @runtime.HostError {
  let opts = build_storage_list_opts(
    prefix, start, start_after, end, reverse, limit, allow_concurrency, no_cache,
  )
  let entries = @runtime.await_js(js_do_storage_list(self.raw_storage, opts))
  decode_kv_entries(entries)
}

///|
pub async fn DurableObjectStorage::set_alarm(
  self : DurableObjectStorage,
  scheduled_time_ms : Int64,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_do_storage_set_alarm(self.raw_storage, scheduled_time_ms.to_double()),
  )
  ()
}

///|
pub async fn DurableObjectStorage::get_alarm(
  self : DurableObjectStorage,
) -> Int64? raise @runtime.HostError {
  let v = @runtime.await_js(js_do_storage_get_alarm(self.raw_storage))
  if @cf_sys.js_is_nullish(v) {
    None
  } else {
    Some(@cf_sys.js_as_double(v).to_int64())
  }
}

///|
pub async fn DurableObjectStorage::delete_alarm(
  self : DurableObjectStorage,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_do_storage_delete_alarm(self.raw_storage))
  ()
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
      raise @runtime.HostError(
        "Durable Object storage.transactionSync did not complete",
      )
  }
}

///|
pub struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
  priv raw_state : @cf_sys.JsValue
  priv raw_owner : @cf_sys.JsValue
}

///|
fn DurableObjectContext::from_js_state_owner(
  class_name : String,
  state : @cf_sys.JsValue,
  owner : @cf_sys.JsValue,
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
pub async fn DurableObjectContext::accept_websocket(
  self : DurableObjectContext,
  ws : WebSocket,
  tags~ : Array[String] = [],
) -> Unit raise @runtime.HostError {
  let tags_js = @cf_sys.js_array_from_values(tags.map(@cf_sys.js_from_string))
  let _ = @runtime.await_js(
    js_do_state_accept_websocket(self.raw_state, ws.raw_js(), tags_js),
  )
  ()
}

///|
pub async fn DurableObjectContext::get_websockets(
  self : DurableObjectContext,
  tag? : String,
) -> Array[WebSocket] raise @runtime.HostError {
  let tag_arg = match tag {
    Some(t) => @cf_sys.js_from_string(t)
    None => @cf_sys.js_undefined()
  }
  let list = @runtime.await_js(
    js_do_state_get_websockets(self.raw_state, tag_arg),
  )
  let len = @cf_sys.js_array_length(list)
  let out : Array[WebSocket] = Array(capacity=len)
  for i = 0; i < len; i = i + 1 {
    out.push(WebSocket::from_js(@cf_sys.js_array_get(list, i)))
  }
  out
}

///|
pub async fn DurableObjectContext::get_tags(
  self : DurableObjectContext,
  ws : WebSocket,
) -> Array[String] raise @runtime.HostError {
  let list = @runtime.await_js(
    js_do_state_get_tags(self.raw_state, ws.raw_js()),
  )
  decode_string_array(list)
}

///|
pub async fn DurableObjectContext::set_websocket_auto_response(
  self : DurableObjectContext,
  request : String,
  response : String,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_do_state_set_ws_auto_response(self.raw_state, request, response),
  )
  ()
}

///|
pub async fn[T] DurableObjectContext::block_concurrency_while(
  self : DurableObjectContext,
  work : async () -> T raise Error,
) -> T raise Error {
  let result : Ref[T?] = { val: None, }
  let err : Ref[Error?] = { val: None, }
  let promise = js_do_state_block_concurrency_while(self.raw_state, fn() {
    @runtime.run_js_promise(async fn() {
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
  let _ = @runtime.await_js(promise) catch {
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
      raise @runtime.HostError(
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
  let promise = @runtime.run_js_promise(async fn() {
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
  handler : async (DurableObjectContext, @runtime.Env, @http.Request) -> @http.Response raise Error,
) -> Unit {
  js_set_class_sink("doFetch", class_name, fn(
    state : @cf_sys.JsValue,
    raw_req : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let req = @http.Request::from_js(raw_req)
      let resp = handler(ctx, @runtime.Env::from_js(env), req)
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
  handler : async (DurableObjectContext, @runtime.Env) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doAlarm", class_name, fn(
    state : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      handler(ctx, @runtime.Env::from_js(env))
      @cf_sys.js_undefined()
    })
  })
}

///|
pub fn on_durable_object_rpc(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  js_set_class_sink("doRpc", class_name, fn(
    state : @cf_sys.JsValue,
    method_name : String,
    raw_args : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let args = decode_json_array_checked(raw_args)
      let result = handler(ctx, @runtime.Env::from_js(env), method_name, args)
      @runtime.json_to_js_val(result)
    })
  })
}

///|
pub fn on_durable_object_ws_message(
  class_name : String,
  handler : async (
    DurableObjectContext,
    @runtime.Env,
    WebSocket,
    WebSocketMessage,
  ) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doWsMessage", class_name, fn(
    state : @cf_sys.JsValue,
    raw_ws : @cf_sys.JsValue,
    raw_msg : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let ws = WebSocket::from_js(raw_ws)
      let message = if js_ws_msg_is_string(raw_msg) {
        WebSocketMessage::Text(@cf_sys.js_as_string(raw_msg))
      } else {
        let bytes = @cf_sys.js_as_bytes(raw_msg) catch {
          err => raise to_host_err(err)
        }
        WebSocketMessage::Binary(bytes)
      }
      handler(ctx, @runtime.Env::from_js(env), ws, message)
      @cf_sys.js_undefined()
    })
  })
}

///|
pub fn on_durable_object_ws_close(
  class_name : String,
  handler : async (
    DurableObjectContext,
    @runtime.Env,
    WebSocket,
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
    @runtime.run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let ws = WebSocket::from_js(raw_ws)
      handler(ctx, @runtime.Env::from_js(env), ws, code, reason, was_clean)
      @cf_sys.js_undefined()
    })
  })
}

///|
pub fn on_durable_object_ws_error(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, String) -> Unit raise Error,
) -> Unit {
  js_set_class_sink("doWsError", class_name, fn(
    state : @cf_sys.JsValue,
    raw_ws : @cf_sys.JsValue,
    err_msg : String,
    env : @cf_sys.JsValue,
    owner : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let ctx = DurableObjectContext::from_js_state_owner(
        class_name, state, owner,
      )
      let ws = WebSocket::from_js(raw_ws)
      handler(ctx, @runtime.Env::from_js(env), ws, err_msg)
      @cf_sys.js_undefined()
    })
  })
}
