///|
/// Defines shared JS helpers once on `globalThis.__mf_test` so every other
/// `extern "js"` snippet (which compiles into a separate JS function scope)
/// can reuse them.
extern "js" fn js_define_test_helpers() -> Unit =
  #| () => {
  #|   const H = globalThis.__mf_test || {};
  #|   H.toBytes = (input) => {
  #|     if (input instanceof Uint8Array) return input.slice();
  #|     if (input instanceof ArrayBuffer) return new Uint8Array(input).slice();
  #|     if (typeof input === "string") return new TextEncoder().encode(input);
  #|     if (input == null) return new Uint8Array(0);
  #|     return new Uint8Array(input);
  #|   };
  #|   H.rejectSync = (msg) => ({
  #|     then(_ok, err) {
  #|       if (err) err(new Error(String(msg)));
  #|       return undefined;
  #|     },
  #|   });
  #|   H.resolved = (value) => ({
  #|     then(ok, _err) {
  #|       return H.resolved(ok ? ok(value) : value);
  #|     },
  #|   });
  #|   H.syncThen = (value) => ({
  #|     then(ok, _err) {
  #|       return H.resolved(ok ? ok(value) : value);
  #|     },
  #|   });
  #|   H.makeHeadersObj = (pairs) => ({
  #|     _pairs: pairs || [],
  #|     forEach(cb) {
  #|       for (const [k, v] of this._pairs) cb(String(v), String(k));
  #|     },
  #|     get(name) {
  #|       const lower = String(name).toLowerCase();
  #|       for (const [k, v] of this._pairs) {
  #|         if (String(k).toLowerCase() === lower) return String(v);
  #|       }
  #|       return null;
  #|     },
  #|   });
  #|   H.makeFetchMock = (fetchCb) => {
  #|     const decoder = new TextDecoder();
  #|     const fn = (url, init) => {
  #|       const options = init || {};
  #|       const method = String(options.method || "GET").toUpperCase();
  #|       let headersArr = [];
  #|       if (options.headers) {
  #|         if (Array.isArray(options.headers)) {
  #|           headersArr = options.headers.map((pair) => [String(pair[0]), String(pair[1])]);
  #|         } else if (typeof options.headers.forEach === "function") {
  #|           options.headers.forEach((v, k) => headersArr.push([String(k), String(v)]));
  #|         } else if (typeof options.headers === "object") {
  #|           for (const [k, v] of Object.entries(options.headers)) {
  #|             headersArr.push([String(k), String(v)]);
  #|           }
  #|         }
  #|       }
  #|       const body = H.toBytes(options.body);
  #|       const res = fetchCb(String(url), method, JSON.stringify(headersArr), body);
  #|       const responseHeaders = Array.isArray(res && res.headers) ? res.headers : [];
  #|       const bytes = res && res.body instanceof Uint8Array ? res.body : new Uint8Array(0);
  #|       const ab = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|       const headersObj = H.makeHeadersObj(responseHeaders);
  #|       return {
  #|         status: res ? res.status | 0 : 404,
  #|         headers: headersObj,
  #|         arrayBuffer() {
  #|           return H.syncThen(ab);
  #|         },
  #|         text() {
  #|           return H.syncThen(decoder.decode(bytes));
  #|         },
  #|       };
  #|     };
  #|     fn.__mf_mock = true;
  #|     return fn;
  #|   };
  #|   H.makeCachesMock = (state) => {
  #|     const defaultName = "__default__";
  #|     const getMap = (name) => {
  #|       const n = name == null ? defaultName : String(name);
  #|       if (!state.cache.has(n)) state.cache.set(n, new Map());
  #|       return state.cache.get(n);
  #|     };
  #|     const makeCache = (map) => ({
  #|       match(url) {
  #|         const entry = map.get(String(url));
  #|         if (!entry) return Promise.resolve(null);
  #|         const ab = entry.body.buffer.slice(
  #|           entry.body.byteOffset,
  #|           entry.body.byteOffset + entry.body.byteLength,
  #|         );
  #|         return Promise.resolve({
  #|           status: entry.status,
  #|           headers: H.makeHeadersObj(entry.headers),
  #|           arrayBuffer() {
  #|             return Promise.resolve(ab);
  #|           },
  #|         });
  #|       },
  #|       put(url, response) {
  #|         const status = response && response.status != null ? response.status | 0 : 200;
  #|         const headers = [];
  #|         if (response && response.headers && typeof response.headers.forEach === "function") {
  #|           response.headers.forEach((v, k) => headers.push([String(k), String(v)]));
  #|         }
  #|         const readBody = response && typeof response.arrayBuffer === "function"
  #|           ? response.arrayBuffer()
  #|           : Promise.resolve(new Uint8Array(0).buffer);
  #|         return readBody.then((buf) => {
  #|           map.set(String(url), {
  #|             status,
  #|             headers,
  #|             body: new Uint8Array(buf),
  #|           });
  #|           return undefined;
  #|         });
  #|       },
  #|       delete(url) {
  #|         return Promise.resolve(map.delete(String(url)));
  #|       },
  #|     });
  #|     const caches = {
  #|       default: makeCache(getMap(defaultName)),
  #|       open(name) {
  #|         return Promise.resolve(makeCache(getMap(name)));
  #|       },
  #|     };
  #|     caches.__mf_mock = true;
  #|     return caches;
  #|   };
  #|   H.makeSyncPromise = () => {
  #|     function SyncPromise(executor) {
  #|       this._settled = false;
  #|       this._ok = false;
  #|       this._val = undefined;
  #|       this._cbs = [];
  #|       const self = this;
  #|       const settle = (ok, value) => {
  #|         if (self._settled) return;
  #|         self._settled = true;
  #|         self._ok = ok;
  #|         self._val = value;
  #|         const cbs = self._cbs;
  #|         self._cbs = [];
  #|         for (const cb of cbs) cb();
  #|       };
  #|       try {
  #|         executor(
  #|           (value) => settle(true, value),
  #|           (msg) => settle(false, msg instanceof Error ? msg : new Error(String(msg))),
  #|         );
  #|       } catch (err) {
  #|         settle(false, err);
  #|       }
  #|     }
  #|     const adopt = (value) => (value && typeof value.then === "function"
  #|       ? value
  #|       : new SyncPromise((resolve) => resolve(value)));
  #|     SyncPromise.prototype.then = function (onOk, onErr) {
  #|       const self = this;
  #|       const run = () => {
  #|         if (self._ok) {
  #|           if (typeof onOk === "function") {
  #|             try {
  #|               return adopt(onOk(self._val));
  #|             } catch (e) {
  #|               return SyncPromise.reject(e);
  #|             }
  #|           }
  #|           return adopt(self._val);
  #|         }
  #|         if (typeof onErr === "function") {
  #|           try {
  #|             return adopt(onErr(self._val));
  #|           } catch (e) {
  #|             return SyncPromise.reject(e);
  #|           }
  #|         }
  #|         return SyncPromise.reject(self._val);
  #|       };
  #|       if (self._settled) return run();
  #|       return new SyncPromise((resolve, reject) => {
  #|         self._cbs.push(() => {
  #|           let next;
  #|           try {
  #|             next = run();
  #|           } catch (e) {
  #|             reject(e);
  #|             return;
  #|           }
  #|           if (next && typeof next.then === "function") {
  #|             next.then(resolve, reject);
  #|           } else {
  #|             resolve(next);
  #|           }
  #|         });
  #|       });
  #|     };
  #|     SyncPromise.resolve = function (value) {
  #|       return adopt(value);
  #|     };
  #|     SyncPromise.reject = function (err) {
  #|       return new SyncPromise((_resolve, reject) => reject(err));
  #|     };
  #|     SyncPromise.all = function (values) {
  #|       return new SyncPromise((resolve, reject) => {
  #|         const arr = Array.isArray(values) ? values : [];
  #|         const out = new Array(arr.length);
  #|         let remaining = arr.length;
  #|         let failed = false;
  #|         const done = () => {
  #|           if (!failed && remaining === 0) resolve(out);
  #|         };
  #|         if (remaining === 0) {
  #|           resolve(out);
  #|           return;
  #|         }
  #|         for (let i = 0; i < arr.length; i++) {
  #|           const v = arr[i];
  #|           const onOk = (val) => {
  #|             if (failed) return;
  #|             out[i] = val;
  #|             remaining -= 1;
  #|             done();
  #|           };
  #|           const onErr = (err) => {
  #|             if (failed) return;
  #|             failed = true;
  #|             reject(err);
  #|           };
  #|           if (v && typeof v.then === "function") {
  #|             v.then(onOk, onErr);
  #|           } else {
  #|             onOk(v);
  #|           }
  #|         }
  #|       });
  #|     };
  #|     SyncPromise.__mf_sync_mock = true;
  #|     return SyncPromise;
  #|   };
  #|   H.makeDoStorage = (doId, state, sqlCb) => {
  #|     const ensure = () => {
  #|       if (!state.do_storage.has(doId)) {
  #|         throw new Error(
  #|           "No Durable Object storage '" + doId +
  #|           "' configured in TestEnv (register it via TestEnv::with_do_storage first)",
  #|         );
  #|       }
  #|       return state.do_storage.get(doId);
  #|     };
  #|     return {
  #|       get(key) {
  #|         const m = state.do_storage.get(doId);
  #|         if (!m || !m.has(key)) return Promise.resolve(undefined);
  #|         return Promise.resolve(m.get(key));
  #|       },
  #|       put(key, value) {
  #|         ensure().set(String(key), value);
  #|         return Promise.resolve();
  #|       },
  #|       delete(key) {
  #|         const m = state.do_storage.get(doId);
  #|         if (!m) return Promise.resolve(false);
  #|         return Promise.resolve(m.delete(String(key)));
  #|       },
  #|       list(opts) {
  #|         const options = opts || {};
  #|         const prefix = options.prefix || "";
  #|         const limit = options.limit != null ? Number(options.limit) : 1000;
  #|         const m = state.do_storage.get(doId);
  #|         if (!m) return Promise.resolve(new Map());
  #|         const keys = Array.from(m.keys())
  #|           .filter((k) => k.startsWith(prefix))
  #|           .sort()
  #|           .slice(0, limit);
  #|         const out = new Map();
  #|         for (const k of keys) out.set(k, m.get(k));
  #|         return Promise.resolve(out);
  #|       },
  #|       deleteAll() {
  #|         const m = state.do_storage.get(doId);
  #|         if (m) m.clear();
  #|         return Promise.resolve();
  #|       },
  #|       setAlarm(ms) {
  #|         state.do_alarms.set(doId, Number(ms));
  #|         return Promise.resolve();
  #|       },
  #|       getAlarm() {
  #|         return Promise.resolve(
  #|           state.do_alarms.has(doId) ? state.do_alarms.get(doId) : null,
  #|         );
  #|       },
  #|       deleteAlarm() {
  #|         state.do_alarms.delete(doId);
  #|         return Promise.resolve();
  #|       },
  #|       sql: {
  #|         exec(query, ...params) {
  #|           const rows = sqlCb(String(query), JSON.stringify(params));
  #|           if (rows == null) {
  #|             throw new Error(
  #|               "No SQL mock configured for query: " + query +
  #|               " (call TestEnv::with_sql_rows / with_sql_handler)",
  #|             );
  #|           }
  #|           const columnNames = rows.length > 0 ? Object.keys(rows[0]) : [];
  #|           return {
  #|             toArray() {
  #|               return rows;
  #|             },
  #|             columnNames,
  #|             rowsRead: rows.length,
  #|             rowsWritten: 0,
  #|           };
  #|         },
  #|         databaseSize: 0,
  #|       },
  #|     };
  #|   };
  #|   if (!H.__mf_scope_lock) H.__mf_scope_lock = Promise.resolve();
  #|   globalThis.__mf_test = H;
  #| }

///|
extern "js" fn js_build_test_env(
  spec_json : String,
  d1_cb : (String, String, String) -> @runtime.JsAny,
  sql_cb : (String, String) -> @runtime.JsAny,
  fetch_cb : (String, String, String, Bytes) -> @runtime.JsAny,
) -> @runtime.JsAny =
  #| (specJson, d1Cb, sqlCb, fetchCb) => {
  #|   const H = globalThis.__mf_test;
  #|   const spec = JSON.parse(specJson);
  #|   const encoder = new TextEncoder();
  #|   const decoder = new TextDecoder();
  #|   const state = {
  #|     kv: new Map(),
  #|     r2: new Map(),
  #|     queues: new Map(),
  #|     cache: new Map(),
  #|     do_storage: new Map(),
  #|     do_alarms: new Map(),
  #|   };
  #|   const env = {};
  #|   for (const [key, value] of Object.entries(spec.vars || {})) {
  #|     env[key] = value;
  #|   }
  #|   const makeKv = (binding, map) => ({
  #|     get(key, type) {
  #|       if (!map.has(key)) return null;
  #|       const bytes = map.get(key);
  #|       if (type === "json") {
  #|         try {
  #|           return JSON.parse(decoder.decode(bytes));
  #|         } catch (e) {
  #|           return H.rejectSync(
  #|             "KV JSON decode failed for '" + key + "': " +
  #|             (e && e.message ? String(e.message) : String(e)),
  #|           );
  #|         }
  #|       }
  #|       if (type === "arrayBuffer") {
  #|         return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|       }
  #|       return decoder.decode(bytes);
  #|     },
  #|     put(key, value) {
  #|       map.set(key, H.toBytes(value));
  #|       return undefined;
  #|     },
  #|     delete(key) {
  #|       map.delete(key);
  #|       return undefined;
  #|     },
  #|     list(opts) {
  #|       const options = opts || {};
  #|       const prefix = options.prefix || "";
  #|       const limit = options.limit != null ? Number(options.limit) : 1000;
  #|       const cursor = options.cursor != null ? String(options.cursor) : null;
  #|       const names = Array.from(map.keys())
  #|         .filter((k) => k.startsWith(prefix))
  #|         .sort();
  #|       let start = 0;
  #|       if (cursor != null) {
  #|         while (start < names.length && names[start] <= cursor) start++;
  #|       }
  #|       const sliced = names.slice(start, start + limit);
  #|       return {
  #|         keys: sliced.map((name) => ({
  #|           name,
  #|           expiration: undefined,
  #|           metadata: undefined,
  #|         })),
  #|         list_complete: start + sliced.length >= names.length,
  #|         cursor: start + sliced.length < names.length ? sliced[sliced.length - 1] : undefined,
  #|       };
  #|     },
  #|   });
  #|   for (const [binding, entries] of Object.entries(spec.kv || {})) {
  #|     const map = new Map();
  #|     for (const [key, raw] of Object.entries(entries)) {
  #|       map.set(key, H.toBytes(raw));
  #|     }
  #|     state.kv.set(binding, map);
  #|     env[binding] = makeKv(binding, map);
  #|   }
  #|   const makeR2 = (binding, map) => {
  #|     const headOf = (key, entry) => ({
  #|       key,
  #|       size: entry.body.byteLength,
  #|       etag: `etag-${entry.body.byteLength}`,
  #|       httpMetadata: entry.httpMetadata || {},
  #|       customMetadata: entry.customMetadata || {},
  #|     });
  #|     return {
  #|       put(key, body, opts) {
  #|         const options = opts || {};
  #|         const entry = {
  #|           body: H.toBytes(body),
  #|           httpMetadata: Object.assign({}, options.httpMetadata || {}),
  #|           customMetadata: Object.assign({}, options.customMetadata || {}),
  #|         };
  #|         map.set(key, entry);
  #|         return headOf(key, entry);
  #|       },
  #|       get(key, opts) {
  #|         const entry = map.get(key);
  #|         if (!entry) return null;
  #|         const head = headOf(key, entry);
  #|         const options = opts || {};
  #|         const wantEtag = options.onlyIf
  #|           ? (options.onlyIf.etagMatches != null ? options.onlyIf.etagMatches : options.onlyIf.etag)
  #|           : null;
  #|         if (wantEtag != null && String(wantEtag) !== head.etag) {
  #|           return Object.assign({}, head);
  #|         }
  #|         let bytes = entry.body;
  #|         if (options.range) {
  #|           const offset = options.range.offset != null ? Number(options.range.offset) : 0;
  #|           const length = options.range.length != null
  #|             ? Number(options.range.length)
  #|             : bytes.byteLength - offset;
  #|           const from = Math.max(0, offset);
  #|           bytes = bytes.slice(from, from + length);
  #|         }
  #|         return Object.assign({}, head, {
  #|           body: bytes,
  #|           arrayBuffer() {
  #|             return H.syncThen(
  #|               bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
  #|             );
  #|           },
  #|           text() {
  #|             return H.syncThen(decoder.decode(bytes));
  #|           },
  #|         });
  #|       },
  #|       head(key) {
  #|         const entry = map.get(key);
  #|         return entry ? headOf(key, entry) : null;
  #|       },
  #|       delete(keys) {
  #|         const list = Array.isArray(keys) ? keys : [keys];
  #|         for (const key of list) map.delete(String(key));
  #|         return undefined;
  #|       },
  #|       list(opts) {
  #|         const options = opts || {};
  #|         const prefix = options.prefix || "";
  #|         const delimiter = options.delimiter || "";
  #|         const limit = options.limit != null ? Number(options.limit) : 1000;
  #|         const cursor = options.cursor != null ? String(options.cursor) : null;
  #|         const names = Array.from(map.keys())
  #|           .filter((k) => k.startsWith(prefix))
  #|           .sort();
  #|         let start = 0;
  #|         if (cursor != null) {
  #|           while (start < names.length && names[start] <= cursor) start++;
  #|         }
  #|         const objects = [];
  #|         const delimitedPrefixes = [];
  #|         let i = start;
  #|         for (; i < names.length && objects.length < limit; i++) {
  #|           const key = names[i];
  #|           const rest = key.slice(prefix.length);
  #|           const idx = delimiter ? rest.indexOf(delimiter) : -1;
  #|           if (idx >= 0) {
  #|             const dp = prefix + rest.slice(0, idx) + delimiter;
  #|             if (!delimitedPrefixes.includes(dp)) delimitedPrefixes.push(dp);
  #|           } else {
  #|             objects.push(headOf(key, map.get(key)));
  #|           }
  #|         }
  #|         return {
  #|           objects,
  #|           truncated: i < names.length,
  #|           cursor: i < names.length ? names[i - 1] : undefined,
  #|           delimitedPrefixes,
  #|         };
  #|       },
  #|     };
  #|   };
  #|   for (const [binding, entries] of Object.entries(spec.r2 || {})) {
  #|     const map = new Map();
  #|     for (const [key, raw] of Object.entries(entries)) {
  #|       map.set(key, {
  #|         body: H.toBytes(raw.body || []),
  #|         httpMetadata: { contentType: raw.contentType || "application/octet-stream" },
  #|         customMetadata: Object.assign({}, raw.customMetadata || {}),
  #|       });
  #|     }
  #|     state.r2.set(binding, map);
  #|     env[binding] = makeR2(binding, map);
  #|   }
  #|   for (const binding of Object.keys(spec.queues || {})) {
  #|     const messages = Array.isArray(spec.queues[binding]) ? spec.queues[binding].slice() : [];
  #|     state.queues.set(binding, messages);
  #|     env[binding] = {
  #|       send(body) {
  #|         messages.push(body);
  #|         return undefined;
  #|       },
  #|       sendBatch(items) {
  #|         for (const item of items || []) {
  #|           messages.push(item && item.body !== undefined ? item.body : item);
  #|         }
  #|         return undefined;
  #|       },
  #|     };
  #|   }
  #|   const makeD1Result = (rows, changes) => ({
  #|     results: Array.isArray(rows) ? rows : [],
  #|     success: true,
  #|     meta: { changes: changes | 0, last_row_id: 0, duration: 0 },
  #|   });
  #|   for (const binding of spec.d1 || []) {
  #|     const makeStmt = (sql, params) => ({
  #|       bind(...nextParams) {
  #|         return makeStmt(sql, nextParams);
  #|       },
  #|       all() {
  #|         const rows = d1Cb(binding, sql, JSON.stringify(params));
  #|         return makeD1Result(rows, 0);
  #|       },
  #|       first(column) {
  #|         const rows = d1Cb(binding, sql, JSON.stringify(params));
  #|         if (!Array.isArray(rows) || rows.length === 0) return null;
  #|         const row = rows[0];
  #|         if (
  #|           column != null &&
  #|           row &&
  #|           typeof row === "object" &&
  #|           !Array.isArray(row)
  #|         ) {
  #|           if (Object.prototype.hasOwnProperty.call(row, String(column))) {
  #|             return row[String(column)];
  #|           }
  #|           return null;
  #|         }
  #|         return row;
  #|       },
  #|       run() {
  #|         const rows = d1Cb(binding, sql, JSON.stringify(params));
  #|         return makeD1Result(rows, Array.isArray(rows) ? rows.length : 0);
  #|       },
  #|       _sql: sql,
  #|       _params: params,
  #|     });
  #|     env[binding] = {
  #|       prepare(sql) {
  #|         return makeStmt(String(sql), []);
  #|       },
  #|       exec(sql) {
  #|         const rows = d1Cb(binding, String(sql), "[]");
  #|         return {
  #|           count: Array.isArray(rows) ? rows.length : 0,
  #|           duration: 0,
  #|         };
  #|       },
  #|       batch(stmts) {
  #|         return (stmts || []).map((stmt) => {
  #|           const rows = d1Cb(binding, stmt._sql, JSON.stringify(stmt._params || []));
  #|           return makeD1Result(rows, 0);
  #|         });
  #|       },
  #|     };
  #|   }
  #|   for (const [doId, entries] of Object.entries(spec.doStorage || {})) {
  #|     const map = new Map();
  #|     for (const [key, value] of Object.entries(entries)) map.set(key, value);
  #|     state.do_storage.set(doId, map);
  #|   }
  #|   for (const [doId, ms] of Object.entries(spec.doAlarms || {})) {
  #|     state.do_alarms.set(doId, Number(ms));
  #|   }
  #|   for (const [name, entries] of Object.entries(spec.cache || {})) {
  #|     const map = new Map();
  #|     for (const [url, raw] of Object.entries(entries)) {
  #|       map.set(url, {
  #|         status: (raw && raw.status) | 0,
  #|         headers: (raw && raw.headers) || [],
  #|         body: H.toBytes((raw && raw.body) || []),
  #|       });
  #|     }
  #|     state.cache.set(name, map);
  #|   }
  #|   Object.defineProperty(env, "__mf_test_state", {
  #|     value: state,
  #|     enumerable: false,
  #|   });
  #|   env.__mf_fetch_cb = fetchCb;
  #|   env.__mf_sql_cb = sqlCb;
  #|   env.__mf_make_do_storage = (doId) => H.makeDoStorage(String(doId), state, sqlCb);
  #|   return env;
  #| }

///|
extern "js" fn js_extract_env_state(env : @runtime.JsAny) -> String =
  #| (env) => {
  #|   const state = env.__mf_test_state;
  #|   const bytesOut = (bytes) => Array.from(bytes);
  #|   const kv = {};
  #|   for (const [binding, map] of state.kv) {
  #|     const store = {};
  #|     for (const [key, value] of map) store[key] = bytesOut(value);
  #|     kv[binding] = store;
  #|   }
  #|   const r2 = {};
  #|   for (const [binding, map] of state.r2) {
  #|     const store = {};
  #|     for (const [key, value] of map) {
  #|       store[key] = {
  #|         body: bytesOut(value.body),
  #|         contentType: (value.httpMetadata && value.httpMetadata.contentType) || "application/octet-stream",
  #|         customMetadata: value.customMetadata || {},
  #|       };
  #|     }
  #|     r2[binding] = store;
  #|   }
  #|   const queues = {};
  #|   for (const [binding, messages] of state.queues) queues[binding] = messages;
  #|   const cache = {};
  #|   for (const [name, map] of state.cache) {
  #|     const store = {};
  #|     for (const [url, entry] of map) {
  #|       store[url] = {
  #|         status: entry.status,
  #|         headers: entry.headers,
  #|         body: bytesOut(entry.body),
  #|       };
  #|     }
  #|     cache[name] = store;
  #|   }
  #|   const doStorage = {};
  #|   for (const [doId, map] of state.do_storage) {
  #|     const store = {};
  #|     for (const [key, value] of map) store[key] = value;
  #|     doStorage[doId] = store;
  #|   }
  #|   const doAlarms = {};
  #|   for (const [doId, ms] of state.do_alarms) doAlarms[doId] = ms;
  #|   return JSON.stringify({ kv, r2, queues, cache, doStorage, doAlarms });
  #| }

///|
extern "js" fn js_make_test_ctx() -> @runtime.JsAny =
  #| () => {
  #|   const pending = [];
  #|   return {
  #|     __pending: pending,
  #|     waitUntil(promise) {
  #|       pending.push(promise);
  #|       return undefined;
  #|     },
  #|     passThroughOnException() {},
  #|   };
  #| }

///|
extern "js" fn js_make_fetch_result(
  status : Int32,
  headers_json : String,
  body : Bytes,
) -> @runtime.JsAny =
  #| (status, headersJson, body) => ({
  #|   status: status | 0,
  #|   headers: JSON.parse(headersJson),
  #|   body,
  #| })

///|
/// Install fetch / caches / (optionally) SyncPromise mocks and return a
/// restore handle. Used by `run_async`, which manages the lifecycle itself.
extern "js" fn js_begin_scope(env : @runtime.JsAny, use_sync : Bool) -> @runtime.JsAny =
  #| (env, useSync) => {
  #|   const H = globalThis.__mf_test;
  #|   const save = (name) => (Object.prototype.hasOwnProperty.call(globalThis, name)
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, name) }
  #|     : { had: false, desc: null });
  #|   const prev = {
  #|     fetch: save("fetch"),
  #|     caches: save("caches"),
  #|     Promise: save("Promise"),
  #|   };
  #|   globalThis.fetch = H.makeFetchMock(env.__mf_fetch_cb);
  #|   globalThis.caches = H.makeCachesMock(env.__mf_test_state);
  #|   if (useSync) globalThis.Promise = H.makeSyncPromise();
  #|   return prev;
  #| }

///|
extern "js" fn js_end_scope(prev : @runtime.JsAny) -> Unit =
  #| (prev) => {
  #|   const restore = (name, saved) => {
  #|     if (saved && saved.had) {
  #|       Object.defineProperty(globalThis, name, saved.desc);
  #|     } else {
  #|       delete globalThis[name];
  #|     }
  #|   };
  #|   restore("fetch", prev.fetch);
  #|   restore("caches", prev.caches);
  #|   restore("Promise", prev.Promise);
  #| }

///|
/// Acquire the global TestEnv scope lock. `run_async` scopes serialize on this
/// lock so two concurrent `run_async` calls (the MoonBit async test driver runs
/// `async test` blocks concurrently) never clobber each other's `fetch` /
/// `caches` globals. Resolves with a `release` function.
extern "js" fn js_acquire_scope() -> @runtime.JsAny =
  #| () => {
  #|   const key = "__mf_test_scope_lock";
  #|   if (!globalThis[key]) {
  #|     Object.defineProperty(globalThis, key, {
  #|       value: { tail: Promise.resolve(), pending: 0 },
  #|       enumerable: false,
  #|       configurable: true,
  #|       writable: true,
  #|     });
  #|   }
  #|   const holder = globalThis[key];
  #|   holder.pending += 1;
  #|   const prev = holder.tail;
  #|   let release;
  #|   holder.tail = new Promise((r) => { release = r; });
  #|   return prev.then(() => () => {
  #|     holder.pending -= 1;
  #|     if (holder.pending === 0 && globalThis[key] === holder) {
  #|       delete globalThis[key];
  #|     }
  #|     release();
  #|   });
  #| }

///|
extern "js" fn js_release_scope(release : @runtime.JsAny) -> Unit =
  #| (release) => {
  #|   if (typeof release === "function") release();
  #| }

///|
/// Run `work` synchronously with fetch / caches / SyncPromise installed,
/// guaranteeing the originals are restored in a JS-side `finally` block even
/// if the MoonBit closure panics or a JS exception escapes.
extern "js" fn js_run_sync_scope(
  env : @runtime.JsAny,
  work : () -> Unit,
  on_error : (String) -> Unit,
) -> Unit =
  #| (env, work, onError) => {
  #|   const H = globalThis.__mf_test;
  #|   const save = (name) => (Object.prototype.hasOwnProperty.call(globalThis, name)
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, name) }
  #|     : { had: false, desc: null });
  #|   const restore = (name, saved) => {
  #|     if (saved.had) {
  #|       Object.defineProperty(globalThis, name, saved.desc);
  #|     } else {
  #|       delete globalThis[name];
  #|     }
  #|   };
  #|   const savedFetch = save("fetch");
  #|   const savedCaches = save("caches");
  #|   const savedPromise = save("Promise");
  #|   try {
  #|     globalThis.fetch = H.makeFetchMock(env.__mf_fetch_cb);
  #|     globalThis.caches = H.makeCachesMock(env.__mf_test_state);
  #|     globalThis.Promise = H.makeSyncPromise();
  #|     work();
  #|   } catch (e) {
  #|     onError(e && e.message ? String(e.message) : String(e));
  #|   } finally {
  #|     restore("fetch", savedFetch);
  #|     restore("caches", savedCaches);
  #|     restore("Promise", savedPromise);
  #|   }
  #| }

///|
extern "js" fn js_globals_clean_raw() -> Bool =
  #| () => {
  #|   return !(globalThis.Promise && globalThis.Promise.__mf_sync_mock) &&
  #|     !(globalThis.caches && globalThis.caches.__mf_mock) &&
  #|     !(globalThis.fetch && globalThis.fetch.__mf_mock) &&
  #|     !("__mf_test" in globalThis);
  #| }

///|
/// Returns `true` when the JS globals (`fetch` / `caches` / `Promise`) are NOT
/// currently replaced by a test mock. Used by tests to assert globals are
/// restored after a run (even one that raised). JS target only.
pub fn js_globals_clean() -> Bool {
  js_globals_clean_raw()
}

///|
extern "js" fn js_delete_test_helpers() -> Unit =
  #| () => {
  #|   delete globalThis.__mf_test;
  #| }

///|
/// Drain all `ctx.wait_until` promises registered on the JS test context,
/// looping so `wait_until` calls made *during* draining are also awaited.
/// Returns a native Promise; the first background rejection (if any) is
/// re-thrown after the full drain so it surfaces cleanly.
extern "js" fn js_drain_wait_until(ctx : @runtime.JsAny) -> @runtime.JsAny =
  #| (ctx) => (async () => {
  #|   let firstErr = null;
  #|   while (ctx && Array.isArray(ctx.__pending) && ctx.__pending.length > 0) {
  #|     const batch = ctx.__pending.splice(0, ctx.__pending.length);
  #|     const results = await Promise.allSettled(batch);
  #|     for (const r of results) {
  #|       if (r.status === "rejected" && firstErr == null) {
  #|         firstErr = r.reason && r.reason.message
  #|           ? String(r.reason.message)
  #|           : String(r.reason);
  #|       }
  #|     }
  #|   }
  #|   if (firstErr != null) throw new Error(firstErr);
  #| })();

///|
/// Count unresolved promises still queued on the JS test context's
/// `wait_until` list. On the synchronous (`run`) path these are `SyncPromise`
/// instances, so an unresolved `wait_until` is detectable via `_settled`.
extern "js" fn js_pending_unresolved(ctx : @runtime.JsAny) -> Int32 =
  #| (ctx) => {
  #|   if (!ctx || !Array.isArray(ctx.__pending)) return 0;
  #|   let n = 0;
  #|   for (const p of ctx.__pending) {
  #|     if (p && typeof p.then === "function" && p._settled !== true) n += 1;
  #|   }
  #|   return n;
  #| }

///|
/// Build a mock Durable Object `state` object backed by this TestEnv's storage
/// so `@bindings.DurableObjectContext::from_js_state` can construct a real DO
/// context on the JS target.
extern "js" fn js_make_do_state(
  env : @runtime.JsAny,
  do_id : String,
  do_name : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (env, doId, doName) => {
  #|   const storage = env.__mf_make_do_storage(String(doId));
  #|   return {
  #|     id: {
  #|       toString() { return String(doId); },
  #|       name: doName,
  #|     },
  #|     storage,
  #|     blockConcurrencyWhile(fn) { return fn(); },
  #|     waitUntil() {},
  #|   };
  #| }

///|
extern "js" fn js_sync_promise_probe_raw() -> String =
  #| () => {
  #|   const H = globalThis.__mf_test;
  #|   const SyncPromise = H.makeSyncPromise();
  #|   const out = {};
  #|   const chain = [];
  #|   SyncPromise.resolve(1)
  #|     .then((x) => x + 1)
  #|     .then((x) => x * 10)
  #|     .then((x) => chain.push(x));
  #|   out.chain = chain;
  #|   let thrown = null;
  #|   SyncPromise.resolve(1).then(() => { throw new Error("boom"); }).then(
  #|     () => {},
  #|     (e) => { thrown = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   out.thrown = thrown;
  #|   let allRejected = null;
  #|   SyncPromise.all([SyncPromise.resolve(1), SyncPromise.reject(new Error("nope"))]).then(
  #|     () => {},
  #|     (e) => { allRejected = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   out.allRejected = allRejected;
  #|   let allValues = null;
  #|   SyncPromise.all([SyncPromise.resolve(2), SyncPromise.resolve(3)]).then(
  #|     (vals) => { allValues = vals; },
  #|     () => {},
  #|   );
  #|   out.allValues = allValues;
  #|   let propagated = null;
  #|   SyncPromise.reject(new Error("r")).then((x) => x).then(
  #|     () => {},
  #|     (e) => { propagated = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   out.propagated = propagated;
  #|   return JSON.stringify(out);
  #| }

///|
/// Exercise the synchronous `SyncPromise` shim and return a JSON summary of
/// the chaining / throw / `all` behaviors. JS target only.
pub fn js_sync_promise_probe() -> String {
  js_define_test_helpers()
  let out = js_sync_promise_probe_raw()
  js_delete_test_helpers()
  out
}

///|
fn env_bytes_to_json(bytes : Bytes) -> Json {
  let arr : Array[Json] = []
  for i in 0..<bytes.length() {
    arr.push(Json::number(bytes[i].to_int().to_double()))
  }
  Json::array(arr)
}

///|
fn env_bytes_from_json(json : Json) -> Bytes {
  match json {
    Array(arr) => {
      let buf : FixedArray[Byte] = FixedArray::make(arr.length(), b'\x00')
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          Number(n, ..) => buf[i] = n.to_int().to_byte()
          _ => buf[i] = b'\x00'
        }
      }
      Bytes::from_array(buf[:])
    }
    _ => b""
  }
}

///|
fn TestEnv::to_js_spec_json(self : TestEnv) -> String {
  let root : Map[String, Json] = Map([])
  let vars_obj : Map[String, Json] = Map([])
  self.vars.each(fn(k, v) { vars_obj.set(k, Json::string(v)) })
  root.set("vars", Json::object(vars_obj))
  let kv_obj : Map[String, Json] = Map([])
  self.kv_stores.each(fn(binding, store) {
    let store_obj : Map[String, Json] = Map([])
    store.each(fn(k, v) { store_obj.set(k, env_bytes_to_json(v)) })
    kv_obj.set(binding, Json::object(store_obj))
  })
  root.set("kv", Json::object(kv_obj))
  let r2_obj : Map[String, Json] = Map([])
  self.r2_stores.each(fn(binding, store) {
    let store_obj : Map[String, Json] = Map([])
    store.each(fn(k, stored) {
      let entry : Map[String, Json] = Map([])
      entry.set("body", env_bytes_to_json(stored.body))
      entry.set("contentType", Json::string(stored.content_type))
      let custom : Map[String, Json] = Map([])
      stored.custom_metadata.each(fn(ck, cv) {
        custom.set(ck, Json::string(cv))
      })
      entry.set("customMetadata", Json::object(custom))
      store_obj.set(k, Json::object(entry))
    })
    r2_obj.set(binding, Json::object(store_obj))
  })
  root.set("r2", Json::object(r2_obj))
  let queues_obj : Map[String, Json] = Map([])
  self.queue_sent.each(fn(binding, messages) {
    queues_obj.set(binding, Json::array(messages.copy()))
  })
  root.set("queues", Json::object(queues_obj))
  let d1_names : Array[Json] = []
  self.d1_mocks.each(fn(binding, _handler) {
    d1_names.push(Json::string(binding))
  })
  root.set("d1", Json::array(d1_names))
  let cache_obj : Map[String, Json] = Map([])
  self.cache_entries.each(fn(name, store) {
    let store_obj : Map[String, Json] = Map([])
    store.each(fn(url, entry) {
      let (status, headers, cbody) = entry
      let e : Map[String, Json] = Map([])
      e.set("status", Json::number(status.to_double()))
      e.set("headers", env_pairs_json(headers))
      e.set("body", env_bytes_to_json(cbody))
      store_obj.set(url, Json::object(e))
    })
    cache_obj.set(name, Json::object(store_obj))
  })
  root.set("cache", Json::object(cache_obj))
  let do_storage_obj : Map[String, Json] = Map([])
  self.do_storage.each(fn(do_id, store) {
    let store_obj : Map[String, Json] = Map([])
    store.each(fn(k, v) { store_obj.set(k, v) })
    do_storage_obj.set(do_id, Json::object(store_obj))
  })
  root.set("doStorage", Json::object(do_storage_obj))
  let do_alarms_obj : Map[String, Json] = Map([])
  self.do_alarms.each(fn(do_id, ms) {
    do_alarms_obj.set(do_id, Json::number(ms.to_double()))
  })
  root.set("doAlarms", Json::object(do_alarms_obj))
  @runtime.stringify_json(Json::object(root))
}

///|
fn env_json_int_or(obj : Map[String, Json], key : String, default : Int32) -> Int32 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default
  }
}

///|
fn TestEnv::load_js_state_json(self : TestEnv, raw : String) -> Unit {
  let root = env_parse_object(raw)
  match root.get("kv") {
    Some(Object(kv_obj)) =>
      kv_obj.each(fn(binding, binding_val) {
        match binding_val {
          Object(store_obj) => {
            let store : Map[String, Bytes] = Map([])
            store_obj.each(fn(k, bytes_json) {
              store.set(k, env_bytes_from_json(bytes_json))
            })
            self.kv_stores.set(binding, store)
          }
          _ => ()
        }
      })
    _ => ()
  }
  match root.get("r2") {
    Some(Object(r2_obj)) =>
      r2_obj.each(fn(binding, binding_val) {
        match binding_val {
          Object(store_obj) => {
            let store : Map[String, R2Stored] = Map([])
            store_obj.each(fn(k, entry_json) {
              match entry_json {
                Object(entry) => {
                  let body = match entry.get("body") {
                    Some(b) => env_bytes_from_json(b)
                    None => b""
                  }
                  let content_type = env_json_string_or(
                    entry,
                    "contentType",
                    "application/octet-stream",
                  )
                  let custom : Map[String, String] = Map([])
                  match entry.get("customMetadata") {
                    Some(Object(custom_obj)) =>
                      custom_obj.each(fn(ck, cv) {
                        match cv {
                          String(s) => custom.set(ck, s)
                          _ => ()
                        }
                      })
                    _ => ()
                  }
                  store.set(k, {
                    body,
                    content_type,
                    custom_metadata: custom,
                  })
                }
                _ => ()
              }
            })
            self.r2_stores.set(binding, store)
          }
          _ => ()
        }
      })
    _ => ()
  }
  match root.get("queues") {
    Some(Object(queues_obj)) =>
      queues_obj.each(fn(binding, msgs_json) {
        self.queue_sent.set(binding, env_json_array(msgs_json))
      })
    _ => ()
  }
  match root.get("cache") {
    Some(Object(cache_obj)) =>
      cache_obj.each(fn(name, name_val) {
        match name_val {
          Object(store_obj) => {
            let store : Map[String, (Int32, Array[(String, String)], Bytes)] = Map([])
            store_obj.each(fn(url, entry_json) {
              match entry_json {
                Object(entry) => {
                  let status = env_json_int_or(entry, "status", 200)
                  let headers = env_json_pairs(env_json_opt_json(entry, "headers"))
                  let body = env_bytes_from_json(env_json_opt_json(entry, "body"))
                  store.set(url, (status, headers, body))
                }
                _ => ()
              }
            })
            self.cache_entries.set(name, store)
          }
          _ => ()
        }
      })
    _ => ()
  }
  match root.get("doStorage") {
    Some(Object(do_storage_obj)) =>
      do_storage_obj.each(fn(do_id, val) {
        match val {
          Object(store_obj) => {
            let store : Map[String, Json] = Map([])
            store_obj.each(fn(k, v) { store.set(k, v) })
            self.do_storage.set(do_id, store)
          }
          _ => ()
        }
      })
    _ => ()
  }
  match root.get("doAlarms") {
    Some(Object(do_alarms_obj)) => {
      self.do_alarms.clear()
      do_alarms_obj.each(fn(do_id, val) {
        match val {
          Number(n, ..) => self.do_alarms.set(do_id, n.to_int64())
          _ => ()
        }
      })
    }
    _ => ()
  }
}

///|
fn js_pairs_json_string(pairs : Array[(String, String)]) -> String {
  @runtime.stringify_json(env_pairs_json(pairs))
}

///|
/// Active TestEnv scope depth (0 = none). Guards against overlapping /
/// concurrent scopes that would clobber each other's global mocks.
let js_scope_depth : Ref[Int32] = { val: 0 }

///|
/// Nonzero while a `run_async` scope is active. Async scopes must not overlap
/// or nest (they interleave at `await` points and would clobber globals).
let js_async_depth : Ref[Int32] = { val: 0 }

///|
/// Build the mock JS `env` object (with all configured bindings, state, and
/// callbacks) for a TestEnv run on the JS target.
fn TestEnv::build_js_env(self : TestEnv) -> @runtime.JsAny {
  let d1_cb = fn(binding : String, sql : String, params_json : String) {
    let parsed = @runtime.parse_json(params_json) catch { _ => Json::null() }
    let params = env_json_array(parsed)
    let rows = self.call_d1_mock(binding, sql, params)
    @runtime.json_to_js_val(Json::array(rows))
  }
  let sql_cb = fn(query : String, params_json : String) {
    let parsed = @runtime.parse_json(params_json) catch { _ => Json::null() }
    let params = env_json_array(parsed)
    match self.call_sql_mock(query, params) {
      Some(rows) => @runtime.json_to_js_val(Json::array(rows))
      None => @runtime.json_to_js_val(Json::null())
    }
  }
  let fetch_cb = fn(
    url : String,
    http_method : String,
    headers_json : String,
    body : Bytes,
  ) {
    let parsed_headers = @runtime.parse_json(headers_json) catch {
      _ => Json::null()
    }
    let headers = env_json_pairs(parsed_headers)
    let (status, resp_headers, resp_body) = self.call_fetch_mock(
      url,
      http_method,
      headers,
      body,
    )
    js_make_fetch_result(
      status,
      js_pairs_json_string(resp_headers),
      resp_body,
    )
  }
  js_build_test_env(self.to_js_spec_json(), d1_cb, sql_cb, fetch_cb)
}

///|
/// Run async Worker code against this in-memory TestEnv on the JS target.
/// Uses a synchronous Promise shim so all mocked host ops resolve inline, and
/// FAILS LOUDLY if a native unresolved Promise suspends the task (a false-pass
/// hazard). Globals are always restored via a JS-side `try/finally`.
pub fn TestEnv::run(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  if js_async_depth.val > 0 {
    raise @runtime.HostError(
      "TestEnv::run cannot start while a TestEnv::run_async scope is active",
    )
  }
  js_scope_depth.val += 1
  defer {
    js_scope_depth.val -= 1
    if js_scope_depth.val == 0 {
      js_delete_test_helpers()
    }
  }
  js_define_test_helpers()
  let js_env = self.build_js_env()
  let env = @runtime.Env::from_js(js_env)
  let ctx_js = js_make_test_ctx()
  let ctx = @runtime.ExecutionContext::from_js(ctx_js)
  let completed : Ref[Bool] = { val: false }
  let err_msg : Ref[String?] = { val: None }
  js_run_sync_scope(js_env, fn() {
    @runtime.run_async_for_test(async fn() noraise {
      try {
        work(env, ctx)
        completed.val = true
      } catch {
        err => err_msg.val = Some("\{err}")
      }
    })
  }, fn(msg) {
    err_msg.val = Some(msg)
  })
  let extracted = js_extract_env_state(js_env)
  self.load_js_state_json(extracted)
  let pending = js_pending_unresolved(ctx_js)
  match err_msg.val {
    Some(msg) => raise @runtime.HostError(msg)
    None => ()
  }
  if !completed.val || pending > 0 {
    raise @runtime.HostError(
      "TestEnv::run detected unresolved async work (a native Promise or ctx.wait_until suspended the task). Use TestEnv::run_async for genuinely async test blocks.",
    )
  }
}

///|
/// Run async Worker code with a genuinely awaited async block on the JS
/// target (no `globalThis.Promise` replacement). `work` is awaited for real,
/// any `ctx.wait_until` promises are drained (including nested ones), state is
/// extracted on BOTH success and error paths, and globals are restored in a
/// `finally` (via `defer`). Concurrent `run_async` scopes serialize on a JS
/// lock so they never clobber each other's `fetch` / `caches` globals.
pub async fn TestEnv::run_async(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let release = @runtime.await_js(js_acquire_scope())
  defer js_release_scope(release)
  js_scope_depth.val += 1
  js_async_depth.val += 1
  defer {
    js_async_depth.val -= 1
    js_scope_depth.val -= 1
    if js_scope_depth.val == 0 {
      js_delete_test_helpers()
    }
  }
  js_define_test_helpers()
  let js_env = self.build_js_env()
  let env = @runtime.Env::from_js(js_env)
  let ctx_js = js_make_test_ctx()
  let ctx = @runtime.ExecutionContext::from_js(ctx_js)
  let prev = js_begin_scope(js_env, false)
  defer {
    let extracted = js_extract_env_state(js_env)
    self.load_js_state_json(extracted)
    js_end_scope(prev)
  }
  let work_err : Ref[Error?] = { val: None }
  work(env, ctx) catch {
    e => work_err.val = Some(e)
  }
  let _ = @runtime.await_js(js_drain_wait_until(ctx_js))
  match work_err.val {
    Some(e) => raise e
    None => ()
  }
}

///|
/// Construct a real `@bindings.DurableObjectContext` for this TestEnv on the
/// JS target, backed by the mock DO storage created from `env`. The returned
/// context must be used inside a surrounding `run` / `run_async` scope so its
/// storage ops hit the installed mock host.
pub fn TestEnv::do_context(
  self : TestEnv,
  env : @runtime.Env,
  do_id : String,
  class_name~ : String = "TestDO",
  do_name~ : String? = None,
) -> @bindings.DurableObjectContext {
  let _ = self
  let do_name_js = match do_name {
    Some(n) => @runtime.json_to_js_val(Json::string(n))
    None => @runtime.js_undefined()
  }
  let state = js_make_do_state(env.raw_js(), do_id, do_name_js)
  @bindings.DurableObjectContext::from_js_state(class_name, state)
}

///|
/// Dispatch a single HTTP request through a Worker handler using this TestEnv.
pub fn TestEnv::dispatch_request(
  self : TestEnv,
  handler : async (
    @http.Request,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> @http.Response raise Error,
  req : @http.Request,
) -> @http.Response raise Error {
  let response : Ref[@http.Response?] = { val: None }
  self.run(async fn(env, ctx) {
    let resp = handler(req, env, ctx)
    response.val = Some(resp)
  })
  match response.val {
    Some(resp) => resp
    None =>
      raise @runtime.HostError("TestEnv handler did not return a response")
  }
}
