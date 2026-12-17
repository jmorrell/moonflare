///|
/// Captures native Promise, microtask, and macrotask timer functions eagerly at
/// module load (preferring `node:timers` when available) so user tests that
/// stub `globalThis.setImmediate`, `setTimeout`, or `queueMicrotask` before or
/// during a `TestEnv` scope can never poison or deadlock internal scheduling.
extern "js" fn js_capture_native_timers() -> @runtime.JsAny =
  #| () => {
  #|   const NativePromise = globalThis.Promise;
  #|   const NativePromiseThen = NativePromise.prototype.then;
  #|   const NativeQueueMicrotask = typeof globalThis.queueMicrotask === "function"
  #|     ? globalThis.queueMicrotask
  #|     : null;
  #|   let timersMod = null;
  #|   try {
  #|     if (typeof process !== "undefined" && typeof process.getBuiltinModule === "function") {
  #|       timersMod = process.getBuiltinModule("node:timers");
  #|     }
  #|   } catch (_) {
  #|     timersMod = null;
  #|   }
  #|   const NativeSetImmediate = (timersMod && typeof timersMod.setImmediate === "function")
  #|     ? timersMod.setImmediate
  #|     : (typeof setImmediate === "function" ? setImmediate : null);
  #|   const NativeSetTimeout = (timersMod && typeof timersMod.setTimeout === "function")
  #|     ? timersMod.setTimeout
  #|     : (typeof setTimeout === "function" ? setTimeout : null);
  #|   return {
  #|     NativePromise,
  #|     NativePromiseThen,
  #|     NativeQueueMicrotask,
  #|     NativeSetImmediate,
  #|     NativeSetTimeout,
  #|   };
  #| }

///|
let js_native_timers : @runtime.JsAny = js_capture_native_timers()

///|
/// Creates the module-private JS helpers, scope mutex, and `AsyncLocalStorage`
/// reentrancy tracker without touching `globalThis.__mf_test` or
/// `globalThis.__mf_test_scope_lock`.
extern "js" fn js_create_test_helpers_with(
  timers : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (timers) => {
  #|   const NativePromise = timers.NativePromise;
  #|   const NativePromiseThen = timers.NativePromiseThen;
  #|   const NativeQueueMicrotask = timers.NativeQueueMicrotask;
  #|   const NativeSetImmediate = timers.NativeSetImmediate;
  #|   const NativeSetTimeout = timers.NativeSetTimeout;
  #|   let als = null;
  #|   try {
  #|     if (typeof process !== "undefined" && typeof process.getBuiltinModule === "function") {
  #|       const ah = process.getBuiltinModule("node:async_hooks");
  #|       if (ah && typeof ah.AsyncLocalStorage === "function") {
  #|         als = new ah.AsyncLocalStorage();
  #|       }
  #|     }
  #|   } catch (_) {
  #|     als = null;
  #|   }
  #|   const H = {
  #|     NativePromise,
  #|     NativePromiseThen,
  #|     NativeQueueMicrotask,
  #|     NativeSetImmediate,
  #|     NativeSetTimeout,
  #|     als,
  #|     syncDepth: 0,
  #|     asyncDepth: 0,
  #|     nextScopeId: 0,
  #|     _lockTail: NativePromise.resolve(),
  #|     _guardHandlers: new Map(),
  #|     _guardInstalled: false,
  #|     _scopedThenTokens: new Map(),
  #|     _scopedThenSaved: null,
  #|     _scopedQmTokens: new Set(),
  #|     _scopedQmSaved: null,
  #|   };
  #|   H._hasProcess = () => typeof process !== "undefined" && typeof process.on === "function";
  #|   H._removeProcessListener = (ev, fn) => {
  #|     if (!H._hasProcess()) return;
  #|     if (typeof process.off === "function") process.off(ev, fn);
  #|     else if (typeof process.removeListener === "function") process.removeListener(ev, fn);
  #|   };
  #|   H._onUnhandled = (reason) => {
  #|     const store = H.als ? H.als.getStore() : null;
  #|     if (store != null && H._guardHandlers.has(store)) {
  #|       const entry = H._guardHandlers.get(store);
  #|       if (entry && typeof entry.onError === "function") {
  #|         entry.onError(reason);
  #|       }
  #|       return;
  #|     }
  #|     if (
  #|       H._hasProcess() &&
  #|       typeof process.listenerCount === "function" &&
  #|       process.listenerCount("unhandledRejection") === 1
  #|     ) {
  #|       H._scheduleRefMacrotask(() => { throw reason; });
  #|     }
  #|   };
  #|   H._onUncaught = (err, _origin) => {
  #|     const store = H.als ? H.als.getStore() : null;
  #|     if (store != null && H._guardHandlers.has(store)) {
  #|       const entry = H._guardHandlers.get(store);
  #|       if (entry && typeof entry.onError === "function") {
  #|         entry.onError(err);
  #|       }
  #|       return;
  #|     }
  #|     if (
  #|       H._hasProcess() &&
  #|       typeof process.listenerCount === "function" &&
  #|       process.listenerCount("uncaughtException") === 1
  #|     ) {
  #|       H._removeProcessListener("uncaughtException", H._onUncaught);
  #|       H._removeProcessListener("unhandledRejection", H._onUnhandled);
  #|       H._guardInstalled = false;
  #|       H._scheduleRefMacrotask(() => { throw err; });
  #|     }
  #|   };
  #|   H._ensureGuardInstalled = () => {
  #|     if (!H._guardInstalled && H._hasProcess() && H.als) {
  #|       process.on("unhandledRejection", H._onUnhandled);
  #|       try {
  #|         process.on("uncaughtException", H._onUncaught);
  #|       } catch (err) {
  #|         try { H._removeProcessListener("unhandledRejection", H._onUnhandled); } catch (_) {}
  #|         throw err;
  #|       }
  #|       H._guardInstalled = true;
  #|     }
  #|   };
  #|   H._unregisterGuard = (alsToken, entry) => {
  #|     if (H._guardHandlers.get(alsToken) === entry) {
  #|       H._guardHandlers.delete(alsToken);
  #|     }
  #|     if (H._guardHandlers.size === 0 && H._guardInstalled) {
  #|       H._guardInstalled = false;
  #|       try { H._removeProcessListener("uncaughtException", H._onUncaught); } catch (_) {}
  #|       try { H._removeProcessListener("unhandledRejection", H._onUnhandled); } catch (_) {}
  #|     }
  #|   };
  #|   H._scheduleDeferred = (fn) => {
  #|     if (H.NativeSetImmediate) {
  #|       const t = H.NativeSetImmediate.call(globalThis, fn);
  #|       if (t && typeof t.unref === "function") t.unref();
  #|     } else if (H.NativeSetTimeout) {
  #|       const t = H.NativeSetTimeout.call(globalThis, fn, 0);
  #|       if (t && typeof t.unref === "function") t.unref();
  #|     } else if (H.NativeQueueMicrotask) {
  #|       H.NativeQueueMicrotask.call(globalThis, fn);
  #|     } else {
  #|       H.NativePromiseThen.call(H.NativePromise.resolve(), fn);
  #|     }
  #|   };
  #|   H._scheduleRefMacrotask = (fn) => {
  #|     if (H.NativeSetImmediate) {
  #|       H.NativeSetImmediate.call(globalThis, fn);
  #|     } else if (H.NativeSetTimeout) {
  #|       H.NativeSetTimeout.call(globalThis, fn, 0);
  #|     } else if (H.NativeQueueMicrotask) {
  #|       H.NativeQueueMicrotask.call(globalThis, fn);
  #|     } else {
  #|       H.NativePromiseThen.call(H.NativePromise.resolve(), fn);
  #|     }
  #|   };
  #|   H._registerScopedQm = (alsToken) => {
  #|     // Wrap globalThis.queueMicrotask while a guarded scope is active so throws
  #|     // inside queued microtasks are captured directly inside the originating
  #|     // AsyncLocalStorage context (Node 22 drops ALS before emitting
  #|     // uncaughtException for queueMicrotask throws).
  #|     if (
  #|       !H.als ||
  #|       (!H.NativeQueueMicrotask && typeof globalThis.queueMicrotask !== "function") ||
  #|       alsToken == null
  #|     ) {
  #|       return false;
  #|     }
  #|     if (H._scopedQmSaved === null) {
  #|       const origDesc = Object.getOwnPropertyDescriptor(globalThis, "queueMicrotask");
  #|       const prevQm = typeof globalThis.queueMicrotask === "function"
  #|         ? globalThis.queueMicrotask
  #|         : H.NativeQueueMicrotask;
  #|       const scopedQm = function (fn) {
  #|         const tok = H.als ? H.als.getStore() : null;
  #|         const entry = tok != null ? H._guardHandlers.get(tok) : null;
  #|         if (!entry || typeof fn !== "function") {
  #|           return Reflect.apply(prevQm, globalThis, arguments);
  #|         }
  #|         return prevQm.call(globalThis, () => {
  #|           try {
  #|             fn();
  #|           } catch (err) {
  #|             entry.onError(err);
  #|           }
  #|         });
  #|       };
  #|       scopedQm.__mf_scoped_qm = true;
  #|       Object.defineProperty(globalThis, "queueMicrotask", {
  #|         value: scopedQm,
  #|         writable: true,
  #|         enumerable: origDesc ? origDesc.enumerable : true,
  #|         configurable: true,
  #|       });
  #|       H._scopedQmSaved = { existed: origDesc !== undefined, desc: origDesc };
  #|     }
  #|     H._scopedQmTokens.add(alsToken);
  #|     return true;
  #|   };
  #|   H._unregisterScopedQm = (alsToken) => {
  #|     if (alsToken != null) H._scopedQmTokens.delete(alsToken);
  #|     if (H._scopedQmTokens.size === 0 && H._scopedQmSaved !== null) {
  #|       const saved = H._scopedQmSaved;
  #|       H._scopedQmSaved = null;
  #|       if (saved.existed) {
  #|         Object.defineProperty(globalThis, "queueMicrotask", saved.desc);
  #|       } else {
  #|         delete globalThis.queueMicrotask;
  #|       }
  #|     }
  #|   };
  #|   H._registerScopedThen = (alsToken, scopeToken) => {
  #|     // Only intercept `Promise.prototype.then` when AsyncLocalStorage is
  #|     // available so unrelated promises outside the active scope are never
  #|     // affected or cancelled.
  #|     if (!H.als || alsToken == null) return false;
  #|     if (H._scopedThenSaved === null) {
  #|       const origDesc = Object.getOwnPropertyDescriptor(H.NativePromise.prototype, "then");
  #|       const origThen = H.NativePromiseThen;
  #|       const scopedThen = function (onFulfilled, onRejected) {
  #|         const tok = H.als ? H.als.getStore() : null;
  #|         const scope = tok != null ? H._scopedThenTokens.get(tok) : null;
  #|         if (!scope) {
  #|           return origThen.call(this, onFulfilled, onRejected);
  #|         }
  #|         const wrappedOnFulfilled = typeof onFulfilled === "function"
  #|           ? function (v) {
  #|               if (scope.cancelled) return undefined;
  #|               return onFulfilled.call(this, v);
  #|             }
  #|           : onFulfilled;
  #|         const wrappedOnRejected = typeof onRejected === "function"
  #|           ? function (e) {
  #|               if (scope.cancelled) return undefined;
  #|               return onRejected.call(this, e);
  #|             }
  #|           : (e) => {
  #|               if (scope.cancelled) return undefined;
  #|               throw e;
  #|             };
  #|         return origThen.call(this, wrappedOnFulfilled, wrappedOnRejected);
  #|       };
  #|       scopedThen.__mf_scoped_then = true;
  #|       // Install atomically BEFORE recording saved state or registering token
  #|       // so a non-configurable `Promise.prototype.then` never leaves stale
  #|       // state behind for subsequent scopes.
  #|       Object.defineProperty(H.NativePromise.prototype, "then", {
  #|         value: scopedThen,
  #|         writable: true,
  #|         enumerable: false,
  #|         configurable: true,
  #|       });
  #|       H._scopedThenSaved = { existed: origDesc !== undefined, desc: origDesc };
  #|     }
  #|     H._scopedThenTokens.set(alsToken, scopeToken);
  #|     return true;
  #|   };
  #|   H._unregisterScopedThen = (alsToken) => {
  #|     if (alsToken != null) H._scopedThenTokens.delete(alsToken);
  #|     if (H._scopedThenTokens.size === 0 && H._scopedThenSaved !== null) {
  #|       const saved = H._scopedThenSaved;
  #|       H._scopedThenSaved = null;
  #|       if (saved.existed) {
  #|         Object.defineProperty(H.NativePromise.prototype, "then", saved.desc);
  #|       } else {
  #|         delete H.NativePromise.prototype.then;
  #|       }
  #|     }
  #|   };
  #|   H.acquireLock = () => {
  #|     const prev = H._lockTail;
  #|     let releaseFn;
  #|     H._lockTail = new NativePromise((r) => { releaseFn = r; });
  #|     let released = false;
  #|     return H.NativePromiseThen.call(prev, () => () => {
  #|       if (released) return;
  #|       released = true;
  #|       releaseFn();
  #|     });
  #|   };
  #|   H.checkCanStartAsync = () => {
  #|     if (H.syncDepth > 0) {
  #|       return "TestEnv::run_async cannot start while a TestEnv::run scope is active";
  #|     }
  #|     if (H.als) {
  #|       if (H.als.getStore() != null) {
  #|         return "TestEnv::run_async cannot be nested inside an active TestEnv scope";
  #|       }
  #|     } else if (H.asyncDepth > 0) {
  #|       return "TestEnv: nested or concurrent run_async is not supported without AsyncLocalStorage";
  #|     }
  #|     return "";
  #|   };
  #|   H.checkScope = (scopeToken, alsToken) => {
  #|     if (
  #|       (scopeToken && scopeToken.cancelled) ||
  #|       (H.als && alsToken != null && H.als.getStore() !== alsToken)
  #|     ) {
  #|       return H.NativePromise.reject(
  #|         new Error("TestEnv: abandoned continuation from an exited TestEnv scope"),
  #|       );
  #|     }
  #|     return null;
  #|   };
  #|   H.assertScopeSync = (scopeToken, alsToken) => {
  #|     if (
  #|       (scopeToken && scopeToken.cancelled) ||
  #|       (H.als && alsToken != null && H.als.getStore() !== alsToken)
  #|     ) {
  #|       throw new Error("TestEnv: abandoned continuation from an exited TestEnv scope");
  #|     }
  #|   };
  #|   H.checkCanStartSync = () => {
  #|     const store = H.als ? H.als.getStore() : null;
  #|     if (H.asyncDepth > 0 || (store != null && store.kind === "async")) {
  #|       return "TestEnv::run cannot start while a TestEnv::run_async scope is active";
  #|     }
  #|     return "";
  #|   };
  #|   H.saveGlobal = (name) => (Object.prototype.hasOwnProperty.call(globalThis, name)
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, name) }
  #|     : { had: false, desc: null });
  #|   H.defineMockGlobal = (name, value, saved) => {
  #|     if (saved && saved.had && saved.desc && !saved.desc.configurable) {
  #|       if (saved.desc.writable) {
  #|         Object.defineProperty(globalThis, name, { value });
  #|         return;
  #|       }
  #|       throw new TypeError("Cannot mock non-configurable global '" + name + "'");
  #|     }
  #|     Object.defineProperty(globalThis, name, {
  #|       value,
  #|       configurable: true,
  #|       writable: true,
  #|       enumerable: saved && saved.had && saved.desc ? Boolean(saved.desc.enumerable) : true,
  #|     });
  #|   };
  #|   H.restoreGlobal = (name, saved) => {
  #|     if (saved && saved.had) {
  #|       if (saved.desc && !saved.desc.configurable) {
  #|         if (saved.desc.writable) {
  #|           Object.defineProperty(globalThis, name, { value: saved.desc.value });
  #|         }
  #|         return;
  #|       }
  #|       Object.defineProperty(globalThis, name, saved.desc);
  #|     } else if (Object.prototype.hasOwnProperty.call(globalThis, name)) {
  #|       delete globalThis[name];
  #|     }
  #|   };
  #|   H.toBytes = (input) => {
  #|     if (input instanceof Uint8Array) return input.slice();
  #|     if (input instanceof ArrayBuffer) return new Uint8Array(input).slice();
  #|     if (ArrayBuffer.isView(input)) {
  #|       return new Uint8Array(input.buffer, input.byteOffset, input.byteLength).slice();
  #|     }
  #|     if (typeof input === "string") return new TextEncoder().encode(input);
  #|     if (input == null) return new Uint8Array(0);
  #|     return new Uint8Array(input);
  #|   };
  #|   H.r2Etag = (bytes) => {
  #|     let h = 0x811c9dc5 >>> 0;
  #|     for (let i = 0; i < bytes.byteLength; i++) {
  #|       h ^= bytes[i];
  #|       h = Math.imul(h, 0x01000193) >>> 0;
  #|     }
  #|     return "etag-" + bytes.byteLength + "-" + h.toString(16).padStart(8, "0");
  #|   };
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
  #|   H.makeFetchMock = (fetchCb, scopeToken, alsToken) => {
  #|     const decoder = new TextDecoder();
  #|     const fn = (url, init) => {
  #|       const scopeRej = H.checkScope(scopeToken, alsToken);
  #|       if (scopeRej) return scopeRej;
  #|       try {
  #|         const options = init || {};
  #|         const method = String(options.method || "GET").toUpperCase();
  #|         let headersArr = [];
  #|         if (options.headers) {
  #|           if (Array.isArray(options.headers)) {
  #|             headersArr = options.headers.map((pair) => [String(pair[0]), String(pair[1])]);
  #|           } else if (typeof options.headers.forEach === "function") {
  #|             options.headers.forEach((v, k) => headersArr.push([String(k), String(v)]));
  #|           } else if (typeof options.headers === "object") {
  #|             for (const [k, v] of Object.entries(options.headers)) {
  #|               headersArr.push([String(k), String(v)]);
  #|             }
  #|           }
  #|         }
  #|         const body = method === "GET" || method === "HEAD"
  #|           ? new Uint8Array(0)
  #|           : H.toBytes(options.body);
  #|         const res = fetchCb(String(url), method, JSON.stringify(headersArr), body);
  #|         const responseHeaders = Array.isArray(res && res.headers) ? res.headers : [];
  #|         const bytes = res && res.body instanceof Uint8Array ? res.body : new Uint8Array(0);
  #|         const ab = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|         const headersObj = H.makeHeadersObj(responseHeaders);
  #|         return Promise.resolve({
  #|           status: res ? res.status | 0 : 404,
  #|           headers: headersObj,
  #|           arrayBuffer() {
  #|             const c = H.checkScope(scopeToken, alsToken);
  #|             if (c) return c;
  #|             return Promise.resolve(ab.slice(0));
  #|           },
  #|           text() {
  #|             const c = H.checkScope(scopeToken, alsToken);
  #|             if (c) return c;
  #|             return Promise.resolve(decoder.decode(bytes));
  #|           },
  #|         });
  #|       } catch (e) {
  #|         return Promise.reject(e);
  #|       }
  #|     };
  #|     fn.__mf_mock = true;
  #|     return fn;
  #|   };
  #|   H.makeCachesMock = (state, scopeToken, alsToken) => {
  #|     const defaultName = "__default__";
  #|     const checkCancelled = () => H.checkScope(scopeToken, alsToken);
  #|     const getMap = (name) => {
  #|       const n = name == null ? defaultName : String(name);
  #|       if (!state.cache.has(n)) state.cache.set(n, new Map());
  #|       return state.cache.get(n);
  #|     };
  #|     const makeCache = (map) => ({
  #|       match(url) {
  #|         const cancelled = checkCancelled();
  #|         if (cancelled) return cancelled;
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
  #|             const c = checkCancelled();
  #|             if (c) return c;
  #|             return Promise.resolve(ab.slice(0));
  #|           },
  #|         });
  #|       },
  #|       put(url, response) {
  #|         const cancelled = checkCancelled();
  #|         if (cancelled) return cancelled;
  #|         const status = response && response.status != null ? response.status | 0 : 200;
  #|         const headers = [];
  #|         if (response && response.headers && typeof response.headers.forEach === "function") {
  #|           response.headers.forEach((v, k) => headers.push([String(k), String(v)]));
  #|         }
  #|         const readBody = response && typeof response.arrayBuffer === "function"
  #|           ? response.arrayBuffer()
  #|           : Promise.resolve(new Uint8Array(0).buffer);
  #|         return readBody.then((buf) => {
  #|           H.assertScopeSync(scopeToken, alsToken);
  #|           map.set(String(url), {
  #|             status,
  #|             headers,
  #|             body: new Uint8Array(buf),
  #|           });
  #|           return undefined;
  #|         });
  #|       },
  #|       delete(url) {
  #|         const cancelled = checkCancelled();
  #|         if (cancelled) return cancelled;
  #|         return Promise.resolve(map.delete(String(url)));
  #|       },
  #|     });
  #|     const caches = {
  #|       default: makeCache(getMap(defaultName)),
  #|       open(name) {
  #|         const cancelled = checkCancelled();
  #|         if (cancelled) return cancelled;
  #|         return Promise.resolve(makeCache(getMap(name)));
  #|       },
  #|     };
  #|     caches.__mf_mock = true;
  #|     return caches;
  #|   };
  #|   H.makeSyncPromise = (scopeToken) => {
  #|     function SyncPromise(executor) {
  #|       this._settled = false;
  #|       this._ok = false;
  #|       this._val = undefined;
  #|       this._cbs = [];
  #|       const self = this;
  #|       let finished = false;
  #|       const settle = (ok, value) => {
  #|         if (self._settled) return;
  #|         self._settled = true;
  #|         self._ok = ok;
  #|         self._val = value;
  #|         const cbs = self._cbs;
  #|         self._cbs = [];
  #|         if (scopeToken && scopeToken.cancelled) return;
  #|         for (const cb of cbs) cb();
  #|       };
  #|       const doResolve = (value, seen) => {
  #|         if (value === self) {
  #|           settle(false, new TypeError("Chaining cycle detected for SyncPromise"));
  #|           return;
  #|         }
  #|         if (value != null && (typeof value === "object" || typeof value === "function")) {
  #|           let then;
  #|           try {
  #|             then = value.then;
  #|           } catch (e) {
  #|             settle(false, e);
  #|             return;
  #|           }
  #|           if (typeof then === "function") {
  #|             if (seen && seen.has(value)) {
  #|               settle(false, new TypeError("Chaining cycle detected for SyncPromise"));
  #|               return;
  #|             }
  #|             const nextSeen = seen ? new Set(seen) : new Set([self]);
  #|             nextSeen.add(value);
  #|             let called = false;
  #|             try {
  #|               then.call(
  #|                 value,
  #|                 (v) => {
  #|                   if (called) return;
  #|                   called = true;
  #|                   doResolve(v, nextSeen);
  #|                 },
  #|                 (e) => {
  #|                   if (called) return;
  #|                   called = true;
  #|                   settle(false, e);
  #|                 },
  #|               );
  #|             } catch (e) {
  #|               if (!called) {
  #|                 called = true;
  #|                 settle(false, e);
  #|               }
  #|             }
  #|             return;
  #|           }
  #|         }
  #|         settle(true, value);
  #|       };
  #|       const resolve = (value) => {
  #|         if (finished) return;
  #|         finished = true;
  #|         doResolve(value, null);
  #|       };
  #|       const reject = (err) => {
  #|         if (finished) return;
  #|         finished = true;
  #|         settle(false, err);
  #|       };
  #|       try {
  #|         executor(resolve, reject);
  #|       } catch (err) {
  #|         reject(err);
  #|       }
  #|     }
  #|     const adopt = (value) => (value instanceof SyncPromise
  #|       ? value
  #|       : new SyncPromise((resolve) => resolve(value)));
  #|     SyncPromise.prototype.then = function (onOk, onErr) {
  #|       if (scopeToken && scopeToken.cancelled) {
  #|         return new SyncPromise(() => {});
  #|       }
  #|       const self = this;
  #|       const run = () => {
  #|         if (scopeToken && scopeToken.cancelled) {
  #|           return new SyncPromise(() => {});
  #|         }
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
  #|           if (scopeToken && scopeToken.cancelled) return;
  #|           let next;
  #|           try {
  #|             next = run();
  #|           } catch (e) {
  #|             reject(e);
  #|             return;
  #|           }
  #|           resolve(next);
  #|         });
  #|       });
  #|     };
  #|     SyncPromise.prototype.catch = function (onErr) {
  #|       return this.then(undefined, onErr);
  #|     };
  #|     SyncPromise.prototype.finally = function (onFinally) {
  #|       if (typeof onFinally !== "function") {
  #|         return this.then(onFinally, onFinally);
  #|       }
  #|       return this.then(
  #|         (val) => adopt(onFinally()).then(() => val),
  #|         (err) => adopt(onFinally()).then(() => SyncPromise.reject(err)),
  #|       );
  #|     };
  #|     SyncPromise.resolve = function (value) {
  #|       return adopt(value);
  #|     };
  #|     SyncPromise.reject = function (err) {
  #|       return new SyncPromise((_resolve, reject) => reject(err));
  #|     };
  #|     const toIterableArray = (iterable) => {
  #|       const iterFn = iterable == null ? null : iterable[Symbol.iterator];
  #|       if (typeof iterFn !== "function") {
  #|         throw new TypeError("Argument is not iterable");
  #|       }
  #|       const it = Reflect.apply(iterFn, iterable, []);
  #|       if (it == null || (typeof it !== "object" && typeof it !== "function")) {
  #|         throw new TypeError("Iterator is not an object");
  #|       }
  #|       const nextFn = it.next;
  #|       if (typeof nextFn !== "function") {
  #|         throw new TypeError("Iterator next is not a function");
  #|       }
  #|       const items = [];
  #|       for (;;) {
  #|         const step = Reflect.apply(nextFn, it, []);
  #|         if (step == null || (typeof step !== "object" && typeof step !== "function")) {
  #|           throw new TypeError("Iterator result is not an object");
  #|         }
  #|         if (step.done) break;
  #|         items.push(step.value);
  #|       }
  #|       return items;
  #|     };
  #|     SyncPromise.all = function (iterable) {
  #|       return new SyncPromise((resolve, reject) => {
  #|         let arr;
  #|         try {
  #|           arr = toIterableArray(iterable);
  #|         } catch (e) {
  #|           reject(e);
  #|           return;
  #|         }
  #|         const out = new Array(arr.length);
  #|         let remaining = arr.length;
  #|         let failed = false;
  #|         if (remaining === 0) {
  #|           resolve(out);
  #|           return;
  #|         }
  #|         for (let i = 0; i < arr.length; i++) {
  #|           adopt(arr[i]).then(
  #|             (val) => {
  #|               if (failed) return;
  #|               out[i] = val;
  #|               remaining -= 1;
  #|               if (remaining === 0) resolve(out);
  #|             },
  #|             (err) => {
  #|               if (failed) return;
  #|               failed = true;
  #|               reject(err);
  #|             },
  #|           );
  #|         }
  #|       });
  #|     };
  #|     SyncPromise.allSettled = function (iterable) {
  #|       return new SyncPromise((resolve, reject) => {
  #|         let arr;
  #|         try {
  #|           arr = toIterableArray(iterable);
  #|         } catch (e) {
  #|           reject(e);
  #|           return;
  #|         }
  #|         const out = new Array(arr.length);
  #|         let remaining = arr.length;
  #|         if (remaining === 0) {
  #|           resolve(out);
  #|           return;
  #|         }
  #|         for (let i = 0; i < arr.length; i++) {
  #|           adopt(arr[i]).then(
  #|             (value) => {
  #|               out[i] = { status: "fulfilled", value };
  #|               remaining -= 1;
  #|               if (remaining === 0) resolve(out);
  #|             },
  #|             (reason) => {
  #|               out[i] = { status: "rejected", reason };
  #|               remaining -= 1;
  #|               if (remaining === 0) resolve(out);
  #|             },
  #|           );
  #|         }
  #|       });
  #|     };
  #|     SyncPromise.__mf_sync_mock = true;
  #|     return SyncPromise;
  #|   };
  #|   H.makeDoStorage = (doId, state, sqlCb, scopeToken, alsToken) => {
  #|     const unconfiguredMsg =
  #|       "No Durable Object storage '" + doId +
  #|       "' configured in TestEnv (register it via TestEnv::with_do_storage first)";
  #|     const checkAsync = () => {
  #|       const scopeRej = H.checkScope(scopeToken, alsToken);
  #|       if (scopeRej) return scopeRej;
  #|       if (!state.do_storage.has(doId)) {
  #|         return Promise.reject(new Error(unconfiguredMsg));
  #|       }
  #|       return null;
  #|     };
  #|     const checkSync = () => {
  #|       H.assertScopeSync(scopeToken, alsToken);
  #|       if (!state.do_storage.has(doId)) {
  #|         throw new Error(unconfiguredMsg);
  #|       }
  #|       return state.do_storage.get(doId);
  #|     };
  #|     return {
  #|       get(key) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         const m = state.do_storage.get(doId);
  #|         const k = String(key);
  #|         return Promise.resolve(m.has(k) ? m.get(k) : undefined);
  #|       },
  #|       put(key, value) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         state.do_storage.get(doId).set(String(key), value);
  #|         return Promise.resolve();
  #|       },
  #|       delete(key) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         return Promise.resolve(state.do_storage.get(doId).delete(String(key)));
  #|       },
  #|       list(opts) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         const options = opts || {};
  #|         const prefix = options.prefix || "";
  #|         const limit = options.limit != null ? Number(options.limit) : 1000;
  #|         if (limit < 0) {
  #|           return Promise.reject(new Error("Invalid DO storage list limit: " + limit));
  #|         }
  #|         const m = state.do_storage.get(doId);
  #|         const keys = Array.from(m.keys())
  #|           .filter((k) => k.startsWith(prefix))
  #|           .sort()
  #|           .slice(0, limit);
  #|         const out = new Map();
  #|         for (const k of keys) out.set(k, m.get(k));
  #|         return Promise.resolve(out);
  #|       },
  #|       deleteAll() {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         state.do_storage.get(doId).clear();
  #|         return Promise.resolve();
  #|       },
  #|       setAlarm(ms) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         state.do_alarms.set(doId, Number(ms));
  #|         return Promise.resolve();
  #|       },
  #|       getAlarm() {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         return Promise.resolve(
  #|           state.do_alarms.has(doId) ? state.do_alarms.get(doId) : null,
  #|         );
  #|       },
  #|       deleteAlarm() {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         state.do_alarms.delete(doId);
  #|         return Promise.resolve();
  #|       },
  #|       sql: {
  #|         exec(query, ...params) {
  #|           checkSync();
  #|           const rows = sqlCb(String(query), JSON.stringify(params));
  #|           if (rows == null) {
  #|             throw new Error(
  #|               "No SQL mock configured for query: " + query +
  #|               " (call TestEnv::with_sql_rows / with_sql_handler)",
  #|             );
  #|           }
  #|           const columnNames =
  #|             rows.length > 0 &&
  #|             rows[0] &&
  #|             typeof rows[0] === "object" &&
  #|             !Array.isArray(rows[0])
  #|               ? Object.keys(rows[0])
  #|               : [];
  #|           return {
  #|             toArray() {
  #|               return rows;
  #|             },
  #|             columnNames,
  #|             rowsRead: rows.length,
  #|             rowsWritten: 0,
  #|           };
  #|         },
  #|         get databaseSize() {
  #|           checkSync();
  #|           return 0;
  #|         },
  #|       },
  #|       kv: {
  #|         get(key) {
  #|           const m = checkSync();
  #|           const k = String(key);
  #|           return m.has(k) ? m.get(k) : undefined;
  #|         },
  #|         put(key, value) {
  #|           const m = checkSync();
  #|           m.set(String(key), value);
  #|         },
  #|         delete(key) {
  #|           const m = checkSync();
  #|           return m.delete(String(key));
  #|         },
  #|         list(opts) {
  #|           const m = checkSync();
  #|           const options = opts || {};
  #|           const prefix = options.prefix || "";
  #|           const limit = options.limit != null ? Number(options.limit) : 1000;
  #|           if (limit < 0) {
  #|             throw new Error("Invalid DO storage list limit: " + limit);
  #|           }
  #|           const keys = Array.from(m.keys())
  #|             .filter((k) => k.startsWith(prefix))
  #|             .sort()
  #|             .slice(0, limit);
  #|           return keys.map((k) => [k, m.get(k)]);
  #|         },
  #|       },
  #|       transactionSync(cb) {
  #|         const m = checkSync();
  #|         const snapshot = new Map(m);
  #|         try {
  #|           return cb();
  #|         } catch (err) {
  #|           m.clear();
  #|           for (const [k, v] of snapshot.entries()) m.set(k, v);
  #|           throw err;
  #|         }
  #|       },
  #|     };
  #|   };
  #|   H.makeTestCtx = (scopeToken, alsToken) => {
  #|     const pending = [];
  #|     const isStale = () => {
  #|       if (scopeToken && scopeToken.cancelled) return true;
  #|       if (H.als && alsToken != null && H.als.getStore() !== alsToken) return true;
  #|       return false;
  #|     };
  #|     return {
  #|       __pending: pending,
  #|       __mf_is_stale: isStale,
  #|       waitUntil(promise) {
  #|         if (isStale()) return undefined;
  #|         const entry = { done: false, ok: true, err: null, promise: null };
  #|         if (promise && typeof promise.then === "function") {
  #|           const onFulfilled = () => {
  #|             entry.done = true;
  #|             entry.ok = true;
  #|           };
  #|           const onRejected = (e) => {
  #|             entry.done = true;
  #|             entry.ok = false;
  #|             entry.err = e && e.message ? String(e.message) : String(e);
  #|           };
  #|           entry.promise = promise instanceof H.NativePromise
  #|             ? H.NativePromiseThen.call(promise, onFulfilled, onRejected)
  #|             : promise.then(onFulfilled, onRejected);
  #|         } else {
  #|           entry.done = true;
  #|           entry.ok = true;
  #|           entry.promise = H.NativePromise.resolve();
  #|         }
  #|         pending.push(entry);
  #|         return undefined;
  #|       },
  #|       passThroughOnException() {
  #|         if (isStale()) return undefined;
  #|         return undefined;
  #|       },
  #|     };
  #|   };
  #|   H.drainWaitUntil = async (ctx) => {
  #|     let firstErr = null;
  #|     while (ctx && Array.isArray(ctx.__pending) && ctx.__pending.length > 0) {
  #|       const batch = ctx.__pending.splice(0, ctx.__pending.length);
  #|       await H.NativePromise.all(batch.map((entry) => entry.promise));
  #|       for (const entry of batch) {
  #|         if (!entry.ok && firstErr == null) {
  #|           firstErr = entry.err || "wait_until task rejected";
  #|         }
  #|       }
  #|     }
  #|     if (firstErr != null) throw new Error(firstErr);
  #|   };
  #|   H.extractEnvState = (env) => {
  #|     const state = env.__mf_test_state;
  #|     const bytesOut = (bytes) => Array.from(bytes);
  #|     const kv = {};
  #|     for (const [binding, map] of state.kv) {
  #|       const store = {};
  #|       for (const [key, value] of map) store[key] = bytesOut(value);
  #|       kv[binding] = store;
  #|     }
  #|     const r2 = {};
  #|     for (const [binding, map] of state.r2) {
  #|       const store = {};
  #|       for (const [key, value] of map) {
  #|         const hm = Object.assign({}, value.httpMetadata || {});
  #|         if (typeof hm.contentType !== "string") hm.contentType = "application/octet-stream";
  #|         store[key] = {
  #|           body: bytesOut(value.body),
  #|           httpMetadata: hm,
  #|           customMetadata: value.customMetadata || {},
  #|         };
  #|       }
  #|       r2[binding] = store;
  #|     }
  #|     const queues = {};
  #|     for (const [binding, messages] of state.queues) queues[binding] = messages;
  #|     const cache = {};
  #|     for (const [name, map] of state.cache) {
  #|       const store = {};
  #|       for (const [url, entry] of map) {
  #|         store[url] = {
  #|           status: entry.status,
  #|           headers: entry.headers,
  #|           body: bytesOut(entry.body),
  #|         };
  #|       }
  #|       cache[name] = store;
  #|     }
  #|     const doStorage = {};
  #|     for (const [doId, map] of state.do_storage) {
  #|       const store = {};
  #|       for (const [key, value] of map) store[key] = value;
  #|       doStorage[doId] = store;
  #|     }
  #|     const doAlarms = {};
  #|     for (const [doId, ms] of state.do_alarms) doAlarms[doId] = ms;
  #|     return JSON.stringify({ kv, r2, queues, cache, doStorage, doAlarms });
  #|   };
  #|   H.buildEnv = (specJson, d1Cb, sqlCb, fetchCb, scopeToken, alsToken) => {
  #|     const spec = JSON.parse(specJson);
  #|     const decoder = new TextDecoder();
  #|     const state = {
  #|       kv: new Map(),
  #|       r2: new Map(),
  #|       queues: new Map(),
  #|       cache: new Map(),
  #|       do_storage: new Map(),
  #|       do_alarms: new Map(),
  #|     };
  #|     const checkCancelled = () => H.checkScope(scopeToken, alsToken);
  #|     const env = {};
  #|     for (const [key, value] of Object.entries(spec.vars || {})) {
  #|       env[key] = value;
  #|     }
  #|     const makeKv = (map) => ({
  #|       get(key, type) {
  #|         const rej = checkCancelled();
  #|         if (rej) return rej;
  #|         if (!map.has(key)) return Promise.resolve(null);
  #|         const bytes = map.get(key);
  #|         if (type === "json") {
  #|           try {
  #|             return Promise.resolve(JSON.parse(decoder.decode(bytes)));
  #|           } catch (e) {
  #|             return Promise.reject(
  #|               new Error(
  #|                 "KV JSON decode failed for '" + key + "': " +
  #|                 (e && e.message ? String(e.message) : String(e)),
  #|               ),
  #|             );
  #|           }
  #|         }
  #|         if (type === "arrayBuffer") {
  #|           return Promise.resolve(
  #|             bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
  #|           );
  #|         }
  #|         return Promise.resolve(decoder.decode(bytes));
  #|       },
  #|       put(key, value) {
  #|         const rej = checkCancelled();
  #|         if (rej) return rej;
  #|         map.set(key, H.toBytes(value));
  #|         return Promise.resolve(undefined);
  #|       },
  #|       delete(key) {
  #|         const rej = checkCancelled();
  #|         if (rej) return rej;
  #|         map.delete(key);
  #|         return Promise.resolve(undefined);
  #|       },
  #|       list(opts) {
  #|         const rej = checkCancelled();
  #|         if (rej) return rej;
  #|         const options = opts || {};
  #|         const prefix = options.prefix || "";
  #|         const limit = options.limit != null ? Number(options.limit) : 1000;
  #|         if (limit < 0) {
  #|           return Promise.reject(new Error("Invalid KV list limit: " + limit));
  #|         }
  #|         const cursor = options.cursor != null ? String(options.cursor) : null;
  #|         const names = Array.from(map.keys())
  #|           .filter((k) => k.startsWith(prefix))
  #|           .sort();
  #|         let start = 0;
  #|         if (cursor != null) {
  #|           while (start < names.length && names[start] <= cursor) start++;
  #|         }
  #|         const sliced = names.slice(start, start + limit);
  #|         const listComplete = start + sliced.length >= names.length;
  #|         return Promise.resolve({
  #|           keys: sliced.map((name) => ({
  #|             name,
  #|             expiration: undefined,
  #|             metadata: undefined,
  #|           })),
  #|           list_complete: listComplete,
  #|           cursor: !listComplete && sliced.length > 0 ? sliced[sliced.length - 1] : undefined,
  #|         });
  #|       },
  #|     });
  #|     for (const [binding, entries] of Object.entries(spec.kv || {})) {
  #|       const map = new Map();
  #|       for (const [key, raw] of Object.entries(entries)) {
  #|         map.set(key, H.toBytes(raw));
  #|       }
  #|       state.kv.set(binding, map);
  #|       env[binding] = makeKv(map);
  #|     }
  #|     const makeR2 = (map) => {
  #|       const normalizeHttpMeta = (hm) => {
  #|         const out = {};
  #|         if (hm && typeof hm === "object") {
  #|           for (const [k, v] of Object.entries(hm)) {
  #|             if (typeof v === "string") out[k] = v;
  #|           }
  #|         }
  #|         if (typeof out.contentType !== "string") out.contentType = "application/octet-stream";
  #|         return out;
  #|       };
  #|       const headOf = (key, entry) => ({
  #|         key,
  #|         size: entry.body.byteLength,
  #|         etag: H.r2Etag(entry.body),
  #|         httpMetadata: normalizeHttpMeta(entry.httpMetadata),
  #|         customMetadata: Object.assign({}, entry.customMetadata || {}),
  #|       });
  #|       return {
  #|         put(key, body, opts) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           const options = opts || {};
  #|           const entry = {
  #|             body: H.toBytes(body),
  #|             httpMetadata: normalizeHttpMeta(options.httpMetadata),
  #|             customMetadata: Object.assign({}, options.customMetadata || {}),
  #|           };
  #|           map.set(key, entry);
  #|           return Promise.resolve(headOf(key, entry));
  #|         },
  #|         get(key, opts) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           const entry = map.get(key);
  #|           if (!entry) return Promise.resolve(null);
  #|           const head = headOf(key, entry);
  #|           const options = opts || {};
  #|           const wantEtag = options.onlyIf
  #|             ? (options.onlyIf.etagMatches != null ? options.onlyIf.etagMatches : options.onlyIf.etag)
  #|             : null;
  #|           if (wantEtag != null && String(wantEtag) !== head.etag) {
  #|             return Promise.resolve(Object.assign({}, head));
  #|           }
  #|           let bytes = entry.body;
  #|           if (options.range) {
  #|             const len = bytes.byteLength;
  #|             let from = options.range.offset != null ? Number(options.range.offset) : 0;
  #|             if (from < 0) from = 0;
  #|             if (from > len) from = len;
  #|             const rawLen = options.range.length != null ? Number(options.range.length) : -1;
  #|             let end = rawLen < 0 ? len : from + rawLen;
  #|             if (end > len) end = len;
  #|             if (end < from) end = from;
  #|             bytes = bytes.slice(from, end);
  #|           }
  #|           return Promise.resolve(Object.assign({}, head, {
  #|             body: bytes,
  #|             arrayBuffer() {
  #|               const c = checkCancelled();
  #|               if (c) return c;
  #|               return Promise.resolve(
  #|                 bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
  #|               );
  #|             },
  #|             text() {
  #|               const c = checkCancelled();
  #|               if (c) return c;
  #|               return Promise.resolve(decoder.decode(bytes));
  #|             },
  #|           }));
  #|         },
  #|         head(key) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           const entry = map.get(key);
  #|           return Promise.resolve(entry ? headOf(key, entry) : null);
  #|         },
  #|         delete(keys) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           const list = Array.isArray(keys) ? keys : [keys];
  #|           for (const key of list) map.delete(String(key));
  #|           return Promise.resolve(undefined);
  #|         },
  #|         list(opts) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           const options = opts || {};
  #|           const prefix = options.prefix || "";
  #|           const delimiter = options.delimiter || "";
  #|           const limit = options.limit != null ? Number(options.limit) : 1000;
  #|           if (limit < 0) {
  #|             return Promise.reject(new Error("Invalid R2 list limit: " + limit));
  #|           }
  #|           const cursor = options.cursor != null ? String(options.cursor) : null;
  #|           const names = Array.from(map.keys())
  #|             .filter((k) => k.startsWith(prefix))
  #|             .sort();
  #|           let start = 0;
  #|           if (cursor != null) {
  #|             while (start < names.length && names[start] <= cursor) start++;
  #|           }
  #|           const objects = [];
  #|           const delimitedPrefixes = [];
  #|           let i = start;
  #|           let lastKey = undefined;
  #|           for (; i < names.length && objects.length < limit; i++) {
  #|             const key = names[i];
  #|             lastKey = key;
  #|             const rest = key.slice(prefix.length);
  #|             const idx = delimiter ? rest.indexOf(delimiter) : -1;
  #|             if (idx >= 0) {
  #|               const dp = prefix + rest.slice(0, idx) + delimiter;
  #|               if (!delimitedPrefixes.includes(dp)) delimitedPrefixes.push(dp);
  #|             } else {
  #|               objects.push(headOf(key, map.get(key)));
  #|             }
  #|           }
  #|           const truncated = i < names.length;
  #|           return Promise.resolve({
  #|             objects,
  #|             truncated,
  #|             cursor: truncated && lastKey !== undefined ? lastKey : undefined,
  #|             delimitedPrefixes,
  #|           });
  #|         },
  #|       };
  #|     };
  #|     for (const [binding, entries] of Object.entries(spec.r2 || {})) {
  #|       const map = new Map();
  #|       for (const [key, raw] of Object.entries(entries)) {
  #|         const hm = raw && raw.httpMetadata && typeof raw.httpMetadata === "object"
  #|           ? Object.assign({}, raw.httpMetadata)
  #|           : {
  #|               contentType:
  #|                 raw && typeof raw.contentType === "string"
  #|                   ? raw.contentType
  #|                   : "application/octet-stream",
  #|             };
  #|         if (typeof hm.contentType !== "string") hm.contentType = "application/octet-stream";
  #|         map.set(key, {
  #|           body: H.toBytes((raw && raw.body) || []),
  #|           httpMetadata: hm,
  #|           customMetadata: Object.assign({}, (raw && raw.customMetadata) || {}),
  #|         });
  #|       }
  #|       state.r2.set(binding, map);
  #|       env[binding] = makeR2(map);
  #|     }
  #|     for (const binding of Object.keys(spec.queues || {})) {
  #|       const messages = Array.isArray(spec.queues[binding]) ? spec.queues[binding].slice() : [];
  #|       state.queues.set(binding, messages);
  #|       env[binding] = {
  #|         send(body) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           messages.push(body);
  #|           return Promise.resolve(undefined);
  #|         },
  #|         sendBatch(items) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           for (const item of items || []) {
  #|             messages.push(item && item.body !== undefined ? item.body : item);
  #|           }
  #|           return Promise.resolve(undefined);
  #|         },
  #|       };
  #|     }
  #|     const makeD1Result = (rows, changes) => ({
  #|       results: Array.isArray(rows) ? rows : [],
  #|       success: true,
  #|       meta: { changes: changes | 0, last_row_id: 0, duration: 0 },
  #|     });
  #|     for (const binding of spec.d1 || []) {
  #|       const makeStmt = (sql, params) => ({
  #|         bind(...nextParams) {
  #|           return makeStmt(sql, nextParams);
  #|         },
  #|         all() {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           try {
  #|             const rows = d1Cb(binding, sql, JSON.stringify(params));
  #|             return Promise.resolve(makeD1Result(rows, 0));
  #|           } catch (e) {
  #|             return Promise.reject(e);
  #|           }
  #|         },
  #|         first(column) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           try {
  #|             const rows = d1Cb(binding, sql, JSON.stringify(params));
  #|             if (!Array.isArray(rows) || rows.length === 0) return Promise.resolve(null);
  #|             const row = rows[0];
  #|             if (row == null) return Promise.resolve(null);
  #|             if (
  #|               column != null &&
  #|               typeof row === "object" &&
  #|               !Array.isArray(row)
  #|             ) {
  #|               if (Object.prototype.hasOwnProperty.call(row, String(column))) {
  #|                 const v = row[String(column)];
  #|                 return Promise.resolve(v == null ? null : v);
  #|               }
  #|               return Promise.resolve(null);
  #|             }
  #|             return Promise.resolve(row);
  #|           } catch (e) {
  #|             return Promise.reject(e);
  #|           }
  #|         },
  #|         run() {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           try {
  #|             const rows = d1Cb(binding, sql, JSON.stringify(params));
  #|             return Promise.resolve(makeD1Result(rows, Array.isArray(rows) ? rows.length : 0));
  #|           } catch (e) {
  #|             return Promise.reject(e);
  #|           }
  #|         },
  #|         _sql: sql,
  #|         _params: params,
  #|       });
  #|       env[binding] = {
  #|         prepare(sql) {
  #|           return makeStmt(String(sql), []);
  #|         },
  #|         exec(sql) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           try {
  #|             const rows = d1Cb(binding, String(sql), "[]");
  #|             return Promise.resolve({
  #|               count: Array.isArray(rows) ? rows.length : 0,
  #|               duration: 0,
  #|             });
  #|           } catch (e) {
  #|             return Promise.reject(e);
  #|           }
  #|         },
  #|         batch(stmts) {
  #|           const rej = checkCancelled();
  #|           if (rej) return rej;
  #|           try {
  #|             return Promise.resolve(
  #|               (stmts || []).map((stmt) => {
  #|                 const rows = d1Cb(binding, stmt._sql, JSON.stringify(stmt._params || []));
  #|                 return makeD1Result(rows, 0);
  #|               }),
  #|             );
  #|           } catch (e) {
  #|             return Promise.reject(e);
  #|           }
  #|         },
  #|       };
  #|     }
  #|     for (const [doId, entries] of Object.entries(spec.doStorage || {})) {
  #|       const map = new Map();
  #|       for (const [key, value] of Object.entries(entries)) map.set(key, value);
  #|       state.do_storage.set(doId, map);
  #|     }
  #|     for (const [doId, ms] of Object.entries(spec.doAlarms || {})) {
  #|       state.do_alarms.set(doId, Number(ms));
  #|     }
  #|     for (const [name, entries] of Object.entries(spec.cache || {})) {
  #|       const map = new Map();
  #|       for (const [url, raw] of Object.entries(entries)) {
  #|         map.set(url, {
  #|           status: (raw && raw.status) | 0,
  #|           headers: (raw && raw.headers) || [],
  #|           body: H.toBytes((raw && raw.body) || []),
  #|         });
  #|       }
  #|       state.cache.set(name, map);
  #|     }
  #|     const defHidden = (prop, value) => Object.defineProperty(env, prop, {
  #|       value,
  #|       enumerable: false,
  #|       writable: true,
  #|       configurable: true,
  #|     });
  #|     defHidden("__mf_test_state", state);
  #|     defHidden("__mf_fetch_cb", fetchCb);
  #|     defHidden("__mf_sql_cb", sqlCb);
  #|     defHidden("__mf_scope_token", scopeToken);
  #|     defHidden("__mf_active_ctx", null);
  #|     defHidden("__mf_make_do_storage", (doId) => {
  #|       H.assertScopeSync(scopeToken, alsToken);
  #|       return H.makeDoStorage(String(doId), state, sqlCb, scopeToken, alsToken);
  #|     });
  #|     return env;
  #|   };
  #|   return H;
  #| }

///|
fn js_create_test_helpers() -> @runtime.JsAny {
  js_create_test_helpers_with(js_native_timers)
}

///|
let js_helpers_singleton : @runtime.JsAny = js_create_test_helpers()

///|
fn js_helpers() -> @runtime.JsAny {
  js_helpers_singleton
}

///|
extern "js" fn js_make_scope_pair(
  env : @runtime.JsAny,
  ctx : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (env, ctx) => ({ env, ctx })

///|
extern "js" fn js_check_can_start_sync(h : @runtime.JsAny) -> String =
  #| (H) => H.checkCanStartSync()

///|
extern "js" fn js_check_can_start_async(h : @runtime.JsAny) -> String =
  #| (H) => H.checkCanStartAsync()

///|
extern "js" fn js_build_test_env(
  h : @runtime.JsAny,
  spec_json : String,
  d1_cb : (String, String, String) -> @runtime.JsAny,
  sql_cb : (String, String) -> @runtime.JsAny,
  fetch_cb : (String, String, String, Bytes) -> @runtime.JsAny,
  scope_token : @runtime.JsAny,
  als_token : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (H, specJson, d1Cb, sqlCb, fetchCb, scopeToken, alsToken) =>
  #|   H.buildEnv(specJson, d1Cb, sqlCb, fetchCb, scopeToken, alsToken)

///|
extern "js" fn js_make_test_ctx(
  h : @runtime.JsAny,
  scope_token : @runtime.JsAny,
  als_token : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (H, scopeToken, alsToken) => H.makeTestCtx(scopeToken, alsToken)

///|
extern "js" fn js_env_attach_ctx(
  env : @runtime.JsAny,
  ctx : @runtime.JsAny,
) -> Unit =
  #| (env, ctx) => { env.__mf_active_ctx = ctx; }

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
/// Run `work` synchronously with fetch / caches / SyncPromise / DO incarnation
/// globals installed via `Object.defineProperty`, guaranteeing descriptor
/// restoration, state extraction, and continuation cancellation in a JS-side
/// `finally` block even if the MoonBit closure panics or a JS exception escapes.
extern "js" fn js_run_sync_scope(
  h : @runtime.JsAny,
  build_scope : (@runtime.JsAny, @runtime.JsAny) -> @runtime.JsAny,
  work : (@runtime.JsAny, @runtime.JsAny) -> Unit,
  on_extract : (String) -> Unit,
  on_error : (String) -> Unit,
) -> Unit =
  #| (H, buildScope, work, onExtract, onError) => {
  #|   const savedFetch = H.saveGlobal("fetch");
  #|   const savedCaches = H.saveGlobal("caches");
  #|   const savedPromise = H.saveGlobal("Promise");
  #|   const savedInc = H.saveGlobal("__mf_do_incarnations");
  #|   const savedNextInc = H.saveGlobal("__mf_do_next_incarnation");
  #|   const installed = [];
  #|   let depthEntered = false;
  #|   const scopeToken = { cancelled: false };
  #|   const alsToken = { kind: "sync", id: ++H.nextScopeId };
  #|   let env = null;
  #|   let ctx = null;
  #|   try {
  #|     const canErr = H.checkCanStartSync();
  #|     if (canErr) throw new Error(canErr);
  #|     H.syncDepth += 1;
  #|     depthEntered = true;
  #|     const built = buildScope(scopeToken, alsToken);
  #|     env = built.env;
  #|     ctx = built.ctx;
  #|     H.defineMockGlobal("fetch", H.makeFetchMock(env.__mf_fetch_cb, scopeToken, alsToken), savedFetch);
  #|     installed.push(["fetch", savedFetch]);
  #|     H.defineMockGlobal("caches", H.makeCachesMock(env.__mf_test_state, scopeToken, alsToken), savedCaches);
  #|     installed.push(["caches", savedCaches]);
  #|     H.defineMockGlobal("Promise", H.makeSyncPromise(scopeToken), savedPromise);
  #|     installed.push(["Promise", savedPromise]);
  #|     H.defineMockGlobal("__mf_do_incarnations", new WeakMap(), savedInc);
  #|     installed.push(["__mf_do_incarnations", savedInc]);
  #|     H.defineMockGlobal("__mf_do_next_incarnation", 1, savedNextInc);
  #|     installed.push(["__mf_do_next_incarnation", savedNextInc]);
  #|     const invoke = () => work(env, ctx);
  #|     if (H.als) {
  #|       H.als.run(alsToken, invoke);
  #|     } else {
  #|       invoke();
  #|     }
  #|   } catch (e) {
  #|     onError(e && e.message ? String(e.message) : String(e));
  #|   } finally {
  #|     scopeToken.cancelled = true;
  #|     if (env != null) {
  #|       try {
  #|         onExtract(H.extractEnvState(env));
  #|       } catch (_) {}
  #|     }
  #|     for (let i = installed.length - 1; i >= 0; i--) {
  #|       const [name, saved] = installed[i];
  #|       try { H.restoreGlobal(name, saved); } catch (_) {}
  #|     }
  #|     if (depthEntered) H.syncDepth -= 1;
  #|   }
  #| }

///|
/// Run the entire `run_async` lifecycle inside a native JS `async` `try/finally`:
/// - Serializes independent concurrent `run_async` scopes on the private lock
///   and snapshots `TestEnv` state ONLY after acquiring the lock so concurrent
///   calls on the same `TestEnv` never overwrite each other's mutations
/// - Rejects reentrant / nested `run_async` via `AsyncLocalStorage` (with a
///   non-deadlocking `asyncDepth` fallback when ALS is unavailable) and `syncDepth`
/// - Installs `fetch` / `caches` / scope-local DO incarnation globals via
///   `Object.defineProperty` (never invoking setters)
/// - Catches BOTH synchronous and post-await raw JS throws scoped to `alsToken`
///   (including under Node `--unhandled-rejections=strict`), and skips draining
///   when `work` / a background task threw during `work` so it never deadlocks
/// - Drains all `ctx.wait_until` & DO `state.wait_until` promises (including nested)
/// - ALWAYS extracts mutated state, restores descriptors, cancels abandoned
///   continuations, decrements depth, and releases lock.
extern "js" fn js_run_async_scope(
  h : @runtime.JsAny,
  build_scope : (@runtime.JsAny, @runtime.JsAny) -> @runtime.JsAny,
  start_work : (@runtime.JsAny, @runtime.JsAny, (Bool) -> Unit) -> Unit,
  on_extract : (String) -> Unit,
) -> @runtime.JsAny =
  #| (H, buildScope, startWork, onExtract) => (async () => {
  #|   const earlyErr = H.checkCanStartAsync();
  #|   if (earlyErr) throw new Error(earlyErr);
  #|   const release = await H.acquireLock();
  #|   const savedFetch = H.saveGlobal("fetch");
  #|   const savedCaches = H.saveGlobal("caches");
  #|   const savedInc = H.saveGlobal("__mf_do_incarnations");
  #|   const savedNextInc = H.saveGlobal("__mf_do_next_incarnation");
  #|   const installed = [];
  #|   let scopedThenInstalled = false;
  #|   let scopedQmInstalled = false;
  #|   let depthEntered = false;
  #|   let hasWorkThrown = false;
  #|   let workThrown = null;
  #|   let hasMoonbitErr = false;
  #|   let hasDrainErr = false;
  #|   let drainErr = null;
  #|   const scopeToken = { cancelled: false };
  #|   const alsToken = { kind: "async", id: ++H.nextScopeId };
  #|   let env = null;
  #|   let ctx = null;
  #|   let guardRegistered = false;
  #|   let activeReject = null;
  #|   let guardError = null;
  #|   const guardEntry = {
  #|     onError(err) {
  #|       scopeToken.cancelled = true;
  #|       const wrapped = err instanceof Error ? err : new Error(String(err));
  #|       if (guardError === null) guardError = wrapped;
  #|       if (activeReject) {
  #|         const rej = activeReject;
  #|         activeReject = null;
  #|         rej(wrapped);
  #|       }
  #|     },
  #|   };
  #|   try {
  #|     try {
  #|       if (H.syncDepth > 0) {
  #|         throw new Error("TestEnv::run_async cannot start while a TestEnv::run scope is active");
  #|       }
  #|       H.asyncDepth += 1;
  #|       depthEntered = true;
  #|       const built = buildScope(scopeToken, alsToken);
  #|       env = built.env;
  #|       ctx = built.ctx;
  #|       H.defineMockGlobal("fetch", H.makeFetchMock(env.__mf_fetch_cb, scopeToken, alsToken), savedFetch);
  #|       installed.push(["fetch", savedFetch]);
  #|       H.defineMockGlobal("caches", H.makeCachesMock(env.__mf_test_state, scopeToken, alsToken), savedCaches);
  #|       installed.push(["caches", savedCaches]);
  #|       H.defineMockGlobal("__mf_do_incarnations", new WeakMap(), savedInc);
  #|       installed.push(["__mf_do_incarnations", savedInc]);
  #|       H.defineMockGlobal("__mf_do_next_incarnation", 1, savedNextInc);
  #|       installed.push(["__mf_do_next_incarnation", savedNextInc]);
  #|       scopedThenInstalled = H._registerScopedThen(alsToken, scopeToken);
  #|       scopedQmInstalled = H._registerScopedQm(alsToken);
  #|       const runScoped = async () => {
  #|         if (H._hasProcess() && H.als) {
  #|           H._guardHandlers.set(alsToken, guardEntry);
  #|           try {
  #|             H._ensureGuardInstalled();
  #|           } catch (err) {
  #|             H._guardHandlers.delete(alsToken);
  #|             throw err;
  #|           }
  #|           guardRegistered = true;
  #|         }
  #|         try {
  #|           try {
  #|             await new H.NativePromise((resolve, reject) => {
  #|               let settled = false;
  #|               const done = () => {
  #|                 if (settled) return;
  #|                 settled = true;
  #|                 activeReject = null;
  #|                 resolve(undefined);
  #|               };
  #|               const fail = (e) => {
  #|                 if (settled) return;
  #|                 settled = true;
  #|                 activeReject = null;
  #|                 reject(e instanceof Error ? e : new Error(String(e)));
  #|               };
  #|               activeReject = fail;
  #|               try {
  #|                 startWork(env, ctx, (hasErr) => {
  #|                   if (hasErr) {
  #|                     hasMoonbitErr = true;
  #|                     scopeToken.cancelled = true;
  #|                   }
  #|                   done();
  #|                 });
  #|               } catch (e) {
  #|                 scopeToken.cancelled = true;
  #|                 fail(e);
  #|               }
  #|             });
  #|           } catch (e) {
  #|             hasWorkThrown = true;
  #|             workThrown = e instanceof Error ? e : new Error(String(e));
  #|           }
  #|           if (!hasWorkThrown && !hasMoonbitErr && guardError === null) {
  #|             try {
  #|               await new H.NativePromise((resolve, reject) => {
  #|                 let settled = false;
  #|                 const done = () => {
  #|                   if (settled) return;
  #|                   settled = true;
  #|                   activeReject = null;
  #|                   resolve(undefined);
  #|                 };
  #|                 const fail = (e) => {
  #|                   if (settled) return;
  #|                   settled = true;
  #|                   activeReject = null;
  #|                   reject(e instanceof Error ? e : new Error(String(e)));
  #|                 };
  #|                 activeReject = fail;
  #|                 if (guardError !== null) {
  #|                   fail(guardError);
  #|                   return;
  #|                 }
  #|                 H.NativePromiseThen.call(H.drainWaitUntil(ctx), done, fail);
  #|               });
  #|             } catch (e) {
  #|               hasDrainErr = true;
  #|               drainErr = e instanceof Error ? e : new Error(String(e));
  #|             }
  #|           } else if (!hasWorkThrown && !hasMoonbitErr && guardError !== null) {
  #|             hasWorkThrown = true;
  #|             workThrown = guardError;
  #|           }
  #|         } finally {
  #|           activeReject = null;
  #|         }
  #|       };
  #|       if (H.als) {
  #|         await H.als.run(alsToken, runScoped);
  #|       } else {
  #|         await runScoped();
  #|       }
  #|     } finally {
  #|       scopeToken.cancelled = true;
  #|       if (scopedThenInstalled) {
  #|         try { H._unregisterScopedThen(alsToken); } catch (_) {}
  #|       }
  #|       if (env != null) {
  #|         try {
  #|           onExtract(H.extractEnvState(env));
  #|         } catch (_) {}
  #|       }
  #|       for (let i = installed.length - 1; i >= 0; i--) {
  #|         const [name, saved] = installed[i];
  #|         try { H.restoreGlobal(name, saved); } catch (_) {}
  #|       }
  #|     }
  #|     // Keep BOTH the scoped `queueMicrotask` wrapper, process exception guards,
  #|     // and `H.asyncDepth > 0` active across one ref'd native macrotask flush
  #|     // (on BOTH clean and error paths) so arbitrarily deep nested microtask
  #|     // chains and end-of-tick floating rejections are captured inside ALS on
  #|     // Node 22/24/26 and no concurrent `TestEnv::run` can slip in mid-teardown.
  #|     if (guardRegistered || scopedQmInstalled) {
  #|       await new H.NativePromise((r) => H._scheduleRefMacrotask(r));
  #|     }
  #|   } finally {
  #|     if (scopedQmInstalled) {
  #|       try { H._unregisterScopedQm(alsToken); } catch (_) {}
  #|     }
  #|     if (guardRegistered) {
  #|       try { H._unregisterGuard(alsToken, guardEntry); } catch (_) {}
  #|     }
  #|     if (depthEntered) H.asyncDepth -= 1;
  #|     // Release the FIFO scope lock ONLY after globals, guards, and asyncDepth
  #|     // are fully restored, on the next microtask so the exiting caller resumes
  #|     // and observes clean globals before the next queued concurrent `run_async`
  #|     // caller installs its own mocks.
  #|     H.NativePromiseThen.call(H.NativePromise.resolve(), release);
  #|   }
  #|   if (hasWorkThrown) throw workThrown;
  #|   if (hasDrainErr) throw drainErr;
  #|   if (!hasMoonbitErr && guardError !== null) throw guardError;
  #|   return undefined;
  #| })()

///|
extern "js" fn js_globals_clean_raw() -> Bool =
  #| () => {
  #|   return !(globalThis.Promise && (globalThis.Promise.__mf_sync_mock || globalThis.Promise.__mf_scoped_mock)) &&
  #|     !(globalThis.Promise && globalThis.Promise.prototype && globalThis.Promise.prototype.then && globalThis.Promise.prototype.then.__mf_scoped_then) &&
  #|     !(globalThis.queueMicrotask && globalThis.queueMicrotask.__mf_scoped_qm) &&
  #|     !(globalThis.caches && globalThis.caches.__mf_mock) &&
  #|     !(globalThis.fetch && globalThis.fetch.__mf_mock) &&
  #|     !("__mf_test" in globalThis) &&
  #|     !("__mf_test_scope_lock" in globalThis) &&
  #|     !("__mf_do_incarnations" in globalThis) &&
  #|     !("__mf_do_next_incarnation" in globalThis);
  #| }

///|
/// Returns `true` when the JS globals (`fetch` / `caches` / `Promise` and
/// MoonFlare internal keys) are NOT currently replaced or left behind by a
/// test run. JS target only.
pub fn js_globals_clean() -> Bool {
  js_globals_clean_raw()
}

///|
/// Count unresolved `wait_until` entries still pending on the JS test context.
extern "js" fn js_pending_unresolved(ctx : @runtime.JsAny) -> Int32 =
  #| (ctx) => {
  #|   if (!ctx || !Array.isArray(ctx.__pending)) return 0;
  #|   let n = 0;
  #|   for (const entry of ctx.__pending) {
  #|     if (entry && entry.done !== true) n += 1;
  #|   }
  #|   return n;
  #| }

///|
/// Return the first rejected `wait_until` error message on the JS test context,
/// or `""` when none rejected.
extern "js" fn js_pending_first_error(ctx : @runtime.JsAny) -> String =
  #| (ctx) => {
  #|   if (!ctx || !Array.isArray(ctx.__pending)) return "";
  #|   for (const entry of ctx.__pending) {
  #|     if (entry && entry.done === true && entry.ok === false) {
  #|       return entry.err || "wait_until task rejected";
  #|     }
  #|   }
  #|   return "";
  #| }

///|
/// Build a mock Durable Object `state` object backed by this TestEnv's storage
/// and wired into the active scope's `ctx.waitUntil` queue so
/// `@bindings.DurableObjectContext::from_js_state` can construct a real DO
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
  #|     blockConcurrencyWhile(fn) {
  #|       if (
  #|         env && env.__mf_active_ctx &&
  #|         typeof env.__mf_active_ctx.__mf_is_stale === "function" &&
  #|         env.__mf_active_ctx.__mf_is_stale()
  #|       ) {
  #|         throw new Error("abandoned continuation: TestEnv scope already exited");
  #|       }
  #|       return fn();
  #|     },
  #|     __mf_is_stale() {
  #|       return Boolean(
  #|         env && env.__mf_active_ctx &&
  #|         typeof env.__mf_active_ctx.__mf_is_stale === "function" &&
  #|         env.__mf_active_ctx.__mf_is_stale(),
  #|       );
  #|     },
  #|     waitUntil(promise) {
  #|       if (env && env.__mf_active_ctx && typeof env.__mf_active_ctx.waitUntil === "function") {
  #|         return env.__mf_active_ctx.waitUntil(promise);
  #|       }
  #|       return undefined;
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_sync_promise_probe_raw(h : @runtime.JsAny) -> String =
  #| (H) => {
  #|   const SyncPromise = H.makeSyncPromise(null);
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
  #|   let caught = null;
  #|   SyncPromise.reject(new Error("caught-err")).catch((e) => {
  #|     caught = e && e.message ? String(e.message) : String(e);
  #|   });
  #|   out.caught = caught;
  #|   let finallyRan = false;
  #|   let finallyVal = null;
  #|   SyncPromise.resolve(7)
  #|     .finally(() => { finallyRan = true; })
  #|     .then((v) => { finallyVal = v; });
  #|   out.finallyRan = finallyRan;
  #|   out.finallyVal = finallyVal;
  #|   let allRejected = null;
  #|   SyncPromise.all([SyncPromise.resolve(1), SyncPromise.reject(new Error("nope"))]).then(
  #|     () => {},
  #|     (e) => { allRejected = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   out.allRejected = allRejected;
  #|   let nestedRejected = null;
  #|   SyncPromise.all([
  #|     new SyncPromise((r) => r(SyncPromise.reject(new Error("nested-rej")))),
  #|   ]).catch((e) => {
  #|     nestedRejected = e && e.message ? String(e.message) : String(e);
  #|   });
  #|   out.nestedRejected = nestedRejected;
  #|   let setValues = null;
  #|   SyncPromise.all(new Set([SyncPromise.resolve(4), 5])).then((vals) => {
  #|     setValues = vals;
  #|   });
  #|   out.setValues = setValues;
  #|   let adoptedThenable = null;
  #|   const foreignThenable = { then(ok) { ok(99); } };
  #|   SyncPromise.resolve(foreignThenable)
  #|     .catch(() => -1)
  #|     .then((v) => { adoptedThenable = v; });
  #|   out.adoptedThenable = adoptedThenable;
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
/// the chaining / throw / `catch` / `finally` / thenable-adoption / `all`
/// behaviors. JS target only.
pub fn js_sync_promise_probe() -> String {
  js_sync_promise_probe_raw(js_helpers())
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
      let http_meta : Map[String, Json] = Map([])
      if !stored.http_metadata.contains("contentType") {
        http_meta.set("contentType", Json::string("application/octet-stream"))
      }
      stored.http_metadata.each(fn(hk, hv) {
        http_meta.set(hk, Json::string(hv))
      })
      entry.set("httpMetadata", Json::object(http_meta))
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
                  let http_metadata : Map[String, String] = Map([])
                  match entry.get("httpMetadata") {
                    Some(Object(hm_obj)) =>
                      hm_obj.each(fn(hk, hv) {
                        match hv {
                          String(s) => http_metadata.set(hk, s)
                          _ => ()
                        }
                      })
                    _ =>
                      http_metadata.set(
                        "contentType",
                        env_json_string_or(
                          entry,
                          "contentType",
                          "application/octet-stream",
                        ),
                      )
                  }
                  if !http_metadata.contains("contentType") {
                    http_metadata.set("contentType", "application/octet-stream")
                  }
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
                    http_metadata,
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
/// Build the mock JS `env` object (with all configured bindings, state, and
/// callbacks) for a TestEnv run on the JS target using the given helpers `h`.
fn TestEnv::build_js_env_with(
  self : TestEnv,
  h : @runtime.JsAny,
  scope_token : @runtime.JsAny,
  als_token : @runtime.JsAny,
) -> @runtime.JsAny {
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
  js_build_test_env(
    h,
    self.to_js_spec_json(),
    d1_cb,
    sql_cb,
    fetch_cb,
    scope_token,
    als_token,
  )
}

///|
fn TestEnv::build_js_env(
  self : TestEnv,
  scope_token : @runtime.JsAny,
  als_token : @runtime.JsAny,
) -> @runtime.JsAny {
  self.build_js_env_with(js_helpers(), scope_token, als_token)
}

///|
/// Run async Worker code against this in-memory TestEnv on the JS target.
/// Uses a synchronous Promise shim so all mocked host ops resolve inline, and
/// FAILS LOUDLY if a native unresolved Promise suspends the task or a
/// `wait_until` task rejects. Globals are always restored via `Object.defineProperty`
/// inside a JS-side `try/finally`, and abandoned continuations are gated.
pub fn TestEnv::run(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let h = js_helpers()
  let start_err = js_check_can_start_sync(h)
  if start_err.length() > 0 {
    raise @runtime.HostError(start_err)
  }
  let completed : Ref[Bool] = { val: false }
  let work_err : Ref[Error?] = { val: None }
  let err_msg : Ref[String?] = { val: None }
  let ctx_ref : Ref[@runtime.JsAny?] = { val: None }
  let build_scope = fn(
    scope_token : @runtime.JsAny,
    als_token : @runtime.JsAny,
  ) -> @runtime.JsAny {
    let js_env = self.build_js_env(scope_token, als_token)
    let ctx_js = js_make_test_ctx(h, scope_token, als_token)
    js_env_attach_ctx(js_env, ctx_js)
    ctx_ref.val = Some(ctx_js)
    js_make_scope_pair(js_env, ctx_js)
  }
  js_run_sync_scope(
    h,
    build_scope,
    fn(js_env, ctx_js) {
      let env = @runtime.Env::from_js(js_env)
      let ctx = @runtime.ExecutionContext::from_js(ctx_js)
      @runtime.run_async_for_test(async fn() noraise {
        try {
          work(env, ctx)
          completed.val = true
        } catch {
          err => work_err.val = Some(err)
        }
      })
    },
    fn(extracted) { self.load_js_state_json(extracted) },
    fn(msg) { err_msg.val = Some(msg) },
  )
  match work_err.val {
    Some(err) => raise err
    None => ()
  }
  match err_msg.val {
    Some(msg) => raise @runtime.HostError(msg)
    None => ()
  }
  match ctx_ref.val {
    Some(ctx_js) => {
      let bg_err = js_pending_first_error(ctx_js)
      if bg_err.length() > 0 {
        raise @runtime.HostError(bg_err)
      }
      let pending = js_pending_unresolved(ctx_js)
      if !completed.val || pending > 0 {
        raise @runtime.HostError(
          "TestEnv::run detected unresolved async work (a native Promise or ctx.wait_until suspended the task). Use TestEnv::run_async for genuinely async test blocks.",
        )
      }
    }
    None =>
      if !completed.val {
        raise @runtime.HostError(
          "TestEnv::run detected unresolved async work (a native Promise or ctx.wait_until suspended the task). Use TestEnv::run_async for genuinely async test blocks.",
        )
      }
  }
}

///|
/// Run async Worker code with a genuinely awaited async block on the JS
/// target. The entire lifecycle runs inside a native JS `async` `try/finally`
/// so raw JS throws, panics, or rejection failures NEVER leak globals, lose
/// pre-error mutations, or deadlock the scope lock. Concurrent sibling
/// `run_async` scopes serialize cleanly while reentrant / nested scopes fail
/// immediately.
///
/// Isolation contract on JS:
/// - When `AsyncLocalStorage` is available, `Promise.prototype.then` is
///   scoped to the active `alsToken` (and restored in `finally`) so abandoned
///   MoonBit CPS / `.then()` continuations (including intrinsic promises such
///   as `node:timers/promises` awaited via `.then`/MoonBit `async`) are
///   dropped after teardown without affecting unrelated promises.
/// - Async/stateful mock bindings (`kv`, `d1`, `r2`, `queues`, `do_context`,
///   `do_storage`, `caches`, `fetch`) reject or throw immediately after
///   teardown; stale `ctx.wait_until` / `do_ctx.wait_until` /
///   `ctx.pass_through_on_exception` calls are ignored without running `work()`
///   (matching Wasm); plain text `env.var_opt` reads immutable snapshot vars.
/// - Note: raw JavaScript `async function` continuations awaiting external
///   intrinsic promises bypass `Promise.prototype.then` per ECMAScript `Await`
///   semantics and cannot be aborted by JS userland after `globalThis.fetch`
///   and `globalThis.caches` are restored: any captured mock binding handle
///   (`kv`, `d1`, `r2`, `queues`, `do_context`, `do_storage`, or captured
///   `caches` mock) they invoke still rejects/throws `"abandoned continuation"`,
///   whereas global-resolving adapters (`@bindings.fetch`, `@bindings.cache_default()`)
///   resolve the restored process globals once teardown finishes.
pub async fn TestEnv::run_async(
  self : TestEnv,
  work : async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let h = js_helpers()
  let start_err = js_check_can_start_async(h)
  if start_err.length() > 0 {
    raise @runtime.HostError(start_err)
  }
  let work_err : Ref[Error?] = { val: None }
  let build_scope = fn(
    scope_token : @runtime.JsAny,
    als_token : @runtime.JsAny,
  ) -> @runtime.JsAny {
    let js_env = self.build_js_env(scope_token, als_token)
    let ctx_js = js_make_test_ctx(h, scope_token, als_token)
    js_env_attach_ctx(js_env, ctx_js)
    js_make_scope_pair(js_env, ctx_js)
  }
  let start_work = fn(
    js_env : @runtime.JsAny,
    ctx_js : @runtime.JsAny,
    on_done : (Bool) -> Unit,
  ) {
    let env = @runtime.Env::from_js(js_env)
    let ctx = @runtime.ExecutionContext::from_js(ctx_js)
    @runtime.run_async_for_test(async fn() noraise {
      let mut has_err = false
      work(env, ctx) catch {
        e => {
          work_err.val = Some(e)
          has_err = true
        }
      }
      on_done(has_err)
    })
  }
  let _ = @runtime.await_js(
    js_run_async_scope(
      h,
      build_scope,
      start_work,
      fn(extracted) { self.load_js_state_json(extracted) },
    ),
  )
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
