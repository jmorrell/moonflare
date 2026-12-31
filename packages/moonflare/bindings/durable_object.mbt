///|
extern "js" fn js_do_stub_fetch(
  ns : @runtime.JsAny,
  name : @runtime.JsAny,
  id : @runtime.JsAny,
  location_hint : @runtime.JsAny,
  url : String,
  http_method : String,
  headers : @runtime.JsAny,
  body : Bytes,
) -> @runtime.JsAny =
  #| (ns, name, id, locationHint, url, method, headers, body) => {
  #|   const doId = id != null ? ns.idFromString(id) : ns.idFromName(name ?? "default");
  #|   const opts = locationHint != null ? { locationHint: String(locationHint) } : undefined;
  #|   const stub = opts ? ns.get(doId, opts) : ns.get(doId);
  #|   const m = method.toUpperCase();
  #|   const init = { method: m, headers };
  #|   if (m !== "GET" && m !== "HEAD" && body && body.byteLength > 0) {
  #|     init.body = body;
  #|   }
  #|   return stub.fetch(url, init);
  #| }

///|
extern "js" fn js_do_stub_rpc(
  ns : @runtime.JsAny,
  name : @runtime.JsAny,
  id : @runtime.JsAny,
  location_hint : @runtime.JsAny,
  method_name : String,
  args : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ns, name, id, locationHint, methodName, args) => Promise.resolve().then(() => {
  #|   const doId = id != null ? ns.idFromString(id) : ns.idFromName(name ?? "default");
  #|   const opts = locationHint != null ? { locationHint: String(locationHint) } : undefined;
  #|   const stub = opts ? ns.get(doId, opts) : ns.get(doId);
  #|   return stub[methodName](...args);
  #| })

///|
extern "js" fn js_dispose_rpc_value(v : @runtime.JsAny) -> Unit =
  #| (v) => {
  #|   if (v != null && typeof Symbol !== "undefined" && typeof v[Symbol.dispose] === "function") {
  #|     try {
  #|       v[Symbol.dispose]();
  #|     } catch {
  #|       // ignore dispose errors
  #|     }
  #|   }
  #| }

///|
extern "js" fn js_do_new_unique_id(
  ns : @runtime.JsAny,
  jurisdiction : @runtime.JsAny,
) -> @runtime.JsAny =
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
extern "js" fn js_resp_status(r : @runtime.JsAny) -> Int =
  #| (r) => r.status | 0

///|
extern "js" fn js_resp_headers(r : @runtime.JsAny) -> @runtime.JsAny =
  #| (r) => r.headers

///|
extern "js" fn js_resp_bytes(r : @runtime.JsAny) -> @runtime.JsAny =
  #| (r) => r.arrayBuffer().then((buf) => new Uint8Array(buf))

///|
extern "js" fn js_do_storage_get(
  storage : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (s, k) => Promise.resolve(s.get(k)).then((v) =>
  #|   v === undefined ? { found: false } : { found: true, value: v }
  #| )

///|
extern "js" fn js_do_storage_get_bytes(
  storage : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (s, k) => Promise.resolve(s.get(k)).then((v) => {
  #|   if (v === undefined) return { found: false };
  #|   if (v instanceof Uint8Array) return { found: true, value: v.slice() };
  #|   if (
  #|     (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|     (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer) ||
  #|     Object.prototype.toString.call(v) === "[object ArrayBuffer]" ||
  #|     Object.prototype.toString.call(v) === "[object SharedArrayBuffer]"
  #|   ) {
  #|     return { found: true, value: new Uint8Array(v).slice() };
  #|   }
  #|   if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|     return { found: true, value: new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice() };
  #|   }
  #|   const kind = v === null ? "null" : (v && v.constructor && v.constructor.name) || typeof v;
  #|   throw new Error(`DurableObjectStorage::get_bytes("${k}") expected binary value (Uint8Array/ArrayBuffer), got ${kind}`);
  #| })

///|
extern "js" fn js_do_storage_put(
  storage : @runtime.JsAny,
  key : String,
  value : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s, k, v) => s.put(k, v)

///|
extern "js" fn js_do_storage_put_bytes(
  storage : @runtime.JsAny,
  key : String,
  value : Bytes,
) -> @runtime.JsAny =
  #| (s, k, v) => s.put(k, v instanceof Uint8Array ? v : new Uint8Array(v))

///|
extern "js" fn js_do_storage_delete(
  storage : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (s, k) => s.delete(k)

///|
extern "js" fn js_do_storage_list(
  storage : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s, opts) => s.list(opts).then((map) => Array.from(map.entries()))

///|
extern "js" fn js_do_storage_set_alarm(
  storage : @runtime.JsAny,
  ms : Double,
) -> @runtime.JsAny =
  #| (s, ms) => s.setAlarm(ms)

///|
extern "js" fn js_do_storage_get_alarm(
  storage : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s) => s.getAlarm()

///|
extern "js" fn js_do_storage_delete_alarm(
  storage : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s) => s.deleteAlarm()

///|
extern "js" fn js_do_sql_exec_sync(
  storage : @runtime.JsAny,
  query : String,
  params : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s, query, params) => {
  #|   try {
  #|     if (!s || !s.sql || typeof s.sql.exec !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")" };
  #|     }
  #|     const cur = s.sql.exec(query, ...params);
  #|     return {
  #|       ok: true,
  #|       value: {
  #|         rows: cur.toArray(),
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
extern "js" fn js_do_sql_exec_raw_sync(
  storage : @runtime.JsAny,
  query : String,
  params : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s, query, params) => {
  #|   try {
  #|     if (!s || !s.sql || typeof s.sql.exec !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")" };
  #|     }
  #|     const cur = s.sql.exec(query, ...params);
  #|     const rows = Array.from(cur.raw(), (row) => (Array.isArray(row) ? row : Array.from(row)));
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
extern "js" fn js_sql_bytes_val(b : Bytes) -> @runtime.JsAny =
  #| (b) => (b instanceof Uint8Array ? b : new Uint8Array(b))

///|
extern "js" fn js_sql_decode_cell(
  v : @runtime.JsAny,
  mk_null : () -> SqlValue,
  mk_int_f64 : (Double) -> SqlValue,
  mk_int_hi_lo : (Int, Int) -> SqlValue,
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
  #|   if (t === "number") {
  #|     return Number.isSafeInteger(v) ? mkIntF64(v) : mkReal(v);
  #|   }
  #|   if (t === "boolean") return mkIntF64(v ? 1 : 0);
  #|   if (v instanceof ArrayBuffer) return mkBlob(new Uint8Array(v).slice());
  #|   if (ArrayBuffer.isView(v)) {
  #|     return mkBlob(new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice());
  #|   }
  #|   return mkText(typeof v === "object" ? JSON.stringify(v) : String(v));
  #| }

///|
extern "js" fn js_do_sql_database_size_sync(
  storage : @runtime.JsAny,
) -> @runtime.JsAny =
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
extern "js" fn js_do_kv_get_sync(
  storage : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (s, key) => {
  #|   try {
  #|     if (!s || !s.kv || typeof s.kv.get !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object" };
  #|     }
  #|     const v = s.kv.get(key);
  #|     return v === undefined ? { ok: true, found: false } : { ok: true, found: true, value: v };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_kv_put_sync(
  storage : @runtime.JsAny,
  key : String,
  value : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s, key, value) => {
  #|   try {
  #|     if (!s || !s.kv || typeof s.kv.put !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object" };
  #|     }
  #|     s.kv.put(key, value);
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_kv_delete_sync(
  storage : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (s, key) => {
  #|   try {
  #|     if (!s || !s.kv || typeof s.kv.delete !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object" };
  #|     }
  #|     return { ok: true, value: Boolean(s.kv.delete(key)) };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_kv_get_bytes_sync(
  storage : @runtime.JsAny,
  key : String,
) -> @runtime.JsAny =
  #| (s, key) => {
  #|   try {
  #|     if (!s || !s.kv || typeof s.kv.get !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object" };
  #|     }
  #|     const v = s.kv.get(key);
  #|     if (v === undefined) return { ok: true, found: false };
  #|     if (v instanceof Uint8Array) return { ok: true, found: true, value: v.slice() };
  #|     if (
  #|       (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
  #|       (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer) ||
  #|       Object.prototype.toString.call(v) === "[object ArrayBuffer]" ||
  #|       Object.prototype.toString.call(v) === "[object SharedArrayBuffer]"
  #|     ) {
  #|       return { ok: true, found: true, value: new Uint8Array(v).slice() };
  #|     }
  #|     if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
  #|       return { ok: true, found: true, value: new Uint8Array(v.buffer, v.byteOffset, v.byteLength).slice() };
  #|     }
  #|     const kind = v === null ? "null" : (v && v.constructor && v.constructor.name) || typeof v;
  #|     return { ok: false, error: `SyncKvStorage::get_bytes("${key}") expected binary value (Uint8Array/ArrayBuffer), got ${kind}` };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_kv_put_bytes_sync(
  storage : @runtime.JsAny,
  key : String,
  value : Bytes,
) -> @runtime.JsAny =
  #| (s, key, value) => {
  #|   try {
  #|     if (!s || !s.kv || typeof s.kv.put !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object" };
  #|     }
  #|     s.kv.put(key, value instanceof Uint8Array ? value : new Uint8Array(value));
  #|     return { ok: true };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_kv_list_sync(
  storage : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (s, opts) => {
  #|   try {
  #|     if (!s || !s.kv || typeof s.kv.list !== "function") {
  #|       return { ok: false, error: "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object" };
  #|     }
  #|     const res = s.kv.list(opts);
  #|     let entries;
  #|     if (res && typeof res[Symbol.iterator] === "function") {
  #|       entries = Array.from(res);
  #|     } else if (res && typeof res.entries === "function") {
  #|       entries = Array.from(res.entries());
  #|     } else if (res && typeof res === "object") {
  #|       entries = Object.entries(res);
  #|     } else {
  #|       entries = [];
  #|     }
  #|     return { ok: true, value: entries };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_bigint_from_string(s : String) -> @runtime.JsAny =
  #| (s) => BigInt(s)

///|
extern "js" fn js_date_from_ms(ms : Double) -> @runtime.JsAny =
  #| (ms) => new Date(ms)

///|
extern "js" fn js_plain_obj_set(
  obj : @runtime.JsAny,
  key : String,
  val : @runtime.JsAny,
) -> Unit =
  #| (o, k, v) => {
  #|   if (k === "__proto__") {
  #|     Object.defineProperty(o, k, { value: v, enumerable: true, writable: true, configurable: true });
  #|   } else {
  #|     o[k] = v;
  #|   }
  #| }

///|
extern "js" fn js_map_new() -> @runtime.JsAny =
  #| () => new Map()

///|
extern "js" fn js_map_set(
  m : @runtime.JsAny,
  k : @runtime.JsAny,
  v : @runtime.JsAny,
) -> Unit =
  #| (m, k, v) => { m.set(k, v); }

///|
extern "js" fn js_set_new() -> @runtime.JsAny =
  #| () => new Set()

///|
extern "js" fn js_set_add(s : @runtime.JsAny, v : @runtime.JsAny) -> Unit =
  #| (s, v) => { s.add(v); }

///|
extern "js" fn js_conv_to_structured_value(
  root : @runtime.JsAny,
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
  #|     if (!failed) {
  #|       failed = true;
  #|       setErr(msg);
  #|     }
  #|     return mkNull();
  #|   };
  #|   const getTag = (x) => {
  #|     try {
  #|       return Object.prototype.toString.call(x);
  #|     } catch {
  #|       return "";
  #|     }
  #|   };
  #|   const conv = (v) => {
  #|     if (failed) return mkNull();
  #|     if (v === null || v === undefined) return mkNull();
  #|     const t = typeof v;
  #|     if (t === "boolean") return mkBool(v);
  #|     if (t === "number") return mkNum(v);
  #|     if (t === "string") return mkStr(v);
  #|     if (t === "bigint") {
  #|       return mkBigInt(v.toString());
  #|     }
  #|     if (t !== "object") {
  #|       return fail(`Unsupported JS type "${t}" for StructuredValue`);
  #|     }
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
  #|       if (!Number.isFinite(ms)) {
  #|         return fail("Invalid Date cannot be converted to StructuredValue::Date");
  #|       }
  #|       return mkDate(ms);
  #|     }
  #|     let isMap = v instanceof Map;
  #|     let isSet = v instanceof Set;
  #|     if (!isMap && !isSet && !Array.isArray(v)) {
  #|       let isPlain = false;
  #|       try {
  #|         isPlain = v.constructor === Object || Object.getPrototypeOf(v) === null;
  #|       } catch {}
  #|       if (!isPlain) {
  #|         const tag = getTag(v);
  #|         if (tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]") {
  #|           return mkBytes(new Uint8Array(v).slice());
  #|         }
  #|         if (tag === "[object Date]" && typeof v.getTime === "function") {
  #|           const ms = v.getTime();
  #|           if (!Number.isFinite(ms)) {
  #|             return fail("Invalid Date cannot be converted to StructuredValue::Date");
  #|           }
  #|           return mkDate(ms);
  #|         }
  #|         if (tag === "[object Map]") isMap = true;
  #|         else if (tag === "[object Set]") isSet = true;
  #|       }
  #|     }
  #|     if (visiting.has(v)) {
  #|       return fail("Circular reference cannot be converted to StructuredValue");
  #|     }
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
  storage : @runtime.JsAny,
  callback : () -> Int32,
) -> @runtime.JsAny =
  #| (s, cb) => {
  #|   if (!s || typeof s.transactionSync !== "function") {
  #|     return { ok: false, error: "[moonflare] Durable Object storage.transactionSync requires a SQLite-backed Durable Object" };
  #|   }
  #|   const SENTINEL = "__mf_tx_sync_rollback__";
  #|   let rolledBack = false;
  #|   try {
  #|     s.transactionSync(() => {
  #|       const rc = cb();
  #|       if (rc === 0) {
  #|         rolledBack = true;
  #|         throw new Error(SENTINEL);
  #|       }
  #|     });
  #|     return { ok: true, committed: true };
  #|   } catch (err) {
  #|     if (rolledBack && err && err.message === SENTINEL) {
  #|       return { ok: true, committed: false };
  #|     }
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_do_state_id(state : @runtime.JsAny) -> String =
  #| (state) => state && state.id ? String(state.id.toString()) : ""

///|
extern "js" fn js_do_state_name(state : @runtime.JsAny) -> @runtime.JsAny =
  #| (state) => state && state.id && state.id.name != null ? String(state.id.name) : null

///|
extern "js" fn js_do_state_storage(state : @runtime.JsAny) -> @runtime.JsAny =
  #| (state) => state.storage

///|
extern "js" fn js_do_state_accept_websocket(
  state : @runtime.JsAny,
  ws : @runtime.JsAny,
  tags : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (state, ws, tags) => {
  #|   try {
  #|     if (typeof state.acceptWebSocket !== "function") {
  #|       return Promise.reject(
  #|         new Error("[moonflare] Durable Object state does not implement acceptWebSocket()"),
  #|       );
  #|     }
  #|     state.acceptWebSocket(ws, tags);
  #|     return Promise.resolve();
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_do_state_get_websockets(
  state : @runtime.JsAny,
  tag : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (state, tag) => {
  #|   try {
  #|     if (typeof state.getWebSockets !== "function") {
  #|       return Promise.reject(
  #|         new Error("[moonflare] Durable Object state does not implement getWebSockets()"),
  #|       );
  #|     }
  #|     const list = tag != null ? state.getWebSockets(String(tag)) : state.getWebSockets();
  #|     return Promise.resolve(Array.from(list || []));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_do_state_get_tags(
  state : @runtime.JsAny,
  ws : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (state, ws) => {
  #|   try {
  #|     if (typeof state.getTags !== "function") {
  #|       return Promise.reject(
  #|         new Error("[moonflare] Durable Object state does not implement getTags()"),
  #|       );
  #|     }
  #|     return Promise.resolve(Array.from(state.getTags(ws) || []));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_do_state_set_ws_auto_response(
  state : @runtime.JsAny,
  request : String,
  response : String,
) -> @runtime.JsAny =
  #| (state, request, response) => {
  #|   try {
  #|     if (typeof state.setWebSocketAutoResponse !== "function") {
  #|       return Promise.reject(
  #|         new Error(
  #|           "[moonflare] Durable Object state does not implement setWebSocketAutoResponse()",
  #|         ),
  #|       );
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
  state : @runtime.JsAny,
  run : () -> @runtime.JsAny,
) -> @runtime.JsAny =
  #| (state, run) => {
  #|   try {
  #|     if (typeof state.blockConcurrencyWhile !== "function") {
  #|       return Promise.reject(
  #|         new Error(
  #|           "[moonflare] Durable Object state does not implement blockConcurrencyWhile()",
  #|         ),
  #|       );
  #|     }
  #|     return state.blockConcurrencyWhile(() => run());
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_do_state_wait_until(
  state : @runtime.JsAny,
  promise : @runtime.JsAny,
) -> Unit =
  #| (state, promise) => {
  #|   if (state && typeof state.waitUntil === "function") {
  #|     state.waitUntil(promise);
  #|   }
  #| }

///|
extern "js" fn js_req_method_str(req : @runtime.JsAny) -> String =
  #| (r) => r.method || "GET"

///|
extern "js" fn js_req_url_str(req : @runtime.JsAny) -> String =
  #| (r) => r.url || ""

///|
extern "js" fn js_req_headers_raw(req : @runtime.JsAny) -> @runtime.JsAny =
  #| (r) => r.headers

///|
extern "js" fn js_req_body_bytes(req : @runtime.JsAny) -> @runtime.JsAny =
  #| (r) => {
  #|   const m = (r.method || "GET").toUpperCase();
  #|   if (m === "GET" || m === "HEAD") return Promise.resolve(new Uint8Array(0));
  #|   return r.arrayBuffer().then((buf) => new Uint8Array(buf));
  #| }

///|
extern "js" fn js_make_do_response(
  status : Int32,
  headers : @runtime.JsAny,
  body : Bytes,
) -> @runtime.JsAny =
  #| (status, headers, body) => new Response(status === 204 || status === 205 || status === 304 ? null : body, { status, headers })

///|
extern "js" fn js_make_do_response_stream(
  status : Int32,
  headers : @runtime.JsAny,
  stream : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (status, headers, stream) => new Response(stream, { status, headers })

///|
extern "js" fn js_make_do_response_ws(
  headers : @runtime.JsAny,
  ws : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (headers, ws) => new Response(null, { status: 101, headers, webSocket: ws })

///|
/// A Durable Object response carrying an optional streaming body or WebSocket
/// upgrade (JS target). `stream_js` preserves the native `ReadableStream` so
/// forwarded SSE/streaming bodies are not dropped to an empty buffer.
pub struct DurableObjectResponse {
  status : Int
  headers : Array[(String, String)]
  body : Bytes
  priv ws_upgrade : WebSocket?
  priv stream_js : @runtime.JsAny?
}

///|
/// Construct a plain (non-upgrade) Durable Object response.
pub fn DurableObjectResponse::new(
  body : Bytes,
  status~ : Int = 200,
  headers~ : Array[(String, String)] = [],
) -> DurableObjectResponse {
  { status, headers, body, ws_upgrade: None, stream_js: None }
}

///|
/// Return the pending WebSocket upgrade on this response, if any.
pub fn DurableObjectResponse::websocket(
  self : DurableObjectResponse,
) -> WebSocket? {
  self.ws_upgrade
}

///|
/// Build a `DurableObjectResponse` that upgrades the request to `client`.
pub fn DurableObjectResponse::websocket_upgrade(
  client : WebSocket,
  headers~ : @http.Headers = @http.Headers::new(),
) -> DurableObjectResponse {
  {
    status: 101,
    headers: headers.entries(),
    body: b"",
    ws_upgrade: Some(client),
    stream_js: None,
  }
}

///|
extern "js" fn js_do_namespace_from_exports(
  ctx : @runtime.JsAny,
  export_name : String,
) -> @runtime.JsAny =
  #| (ctx, exportName) => {
  #|   const exportsObj = (ctx && ctx.exports) || (globalThis.__mf_cf_workers && globalThis.__mf_cf_workers.exports);
  #|   const ns = exportsObj ? exportsObj[exportName] : undefined;
  #|   if (ns == null) {
  #|     throw new Error(`[moonflare] Missing Cloudflare Durable Object export "${exportName}"`);
  #|   }
  #|   return ns;
  #| }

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
  { binding, env, ctx: None, export_name: None }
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
) -> @runtime.JsAny raise @runtime.HostError {
  match export_name {
    Some(name) =>
      match ctx {
        Some(c) => js_do_namespace_from_exports(c.raw_js(), name)
        None =>
          raise @runtime.HostError("Missing ExecutionContext for export binding")
      }
    None => env.js_binding(binding)
  }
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
}

///|
pub fn DurableObjectNamespace::get_by_name(
  self : DurableObjectNamespace,
  name : String,
  location_hint? : String,
) -> DurableObjectStub {
  {
    binding: self.binding,
    name: Some(name),
    id: None,
    location_hint,
    env: self.env,
    ctx: self.ctx,
    export_name: self.export_name,
  }
}

///|
pub fn DurableObjectNamespace::get_by_id(
  self : DurableObjectNamespace,
  id : String,
  location_hint? : String,
) -> DurableObjectStub {
  {
    binding: self.binding,
    name: None,
    id: Some(id),
    location_hint,
    env: self.env,
    ctx: self.ctx,
    export_name: self.export_name,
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
    Some(j) => @js_ffi.js_str(j)
    None => @js_ffi.js_undefined()
  }
  let id = @runtime.await_js(js_do_new_unique_id(ns, jurisdiction_arg))
  @js_ffi.js_as_string(id)
}

///|
pub async fn DurableObjectStub::fetch(
  self : DurableObjectStub,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> FetchResponse raise @runtime.HostError {
  let ns = resolve_do_namespace_js(
    self.binding,
    self.env,
    self.ctx,
    self.export_name,
  )
  let name_arg = match self.name {
    Some(n) => @js_ffi.js_str(n)
    None => @js_ffi.js_undefined()
  }
  let id_arg = match self.id {
    Some(i) => @js_ffi.js_str(i)
    None => @js_ffi.js_undefined()
  }
  let location_arg = match self.location_hint {
    Some(h) => @js_ffi.js_str(h)
    None => @js_ffi.js_undefined()
  }
  let resp = @runtime.await_js(
    js_do_stub_fetch(
      ns,
      name_arg,
      id_arg,
      location_arg,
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
extern "js" fn js_resp_has_websocket(resp : @runtime.JsAny) -> Bool =
  #| (resp) => !!(resp && resp.webSocket)

///|
extern "js" fn js_resp_websocket(resp : @runtime.JsAny) -> @runtime.JsAny =
  #| (resp) => resp.webSocket

///|
extern "js" fn js_resp_body(resp : @runtime.JsAny) -> @runtime.JsAny =
  #| (resp) => (resp && resp.body != null ? resp.body : undefined)

///|
/// Forward an HTTP request (including WebSocket 101 upgrades) to this Durable Object
/// and return the `@http.Response` directly.
pub async fn DurableObjectStub::fetch_http(
  self : DurableObjectStub,
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> @http.Response raise @runtime.HostError {
  let ns = resolve_do_namespace_js(
    self.binding,
    self.env,
    self.ctx,
    self.export_name,
  )
  let name_arg = match self.name {
    Some(n) => @js_ffi.js_str(n)
    None => @js_ffi.js_undefined()
  }
  let id_arg = match self.id {
    Some(i) => @js_ffi.js_str(i)
    None => @js_ffi.js_undefined()
  }
  let location_arg = match self.location_hint {
    Some(h) => @js_ffi.js_str(h)
    None => @js_ffi.js_undefined()
  }
  let resp = @runtime.await_js(
    js_do_stub_fetch(
      ns,
      name_arg,
      id_arg,
      location_arg,
      url,
      http_method,
      js_pairs_to_js_headers(headers),
      body,
    ),
  )
  let out_headers = @http.Headers::new()
  for pair in js_headers_to_pairs(js_resp_headers(resp)) {
    out_headers.append(pair.0, pair.1)
  }
  if js_resp_has_websocket(resp) {
    return @http.Response::from_websocket_js(
      js_resp_websocket(resp),
      headers=out_headers,
    )
  }
  let status = js_resp_status(resp)
  let raw_body = js_resp_body(resp)
  let null_body = status == 204 || status == 205 || status == 304
  if !null_body && !@js_ffi.js_is_nullish(raw_body) {
    // Preserve the streaming body directly (never buffer it away).
    return @http.Response::from_stream_js(raw_body, status=status, headers=out_headers)
  }
  @http.Response::new(b"", status=status, headers=out_headers)
}

///|
/// Invoke a Workers RPC method on this Durable Object stub with raw lossless
/// `@cf_sys.JsValue` arguments and return the raw `@cf_sys.JsValue` result
/// (caller is responsible for disposing any returned `RpcStub` / `RpcTarget`).
pub async fn DurableObjectStub::rpc_js(
  self : DurableObjectStub,
  method_name : String,
  args~ : Array[@cf_sys.JsValue] = [],
) -> @cf_sys.JsValue raise @runtime.HostError {
  let ns = resolve_do_namespace_js(
    self.binding,
    self.env,
    self.ctx,
    self.export_name,
  )
  let name_arg = match self.name {
    Some(n) => @js_ffi.js_str(n)
    None => @js_ffi.js_undefined()
  }
  let id_arg = match self.id {
    Some(i) => @js_ffi.js_str(i)
    None => @js_ffi.js_undefined()
  }
  let location_arg = match self.location_hint {
    Some(h) => @js_ffi.js_str(h)
    None => @js_ffi.js_undefined()
  }
  let js_args = @js_ffi.js_array_new()
  for a in args {
    @js_ffi.js_array_push(js_args, a)
  }
  @runtime.await_js(
    js_do_stub_rpc(ns, name_arg, id_arg, location_arg, method_name, js_args),
  )
}

///|
/// Invoke a Workers RPC method on this Durable Object stub using lossless
/// `StructuredValue` arguments and return value (`BigInt`, `Bytes`, `Date`,
/// `Map`, `Set`, etc.).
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
  priv raw_storage : @runtime.JsAny
}

///|
/// Execute a synchronous SQLite query inside a SQLite-backed Durable Object.
pub fn SqlStorage::exec(
  self : SqlStorage,
  query : String,
  params~ : Array[Json] = [],
) -> SqlStorageResult raise @runtime.HostError {
  let js_params = @js_ffi.js_array_new()
  for p in params {
    @js_ffi.js_array_push(js_params, @runtime.json_to_js_val(p))
  }
  let envelope = js_do_sql_exec_sync(self.raw_storage, query, js_params)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  let res = @js_ffi.js_obj_prop(envelope, "value")
  let raw_rows = @js_ffi.js_obj_prop(res, "rows")
  let rows : Array[Json] = []
  let row_len = @js_ffi.js_array_len(raw_rows)
  for i = 0; i < row_len; i = i + 1 {
    rows.push(
      @runtime.js_val_to_json_checked(@js_ffi.js_array_get(raw_rows, i)),
    )
  }
  let raw_cols = @js_ffi.js_obj_prop(res, "columnNames")
  let column_names : Array[String] = []
  let col_len = @js_ffi.js_array_len(raw_cols)
  for i = 0; i < col_len; i = i + 1 {
    column_names.push(@js_ffi.js_as_string(@js_ffi.js_array_get(raw_cols, i)))
  }
  {
    rows,
    column_names,
    rows_read: js_prop_int64_or(res, "rowsRead", 0L),
    rows_written: js_prop_int64_or(res, "rowsWritten", 0L),
  }
}

///|
fn sql_value_to_js(value : SqlValue) -> @runtime.JsAny {
  match value {
    Null => @js_ffi.js_null()
    // Cloudflare workerd's storage.sql.exec rejects JS BigInt parameters
    // ("Cannot convert a BigInt value to a number"), so bind as JS Number.
    Int(i) => @js_ffi.js_num(i.to_double())
    Real(r) => @js_ffi.js_num(r)
    Text(s) => @js_ffi.js_str(s)
    Blob(b) => js_sql_bytes_val(b)
  }
}

///|
fn js_val_to_sql_value(value : @runtime.JsAny) -> SqlValue {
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
  let js_params = @js_ffi.js_array_new()
  for p in params {
    @js_ffi.js_array_push(js_params, sql_value_to_js(p))
  }
  let envelope = js_do_sql_exec_raw_sync(self.raw_storage, query, js_params)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  let res = @js_ffi.js_obj_prop(envelope, "value")
  let raw_rows = @js_ffi.js_obj_prop(res, "rows")
  let rows : Array[Array[SqlValue]] = []
  let row_len = @js_ffi.js_array_len(raw_rows)
  for i = 0; i < row_len; i = i + 1 {
    let raw_row = @js_ffi.js_array_get(raw_rows, i)
    let row : Array[SqlValue] = []
    let cell_len = @js_ffi.js_array_len(raw_row)
    for j = 0; j < cell_len; j = j + 1 {
      row.push(js_val_to_sql_value(@js_ffi.js_array_get(raw_row, j)))
    }
    rows.push(row)
  }
  let raw_cols = @js_ffi.js_obj_prop(res, "columnNames")
  let column_names : Array[String] = []
  let col_len = @js_ffi.js_array_len(raw_cols)
  for i = 0; i < col_len; i = i + 1 {
    column_names.push(@js_ffi.js_as_string(@js_ffi.js_array_get(raw_cols, i)))
  }
  {
    rows,
    column_names,
    rows_read: js_prop_int64_or(res, "rowsRead", 0L),
    rows_written: js_prop_int64_or(res, "rowsWritten", 0L),
  }
}

///|
/// Return the synchronous SQLite database size in bytes.
pub fn SqlStorage::database_size(
  self : SqlStorage,
) -> Int64 raise @runtime.HostError {
  let envelope = js_do_sql_database_size_sync(self.raw_storage)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  @js_ffi.js_as_double(@js_ffi.js_obj_prop(envelope, "value")).to_int64()
}

///|
fn structured_value_to_js(
  value : StructuredValue,
) -> @runtime.JsAny raise @runtime.HostError {
  match value {
    Null => @js_ffi.js_null()
    Bool(b) => @js_ffi.js_bool(b)
    BigInt(n) => js_bigint_from_string(n.to_string())
    Number(d) => @js_ffi.js_num(d)
    String(s) => @js_ffi.js_str(s)
    Bytes(b) => js_sql_bytes_val(b)
    Date(ms) => {
      if ms < -8_640_000_000_000_000L || ms > 8_640_000_000_000_000L {
        raise @runtime.HostError("Out-of-range Date timestamp: \{ms}")
      }
      js_date_from_ms(ms.to_double())
    }
    Array(items) => {
      let out = @js_ffi.js_array_with_len(items.length())
      for i = 0; i < items.length(); i = i + 1 {
        @js_ffi.js_array_set(out, i, structured_value_to_js(items[i]))
      }
      out
    }
    Object(map) => {
      let out = @js_ffi.js_obj_new()
      for k, v in map {
        js_plain_obj_set(out, k, structured_value_to_js(v))
      }
      out
    }
    Map(entries) => {
      let out = js_map_new()
      for pair in entries {
        let (k, v) = pair
        js_map_set(out, structured_value_to_js(k), structured_value_to_js(v))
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
  value : @runtime.JsAny,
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
/// Synchronous KV API (`state.storage.kv`) available on SQLite-backed Durable Objects.
pub struct SyncKvStorage {
  do_id : String
  priv raw_storage : @runtime.JsAny
}

///|
pub fn SyncKvStorage::get(
  self : SyncKvStorage,
  key : String,
) -> Json? raise @runtime.HostError {
  let envelope = js_do_kv_get_sync(self.raw_storage, key)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  if !js_prop_bool_or(envelope, "found", false) {
    None
  } else {
    Some(
      @runtime.js_val_to_json_checked(@js_ffi.js_obj_prop(envelope, "value")),
    )
  }
}

///|
pub fn SyncKvStorage::put(
  self : SyncKvStorage,
  key : String,
  value : Json,
) -> Unit raise @runtime.HostError {
  let envelope = js_do_kv_put_sync(
    self.raw_storage,
    key,
    @runtime.json_to_js_val(value),
  )
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
}

///|
/// Synchronously read raw binary `Bytes` (`Uint8Array` / `ArrayBuffer`) from
/// SQLite DO `storage.kv`. Raises `HostError` if the stored value is non-binary.
pub fn SyncKvStorage::get_bytes(
  self : SyncKvStorage,
  key : String,
) -> Bytes? raise @runtime.HostError {
  let envelope = js_do_kv_get_bytes_sync(self.raw_storage, key)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  if !js_prop_bool_or(envelope, "found", false) {
    None
  } else {
    Some(@js_ffi.js_as_bytes(@js_ffi.js_obj_prop(envelope, "value")))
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
  let envelope = js_do_kv_put_bytes_sync(self.raw_storage, key, value)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
}

///|
/// Synchronously read a lossless V8 Structured Clone value from SQLite DO `storage.kv`.
pub fn SyncKvStorage::get_structured(
  self : SyncKvStorage,
  key : String,
) -> StructuredValue? raise @runtime.HostError {
  let envelope = js_do_kv_get_sync(self.raw_storage, key)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  if !js_prop_bool_or(envelope, "found", false) {
    None
  } else {
    Some(js_val_to_structured_value(@js_ffi.js_obj_prop(envelope, "value")))
  }
}

///|
/// Synchronously store a lossless V8 Structured Clone value in SQLite DO `storage.kv`.
pub fn SyncKvStorage::put_structured(
  self : SyncKvStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  let js_val = structured_value_to_js(value)
  let envelope = js_do_kv_put_sync(self.raw_storage, key, js_val)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
}

///|
pub fn SyncKvStorage::delete(
  self : SyncKvStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  let envelope = js_do_kv_delete_sync(self.raw_storage, key)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  js_prop_bool_or(envelope, "value", false)
}

///|
pub fn SyncKvStorage::list(
  self : SyncKvStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int,
) -> Array[(String, Json)] raise @runtime.HostError {
  let opts = @js_ffi.js_obj_new()
  match prefix {
    Some(p) => @js_ffi.js_obj_set(opts, "prefix", @js_ffi.js_str(p))
    None => ()
  }
  match start {
    Some(s) => @js_ffi.js_obj_set(opts, "start", @js_ffi.js_str(s))
    None => ()
  }
  match start_after {
    Some(sa) => @js_ffi.js_obj_set(opts, "startAfter", @js_ffi.js_str(sa))
    None => ()
  }
  match end {
    Some(e) => @js_ffi.js_obj_set(opts, "end", @js_ffi.js_str(e))
    None => ()
  }
  match reverse {
    Some(r) => @js_ffi.js_obj_set(opts, "reverse", @js_ffi.js_bool(r))
    None => ()
  }
  match limit {
    Some(n) => @js_ffi.js_obj_set(opts, "limit", @js_ffi.js_int(n))
    None => ()
  }
  let envelope = js_do_kv_list_sync(self.raw_storage, opts)
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
  let entries = @js_ffi.js_obj_prop(envelope, "value")
  let out : Array[(String, Json)] = []
  let len = @js_ffi.js_array_len(entries)
  for i = 0; i < len; i = i + 1 {
    let pair = @js_ffi.js_array_get(entries, i)
    let k = @js_ffi.js_as_string(@js_ffi.js_array_get(pair, 0))
    let v = @runtime.js_val_to_json_checked(@js_ffi.js_array_get(pair, 1))
    out.push((k, v))
  }
  out
}

///|
pub struct DurableObjectStorage {
  do_id : String
  sql : SqlStorage
  kv : SyncKvStorage
  priv raw_storage : @runtime.JsAny
}

///|
pub async fn DurableObjectStorage::get(
  self : DurableObjectStorage,
  key : String,
) -> Json? raise @runtime.HostError {
  let envelope = @runtime.await_js(js_do_storage_get(self.raw_storage, key))
  if !js_prop_bool_or(envelope, "found", false) {
    None
  } else {
    Some(
      @runtime.js_val_to_json_checked(@js_ffi.js_obj_prop(envelope, "value")),
    )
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
  let envelope = @runtime.await_js(
    js_do_storage_get_bytes(self.raw_storage, key),
  )
  if !js_prop_bool_or(envelope, "found", false) {
    None
  } else {
    Some(@js_ffi.js_as_bytes(@js_ffi.js_obj_prop(envelope, "value")))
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
    js_do_storage_put_bytes(self.raw_storage, key, value),
  )
  ()
}

///|
/// Read a lossless V8 Structured Clone value from Durable Object storage.
pub async fn DurableObjectStorage::get_structured(
  self : DurableObjectStorage,
  key : String,
) -> StructuredValue? raise @runtime.HostError {
  let envelope = @runtime.await_js(js_do_storage_get(self.raw_storage, key))
  if !js_prop_bool_or(envelope, "found", false) {
    None
  } else {
    Some(js_val_to_structured_value(@js_ffi.js_obj_prop(envelope, "value")))
  }
}

///|
/// Store a lossless V8 Structured Clone value in Durable Object storage.
pub async fn DurableObjectStorage::put_structured(
  self : DurableObjectStorage,
  key : String,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  let js_val = structured_value_to_js(value)
  let _ = @runtime.await_js(js_do_storage_put(self.raw_storage, key, js_val))
  ()
}

///|
pub async fn DurableObjectStorage::delete(
  self : DurableObjectStorage,
  key : String,
) -> Bool raise @runtime.HostError {
  let v = @runtime.await_js(js_do_storage_delete(self.raw_storage, key))
  @js_ffi.js_as_bool(v)
}

///|
pub async fn DurableObjectStorage::list(
  self : DurableObjectStorage,
  prefix? : String,
  start? : String,
  start_after? : String,
  end? : String,
  reverse? : Bool,
  limit? : Int,
  allow_concurrency? : Bool,
  no_cache? : Bool,
) -> Array[(String, Json)] raise @runtime.HostError {
  let opts = @js_ffi.js_obj_new()
  match prefix {
    Some(p) => @js_ffi.js_obj_set(opts, "prefix", @js_ffi.js_str(p))
    None => ()
  }
  match start {
    Some(s) => @js_ffi.js_obj_set(opts, "start", @js_ffi.js_str(s))
    None => ()
  }
  match start_after {
    Some(sa) => @js_ffi.js_obj_set(opts, "startAfter", @js_ffi.js_str(sa))
    None => ()
  }
  match end {
    Some(e) => @js_ffi.js_obj_set(opts, "end", @js_ffi.js_str(e))
    None => ()
  }
  match reverse {
    Some(r) => @js_ffi.js_obj_set(opts, "reverse", @js_ffi.js_bool(r))
    None => ()
  }
  match limit {
    Some(l) => @js_ffi.js_obj_set(opts, "limit", @js_ffi.js_int(l))
    None => ()
  }
  match allow_concurrency {
    Some(ac) =>
      @js_ffi.js_obj_set(opts, "allowConcurrency", @js_ffi.js_bool(ac))
    None => ()
  }
  match no_cache {
    Some(nc) => @js_ffi.js_obj_set(opts, "noCache", @js_ffi.js_bool(nc))
    None => ()
  }
  let entries = @runtime.await_js(js_do_storage_list(self.raw_storage, opts))
  let out : Array[(String, Json)] = []
  let len = @js_ffi.js_array_len(entries)
  for i = 0; i < len; i = i + 1 {
    let pair = @js_ffi.js_array_get(entries, i)
    let k = @js_ffi.js_as_string(@js_ffi.js_array_get(pair, 0))
    let v = @runtime.js_val_to_json_checked(@js_ffi.js_array_get(pair, 1))
    out.push((k, v))
  }
  out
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
  if @js_ffi.js_is_nullish(v) {
    None
  } else {
    Some(@js_ffi.js_as_double(v).to_int64())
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
  let envelope = js_do_storage_transaction_sync(self.raw_storage, fn() {
    let v = work() catch {
      e => {
        err.val = Some(e)
        return 0
      }
    }
    result.val = Some(v)
    1
  })
  if !js_prop_bool_or(envelope, "ok", false) {
    raise @runtime.HostError(
      @js_ffi.js_as_string(@js_ffi.js_obj_prop(envelope, "error")),
    )
  }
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
extern "js" fn js_do_state_incarnation(state : @runtime.JsAny) -> Int =
  #| (state) => {
  #|   if (state && typeof state === "object") {
  #|     let map = globalThis.__mf_do_incarnations;
  #|     if (!map) {
  #|       map = new WeakMap();
  #|       Object.defineProperty(globalThis, "__mf_do_incarnations", {
  #|         value: map,
  #|         enumerable: false,
  #|         configurable: true,
  #|       });
  #|     }
  #|     let id = map.get(state);
  #|     if (id === undefined) {
  #|       const next = ((globalThis.__mf_do_next_incarnation || 0) + 1) | 0;
  #|       globalThis.__mf_do_next_incarnation = next === 0 ? 1 : next;
  #|       id = globalThis.__mf_do_next_incarnation;
  #|       map.set(state, id);
  #|     }
  #|     return id | 0;
  #|   }
  #|   return 0;
  #| }

///|
pub struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
  incarnation : Int
  priv raw_state : @runtime.JsAny
}

///|
pub fn DurableObjectContext::from_js_state(
  class_name : String,
  state : @runtime.JsAny,
) -> DurableObjectContext {
  do_context_from_js(class_name, state)
}

///|
fn do_context_from_js(
  class_name : String,
  state : @runtime.JsAny,
) -> DurableObjectContext {
  let do_id = js_do_state_id(state)
  let name_v = js_do_state_name(state)
  let do_name = if @js_ffi.js_is_nullish(name_v) {
    None
  } else {
    Some(@js_ffi.js_as_string(name_v))
  }
  let raw_storage = js_do_state_storage(state)
  let sql : SqlStorage = { do_id, raw_storage }
  let kv : SyncKvStorage = { do_id, raw_storage }
  let storage : DurableObjectStorage = { do_id, sql, kv, raw_storage }
  let incarnation = js_do_state_incarnation(state)
  { class_name, do_id, do_name, storage, incarnation, raw_state: state }
}

///|
fn do_state_for(self : DurableObjectContext) -> @runtime.JsAny {
  self.raw_state
}

///|
pub async fn DurableObjectContext::accept_websocket(
  self : DurableObjectContext,
  ws : WebSocket,
  tags~ : Array[String] = [],
) -> Unit raise @runtime.HostError {
  let state = do_state_for(self)
  let tags_js = @js_ffi.js_array_new()
  for tag in tags {
    @js_ffi.js_array_push(tags_js, @js_ffi.js_str(tag))
  }
  let _ = @runtime.await_js(
    js_do_state_accept_websocket(state, ws.raw_js(), tags_js),
  )
  ()
}

///|
pub async fn DurableObjectContext::get_websockets(
  self : DurableObjectContext,
  tag? : String,
) -> Array[WebSocket] raise @runtime.HostError {
  let state = do_state_for(self)
  let tag_arg = match tag {
    Some(t) => @js_ffi.js_str(t)
    None => @js_ffi.js_undefined()
  }
  let list = @runtime.await_js(js_do_state_get_websockets(state, tag_arg))
  let out : Array[WebSocket] = []
  let len = @js_ffi.js_array_len(list)
  for i = 0; i < len; i = i + 1 {
    out.push(WebSocket::from_js(@js_ffi.js_array_get(list, i)))
  }
  out
}

///|
pub async fn DurableObjectContext::get_tags(
  self : DurableObjectContext,
  ws : WebSocket,
) -> Array[String] raise @runtime.HostError {
  let state = do_state_for(self)
  let list = @runtime.await_js(js_do_state_get_tags(state, ws.raw_js()))
  let out : Array[String] = []
  let len = @js_ffi.js_array_len(list)
  for i = 0; i < len; i = i + 1 {
    out.push(@js_ffi.js_as_string(@js_ffi.js_array_get(list, i)))
  }
  out
}

///|
pub async fn DurableObjectContext::set_websocket_auto_response(
  self : DurableObjectContext,
  request : String,
  response : String,
) -> Unit raise @runtime.HostError {
  let state = do_state_for(self)
  let _ = @runtime.await_js(
    js_do_state_set_ws_auto_response(state, request, response),
  )
  ()
}

///|
pub async fn[T] DurableObjectContext::block_concurrency_while(
  self : DurableObjectContext,
  work : async () -> T raise Error,
) -> T raise Error {
  let state = do_state_for(self)
  let result : Ref[T?] = { val: None, }
  let err : Ref[Error?] = { val: None, }
  let promise = js_do_state_block_concurrency_while(state, fn() {
    @runtime.run_js_promise(async fn() noraise {
      let value : Result[T, Error] = try {
        Ok(work())
      } catch {
        e => {
          err.val = Some(e)
          Err(e)
        }
      }
      match value {
        Ok(v) => result.val = Some(v)
        Err(_) => ()
      }
      @js_ffi.js_undefined()
    })
  })
  let _ = @runtime.await_js(promise)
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
extern "js" fn js_do_state_is_stale(state : @runtime.JsAny) -> Bool =
  #| (s) => Boolean(s && typeof s.__mf_is_stale === "function" && s.__mf_is_stale())

///|
pub fn DurableObjectContext::wait_until(
  self : DurableObjectContext,
  work : async () -> Unit noraise,
) -> Unit {
  let state = do_state_for(self)
  if js_do_state_is_stale(state) {
    return
  }
  let promise = @runtime.run_js_promise(async fn() {
    work()
    @js_ffi.js_undefined()
  })
  js_do_state_wait_until(state, promise)
}

///|
/// Convert an `@http.Response` into a `DurableObjectResponse` (JS target).
pub fn DurableObjectResponse::from_http(
  resp : @http.Response,
) -> DurableObjectResponse {
  let ws_upgrade : WebSocket? = match resp.websocket_js() {
    Some(raw) => Some(WebSocket::from_js(raw))
    None => None
  }
  let stream_js = resp.stream_js()
  // Extract headers without materializing (and without locking) the stream.
  let ev = resp.to_event_result()
  let parsed = @runtime.parse_json(ev.meta) catch { _ => Json::null() }
  let headers : Array[(String, String)] = []
  match parsed {
    Object(obj) =>
      match obj.get("headers") {
        Some(Array(entries)) =>
          for entry in entries {
            match entry {
              Array(pair) =>
                if pair.length() >= 2 {
                  match (pair[0], pair[1]) {
                    (String(k), String(v)) => headers.push((k, v))
                    _ => ()
                  }
                }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  { status: resp.status, headers, body: resp.body_bytes(), ws_upgrade, stream_js }
}

///|
fn js_make_do_response_from(resp : DurableObjectResponse) -> @runtime.JsAny {
  let is_null_status = resp.status == 204 || resp.status == 205 || resp.status == 304
  match resp.ws_upgrade {
    Some(ws) => js_make_do_response_ws(js_pairs_to_js_headers(resp.headers), ws.raw_js())
    None =>
      match resp.stream_js {
        Some(stream) =>
          if is_null_status {
            @js_ffi.cancel_js_stream(stream)
            js_make_do_response(
              resp.status,
              js_pairs_to_js_headers(resp.headers),
              b"",
            )
          } else {
            js_make_do_response_stream(
              resp.status,
              js_pairs_to_js_headers(resp.headers),
              stream,
            )
          }
        None =>
          js_make_do_response(
            resp.status,
            js_pairs_to_js_headers(resp.headers),
            resp.body,
          )
      }
  }
}

///|
pub fn on_durable_object_fetch(
  class_name : String,
  handler : async (DurableObjectContext, DurableObjectRequest) -> DurableObjectResponse raise Error,
) -> Unit {
  register_js_do_fetch(class_name, async fn(state, req, _env) {
    let ctx = do_context_from_js(class_name, state)
    let body = @js_ffi.js_as_bytes(@runtime.await_js(js_req_body_bytes(req)))
    let do_req : DurableObjectRequest = {
      http_method: js_req_method_str(req),
      url: js_req_url_str(req),
      headers: js_headers_to_pairs(js_req_headers_raw(req)),
      body,
    }
    let resp = handler(ctx, do_req)
    js_make_do_response_from(resp)
  })
}

///|
pub fn on_durable_object_fetch_with_env(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, DurableObjectRequest) -> DurableObjectResponse raise Error,
) -> Unit {
  register_js_do_fetch(class_name, async fn(state, req, env) {
    let ctx = do_context_from_js(class_name, state)
    let body = @js_ffi.js_as_bytes(@runtime.await_js(js_req_body_bytes(req)))
    let do_req : DurableObjectRequest = {
      http_method: js_req_method_str(req),
      url: js_req_url_str(req),
      headers: js_headers_to_pairs(js_req_headers_raw(req)),
      body,
    }
    let resp = handler(ctx, env, do_req)
    js_make_do_response_from(resp)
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
  register_js_do_alarm(class_name, async fn(state, env) {
    let ctx = do_context_from_js(class_name, state)
    handler(ctx, env)
  })
}

///|
pub fn on_durable_object_rpc(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, String, Array[Json]) -> Json raise Error,
) -> Unit {
  register_js_do_rpc(class_name, async fn(
    state,
    method_name,
    raw_args,
    env,
  ) {
    let ctx = do_context_from_js(class_name, state)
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

///|
pub fn on_durable_object_ws_message(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, WebSocketMessage) -> Unit raise Error,
) -> Unit {
  register_js_do_ws_message(class_name, async fn(
    state,
    raw_ws,
    raw_msg,
    env,
  ) {
    let ctx = do_context_from_js(class_name, state)
    let ws = WebSocket::from_js(raw_ws)
    let message = if js_ws_msg_is_string(raw_msg) {
      WebSocketMessage::Text(@js_ffi.js_as_string(raw_msg))
    } else {
      WebSocketMessage::Binary(@js_ffi.js_as_bytes(raw_msg))
    }
    handler(ctx, env, ws, message)
  })
}

///|
pub fn on_durable_object_ws_close(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, Int, String, Bool) -> Unit raise Error,
) -> Unit {
  register_js_do_ws_close(class_name, async fn(
    state,
    raw_ws,
    code,
    reason,
    was_clean,
    env,
  ) {
    let ctx = do_context_from_js(class_name, state)
    let ws = WebSocket::from_js(raw_ws)
    handler(ctx, env, ws, code, reason, was_clean)
  })
}

///|
pub fn on_durable_object_ws_error(
  class_name : String,
  handler : async (DurableObjectContext, @runtime.Env, WebSocket, String) -> Unit raise Error,
) -> Unit {
  register_js_do_ws_error(class_name, async fn(
    state,
    raw_ws,
    err_msg,
    env,
  ) {
    let ctx = do_context_from_js(class_name, state)
    let ws = WebSocket::from_js(raw_ws)
    handler(ctx, env, ws, err_msg)
  })
}
