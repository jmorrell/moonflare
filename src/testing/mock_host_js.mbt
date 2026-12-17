///|
extern "js" fn js_build_test_env(
  spec_json : String,
  d1_cb : (String, String, String) -> @runtime.JsAny,
  fetch_cb : (String, String, String, Bytes) -> @runtime.JsAny,
) -> @runtime.JsAny =
  #| (specJson, d1Cb, fetchCb) => {
  #|   const spec = JSON.parse(specJson);
  #|   const encoder = new TextEncoder();
  #|   const decoder = new TextDecoder();
  #|   const toBytes = (input) => {
  #|     if (input instanceof Uint8Array) return input.slice();
  #|     if (input instanceof ArrayBuffer) return new Uint8Array(input).slice();
  #|     if (typeof input === "string") return encoder.encode(input);
  #|     return new Uint8Array(input || []);
  #|   };
  #|   const resolved = (value) => ({
  #|     then(onOk, _onErr) {
  #|       return resolved(onOk ? onOk(value) : value);
  #|     },
  #|   });
  #|   const syncThen = (value) => ({
  #|     then(onOk, _onErr) {
  #|       return resolved(onOk ? onOk(value) : value);
  #|     },
  #|   });
  #|   const state = { kv: new Map(), r2: new Map(), queues: new Map() };
  #|   const env = {};
  #|   for (const [key, value] of Object.entries(spec.vars || {})) {
  #|     env[key] = value;
  #|   }
  #|   const makeKv = (binding, map) => ({
  #|     get(key, type) {
  #|       if (!map.has(key)) return null;
  #|       const bytes = map.get(key);
  #|       if (type === "json") return JSON.parse(decoder.decode(bytes));
  #|       if (type === "arrayBuffer") {
  #|         return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|       }
  #|       return decoder.decode(bytes);
  #|     },
  #|     put(key, value) {
  #|       map.set(key, toBytes(value));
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
  #|       const names = Array.from(map.keys())
  #|         .filter((k) => k.startsWith(prefix))
  #|         .sort()
  #|         .slice(0, limit);
  #|       return {
  #|         keys: names.map((name) => ({
  #|           name,
  #|           expiration: undefined,
  #|           metadata: undefined,
  #|         })),
  #|         list_complete: true,
  #|         cursor: undefined,
  #|       };
  #|     },
  #|   });
  #|   for (const [binding, entries] of Object.entries(spec.kv || {})) {
  #|     const map = new Map();
  #|     for (const [key, raw] of Object.entries(entries)) {
  #|       map.set(key, toBytes(raw));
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
  #|           body: toBytes(body),
  #|           httpMetadata: Object.assign({}, options.httpMetadata || {}),
  #|           customMetadata: Object.assign({}, options.customMetadata || {}),
  #|         };
  #|         map.set(key, entry);
  #|         return headOf(key, entry);
  #|       },
  #|       get(key) {
  #|         const entry = map.get(key);
  #|         if (!entry) return null;
  #|         const head = headOf(key, entry);
  #|         const bytes = entry.body;
  #|         return Object.assign({}, head, {
  #|           arrayBuffer() {
  #|             return syncThen(
  #|               bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
  #|             );
  #|           },
  #|           text() {
  #|             return syncThen(decoder.decode(bytes));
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
  #|         const objects = [];
  #|         const delimitedPrefixes = [];
  #|         const names = Array.from(map.keys())
  #|           .filter((k) => k.startsWith(prefix))
  #|           .sort();
  #|         for (const key of names) {
  #|           if (objects.length >= limit) break;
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
  #|           truncated: false,
  #|           cursor: undefined,
  #|           delimitedPrefixes,
  #|         };
  #|       },
  #|     };
  #|   };
  #|   for (const [binding, entries] of Object.entries(spec.r2 || {})) {
  #|     const map = new Map();
  #|     for (const [key, raw] of Object.entries(entries)) {
  #|       map.set(key, {
  #|         body: toBytes(raw.body || []),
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
  #|           !Array.isArray(row) &&
  #|           Object.prototype.hasOwnProperty.call(row, String(column))
  #|         ) {
  #|           return row[String(column)];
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
  #|   Object.defineProperty(env, "__mf_test_state", {
  #|     value: state,
  #|     enumerable: false,
  #|   });
  #|   env.__mf_fetch_cb = fetchCb;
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
  #|   return JSON.stringify({ kv, r2, queues });
  #| }

///|
extern "js" fn js_make_test_ctx() -> @runtime.JsAny =
  #| () => {
  #|   const pending = [];
  #|   return {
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
extern "js" fn js_install_fetch_mock(
  fetch_cb : (String, String, String, Bytes) -> @runtime.JsAny,
) -> @runtime.JsAny =
  #| (fetchCb) => {
  #|   const prev = globalThis.fetch;
  #|   const decoder = new TextDecoder();
  #|   const resolved = (value) => ({
  #|     then(onOk, _onErr) {
  #|       return resolved(onOk ? onOk(value) : value);
  #|     },
  #|   });
  #|   const syncThen = (value) => ({
  #|     then(onOk, _onErr) {
  #|       return resolved(onOk ? onOk(value) : value);
  #|     },
  #|   });
  #|   globalThis.fetch = (url, init) => {
  #|     const options = init || {};
  #|     const method = String(options.method || "GET").toUpperCase();
  #|     let headersArr = [];
  #|     if (options.headers) {
  #|       if (Array.isArray(options.headers)) {
  #|         headersArr = options.headers.map((pair) => [String(pair[0]), String(pair[1])]);
  #|       } else if (typeof options.headers.forEach === "function") {
  #|         options.headers.forEach((v, k) => headersArr.push([String(k), String(v)]));
  #|       } else if (typeof options.headers === "object") {
  #|         for (const [k, v] of Object.entries(options.headers)) {
  #|           headersArr.push([String(k), String(v)]);
  #|         }
  #|       }
  #|     }
  #|     const body =
  #|       options.body instanceof Uint8Array
  #|         ? options.body
  #|         : options.body
  #|           ? new Uint8Array(options.body)
  #|           : new Uint8Array(0);
  #|     const res = fetchCb(String(url), method, JSON.stringify(headersArr), body);
  #|     const responseHeaders = Array.isArray(res && res.headers) ? res.headers : [];
  #|     const bytes =
  #|       res && res.body instanceof Uint8Array ? res.body : new Uint8Array(0);
  #|     const ab = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|     const headersObj = {
  #|       _pairs: responseHeaders,
  #|       forEach(cb) {
  #|         for (const [k, v] of responseHeaders) cb(String(v), String(k));
  #|       },
  #|       get(name) {
  #|         const lower = String(name).toLowerCase();
  #|         for (const [k, v] of responseHeaders) {
  #|           if (String(k).toLowerCase() === lower) return String(v);
  #|         }
  #|         return null;
  #|       },
  #|     };
  #|     return {
  #|       status: res ? res.status | 0 : 404,
  #|       headers: headersObj,
  #|       arrayBuffer() {
  #|         return syncThen(ab);
  #|       },
  #|       text() {
  #|         return syncThen(decoder.decode(bytes));
  #|       },
  #|     };
  #|   };
  #|   return prev;
  #| }

///|
extern "js" fn js_restore_fetch(prev : @runtime.JsAny) -> Unit =
  #| (prev) => {
  #|   globalThis.fetch = prev;
  #| }

///|
extern "js" fn js_install_sync_promise() -> @runtime.JsAny =
  #| () => {
  #|   const prev = globalThis.Promise;
  #|   function SyncPromise(executor) {
  #|     this._settled = false;
  #|     this._ok = false;
  #|     this._val = undefined;
  #|     this._cbs = [];
  #|     const self = this;
  #|     const resolve = (value) => {
  #|       if (self._settled) return;
  #|       self._settled = true;
  #|       self._ok = true;
  #|       self._val = value;
  #|       const cbs = self._cbs;
  #|       self._cbs = [];
  #|       for (const cb of cbs) cb(value);
  #|     };
  #|     const reject = (err) => {
  #|       if (self._settled) return;
  #|       self._settled = true;
  #|       self._ok = false;
  #|       self._val = err;
  #|       self._cbs = [];
  #|     };
  #|     try {
  #|       executor(resolve, (msg) => reject(new Error(String(msg))));
  #|     } catch (err) {
  #|       reject(err);
  #|     }
  #|   }
  #|   SyncPromise.prototype.then = function (onOk, onErr) {
  #|     if (this._settled) {
  #|       if (this._ok) return onOk ? onOk(this._val) : this._val;
  #|       return onErr ? onErr(this._val) : this._val;
  #|     }
  #|     const self = this;
  #|     this._cbs.push((value) => {
  #|       if (self._ok) {
  #|         if (onOk) onOk(value);
  #|       } else if (onErr) {
  #|         onErr(self._val);
  #|       }
  #|     });
  #|     return this;
  #|   };
  #|   SyncPromise.resolve = function (value) {
  #|     if (value && typeof value.then === "function") return value;
  #|     return {
  #|       then(onOk) {
  #|         return onOk ? onOk(value) : value;
  #|       },
  #|     };
  #|   };
  #|   SyncPromise.reject = function (err) {
  #|     return {
  #|       then(_onOk, onErr) {
  #|         return onErr ? onErr(err) : err;
  #|       },
  #|     };
  #|   };
  #|   SyncPromise.all = function (values) {
  #|     return {
  #|       then(onOk) {
  #|         return onOk ? onOk(values) : values;
  #|       },
  #|     };
  #|   };
  #|   globalThis.Promise = SyncPromise;
  #|   return prev;
  #| }

///|
extern "js" fn js_restore_promise(prev : @runtime.JsAny) -> Unit =
  #| (prev) => {
  #|   globalThis.Promise = prev;
  #| }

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
  @runtime.stringify_json(Json::object(root))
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
}

///|
fn js_pairs_json_string(pairs : Array[(String, String)]) -> String {
  @runtime.stringify_json(env_pairs_json(pairs))
}

///|
/// Run async Worker code against this in-memory TestEnv on the JS target.
pub fn TestEnv::run(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let d1_cb = fn(binding : String, sql : String, params_json : String) {
    let parsed = @runtime.parse_json(params_json) catch { _ => Json::null() }
    let params = env_json_array(parsed)
    let rows = self.call_d1_mock(binding, sql, params)
    @runtime.json_to_js_val(Json::array(rows))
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
  let js_env = js_build_test_env(self.to_js_spec_json(), d1_cb, fetch_cb)
  let env = @runtime.Env::from_js(js_env)
  let ctx = @runtime.ExecutionContext::from_js(js_make_test_ctx())
  let prev_promise = js_install_sync_promise()
  let prev_fetch = js_install_fetch_mock(fetch_cb)
  let err_msg : Ref[String?] = { val: None }
  @runtime.run_async_for_test(async fn() noraise {
    try {
      work(env, ctx)
    } catch {
      err => err_msg.val = Some("\{err}")
    }
  })
  let extracted = js_extract_env_state(js_env)
  self.load_js_state_json(extracted)
  js_restore_fetch(prev_fetch)
  js_restore_promise(prev_promise)
  match err_msg.val {
    Some(msg) => raise @runtime.HostError(msg)
    None => ()
  }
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
