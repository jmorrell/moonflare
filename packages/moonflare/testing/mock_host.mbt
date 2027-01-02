///|
/// Captures native Promise, microtask, and macrotask timer functions eagerly at
/// module load (preferring `node:timers` when available) so user tests that
/// stub `globalThis.setImmediate`, `setTimeout`, or `queueMicrotask` before or
/// during a `TestEnv` scope can never poison or deadlock internal scheduling.
extern "js" fn js_capture_native_timers() -> @cf_sys.JsValue =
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
let js_native_timers : @cf_sys.JsValue = js_capture_native_timers()

///|
/// Creates the module-private JS helpers, scope mutex, and `AsyncLocalStorage`
/// reentrancy tracker without touching `globalThis.__mf_test` or
/// `globalThis.__mf_test_scope_lock`.
extern "js" fn js_create_test_helpers_with(
  timers : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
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
  #|     const fn = (input, init) => {
  #|       const scopeRej = H.checkScope(scopeToken, alsToken);
  #|       if (scopeRej) return scopeRej;
  #|       try {
  #|         const isReq =
  #|           (typeof Request === "function" && input instanceof Request) ||
  #|           (input !== null &&
  #|             input !== undefined &&
  #|             typeof input === "object" &&
  #|             !(typeof URL === "function" && input instanceof URL) &&
  #|             typeof input.url === "string");
  #|         const options = init || {};
  #|         const reqUrl = isReq ? String(input.url) : String(input);
  #|         const method = String(
  #|           options.method != null
  #|             ? options.method
  #|             : isReq && input.method
  #|               ? input.method
  #|               : "GET",
  #|         ).toUpperCase();
  #|         const hdrSource =
  #|           options.headers !== undefined
  #|             ? options.headers
  #|             : isReq
  #|               ? input.headers
  #|               : undefined;
  #|         let headersArr = [];
  #|         if (hdrSource) {
  #|           if (Array.isArray(hdrSource)) {
  #|             headersArr = hdrSource.map((pair) => [String(pair[0]), String(pair[1])]);
  #|           } else if (typeof hdrSource.forEach === "function") {
  #|             hdrSource.forEach((v, k) => headersArr.push([String(k), String(v)]));
  #|           } else if (typeof hdrSource === "object") {
  #|             for (const [k, v] of Object.entries(hdrSource)) {
  #|               headersArr.push([String(k), String(v)]);
  #|             }
  #|           }
  #|         }
  #|         const finalize = (body) => {
  #|           const res = fetchCb(reqUrl, method, JSON.stringify(headersArr), body);
  #|           const responseHeaders = Array.isArray(res && res.headers) ? res.headers : [];
  #|           const bytes = res && res.body instanceof Uint8Array ? res.body : new Uint8Array(0);
  #|           const ab = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|           const headersObj = H.makeHeadersObj(responseHeaders);
  #|           const status = res ? res.status | 0 : 404;
  #|           return {
  #|             status,
  #|             ok: status >= 200 && status < 300,
  #|             url: reqUrl,
  #|             redirected: false,
  #|             headers: headersObj,
  #|             body: null,
  #|             arrayBuffer() {
  #|               const c = H.checkScope(scopeToken, alsToken);
  #|               if (c) return c;
  #|               return Promise.resolve(ab.slice(0));
  #|             },
  #|             text() {
  #|               const c = H.checkScope(scopeToken, alsToken);
  #|               if (c) return c;
  #|               return Promise.resolve(decoder.decode(bytes));
  #|             },
  #|           };
  #|         };
  #|         if (method === "GET" || method === "HEAD") {
  #|           return Promise.resolve(finalize(new Uint8Array(0)));
  #|         }
  #|         if (options.body !== undefined) {
  #|           return Promise.resolve(finalize(H.toBytes(options.body)));
  #|         }
  #|         if (isReq) {
  #|           if (input.__mf_body_bytes instanceof Uint8Array) {
  #|             return Promise.resolve(finalize(input.__mf_body_bytes.slice()));
  #|           }
  #|           if (input.body != null && typeof input.arrayBuffer === "function") {
  #|             return input.arrayBuffer().then((buf) => finalize(new Uint8Array(buf)));
  #|           }
  #|         }
  #|         return Promise.resolve(finalize(new Uint8Array(0)));
  #|       } catch (e) {
  #|         return Promise.reject(e);
  #|       }
  #|     };
  #|     fn.__mf_mock = true;
  #|     return fn;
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
  #|     const filterKeys = (m, opts) => {
  #|       const options = opts || {};
  #|       const prefix = options.prefix != null ? String(options.prefix) : "";
  #|       const start = options.start != null ? String(options.start) : null;
  #|       const startAfter = options.startAfter != null ? String(options.startAfter) : null;
  #|       const end = options.end != null ? String(options.end) : null;
  #|       const reverse = Boolean(options.reverse);
  #|       const limit = options.limit != null ? Number(options.limit) : null;
  #|       if (start != null && startAfter != null) {
  #|         throw new Error("Cannot specify both start and startAfter");
  #|       }
  #|       if (limit != null && limit < 0) {
  #|         throw new Error("Invalid DO storage list limit: " + limit);
  #|       }
  #|       let keys = Array.from(m.keys()).filter((k) => {
  #|         if (prefix && !k.startsWith(prefix)) return false;
  #|         if (start != null && k < start) return false;
  #|         if (startAfter != null && k <= startAfter) return false;
  #|         if (end != null && k >= end) return false;
  #|         return true;
  #|       }).sort();
  #|       if (reverse) keys.reverse();
  #|       if (limit != null) keys = keys.slice(0, limit);
  #|       return keys;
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
  #|         state.do_storage.get(doId).set(String(key), value instanceof Uint8Array ? value.slice() : value);
  #|         return Promise.resolve();
  #|       },
  #|       delete(key) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         const m = state.do_storage.get(doId);
  #|         if (Array.isArray(key)) {
  #|           let count = 0;
  #|           for (const k of key) {
  #|             if (m.delete(String(k))) count += 1;
  #|           }
  #|           return Promise.resolve(count);
  #|         }
  #|         return Promise.resolve(m.delete(String(key)));
  #|       },
  #|       list(opts) {
  #|         const rej = checkAsync();
  #|         if (rej) return rej;
  #|         try {
  #|           const m = state.do_storage.get(doId);
  #|           const keys = filterKeys(m, opts);
  #|           const out = new Map();
  #|           for (const k of keys) out.set(k, m.get(k));
  #|           return Promise.resolve(out);
  #|         } catch (err) {
  #|           return Promise.reject(err);
  #|         }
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
  #|           const normParams = params.map((p) => {
  #|             if (p instanceof ArrayBuffer) return Array.from(new Uint8Array(p));
  #|             if (ArrayBuffer.isView(p)) {
  #|               return Array.from(new Uint8Array(p.buffer, p.byteOffset, p.byteLength));
  #|             }
  #|             if (typeof p === "bigint") return Number(p);
  #|             return p;
  #|           });
  #|           const rows = sqlCb(String(query), JSON.stringify(normParams));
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
  #|             raw() {
  #|               return rows
  #|                 .map((row) => {
  #|                   if (Array.isArray(row)) return row;
  #|                   if (row && typeof row === "object") {
  #|                     return columnNames.map((col) =>
  #|                       row[col] === undefined ? null : row[col],
  #|                     );
  #|                   }
  #|                   return [row];
  #|                 })
  #|                 [Symbol.iterator]();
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
  #|           m.set(String(key), value instanceof Uint8Array ? value.slice() : value);
  #|         },
  #|         delete(key) {
  #|           const m = checkSync();
  #|           return m.delete(String(key));
  #|         },
  #|         list(opts) {
  #|           const m = checkSync();
  #|           const keys = filterKeys(m, opts);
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
  #|     while (ctx && Array.isArray(ctx.__pending) && ctx.__pending.length > 0) {
  #|       const batch = ctx.__pending.splice(0, ctx.__pending.length);
  #|       await H.NativePromise.all(
  #|         batch.map((entry) =>
  #|           H.NativePromiseThen.call(entry.promise, () => {
  #|             if (!entry.ok) {
  #|               throw new Error(entry.err || "wait_until task rejected");
  #|             }
  #|           }),
  #|         ),
  #|       );
  #|     }
  #|   };
  #|   H.bytesToBase64 = (bytes) => {
  #|     if (bytes.length === 0) return "";
  #|     let binary = "";
  #|     const chunkSize = 0x8000;
  #|     for (let i = 0; i < bytes.length; i += chunkSize) {
  #|       const slice = bytes.subarray(i, Math.min(i + chunkSize, bytes.length));
  #|       binary += String.fromCharCode.apply(null, slice);
  #|     }
  #|     return btoa(binary);
  #|   };
  #|   H.base64ToBytes = (b64) => {
  #|     if (!b64) return new Uint8Array(0);
  #|     const binary = atob(b64);
  #|     const out = new Uint8Array(binary.length);
  #|     for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  #|     return out;
  #|   };
  #|   H.encodeStructured = (v) => {
  #|     if (v === null || v === undefined) return null;
  #|     const t = typeof v;
  #|     if (t === "boolean" || t === "string") return v;
  #|     if (t === "number") {
  #|       if (Number.isFinite(v)) return v;
  #|       if (Number.isNaN(v)) return { $mf: "num", v: "NaN" };
  #|       return { $mf: "num", v: v < 0 ? "-Infinity" : "Infinity" };
  #|     }
  #|     if (t === "bigint") return { $mf: "bigint", v: v.toString() };
  #|     if (v instanceof Uint8Array) return { $mf: "bytes", v: H.bytesToBase64(v) };
  #|     if (ArrayBuffer.isView(v)) {
  #|       return { $mf: "bytes", v: H.bytesToBase64(new Uint8Array(v.buffer, v.byteOffset, v.byteLength)) };
  #|     }
  #|     if (v instanceof ArrayBuffer) return { $mf: "bytes", v: H.bytesToBase64(new Uint8Array(v)) };
  #|     if (v instanceof Date) return { $mf: "date", v: v.getTime() };
  #|     if (v instanceof Map) {
  #|       const entries = [];
  #|       for (const [k, val] of v.entries()) entries.push([H.encodeStructured(k), H.encodeStructured(val)]);
  #|       return { $mf: "map", v: entries };
  #|     }
  #|     if (v instanceof Set) {
  #|       const items = [];
  #|       for (const item of v.values()) items.push(H.encodeStructured(item));
  #|       return { $mf: "set", v: items };
  #|     }
  #|     if (Array.isArray(v)) return v.map((item) => H.encodeStructured(item));
  #|     const out = {};
  #|     let hasSentinel = false;
  #|     for (const k of Object.keys(v)) {
  #|       if (k === "$mf") hasSentinel = true;
  #|       if (k === "__proto__") {
  #|         Object.defineProperty(out, k, { value: H.encodeStructured(v[k]), enumerable: true, writable: true, configurable: true });
  #|       } else {
  #|         out[k] = H.encodeStructured(v[k]);
  #|       }
  #|     }
  #|     return hasSentinel ? { $mf: "obj", v: out } : out;
  #|   };
  #|   H.decodeStructured = (v) => {
  #|     if (v === null || v === undefined) return null;
  #|     const t = typeof v;
  #|     if (t === "boolean" || t === "number" || t === "string") return v;
  #|     if (Array.isArray(v)) return v.map((item) => H.decodeStructured(item));
  #|     if (t === "object") {
  #|       if (Object.prototype.hasOwnProperty.call(v, "$mf")) {
  #|         switch (v.$mf) {
  #|           case "bigint": return BigInt(String(v.v));
  #|           case "bytes": return H.base64ToBytes(String(v.v ?? ""));
  #|           case "date": return new Date(Number(v.v));
  #|           case "num":
  #|             if (v.v === "NaN") return Number.NaN;
  #|             if (v.v === "Infinity") return Number.POSITIVE_INFINITY;
  #|             if (v.v === "-Infinity") return Number.NEGATIVE_INFINITY;
  #|             return Number(v.v);
  #|           case "map": {
  #|             const m = new Map();
  #|             for (const pair of v.v || []) m.set(H.decodeStructured(pair[0]), H.decodeStructured(pair[1]));
  #|             return m;
  #|           }
  #|           case "set": {
  #|             const s = new Set();
  #|             for (const item of v.v || []) s.add(H.decodeStructured(item));
  #|             return s;
  #|           }
  #|           case "obj": {
  #|             const out = {};
  #|             const inner = v.v || {};
  #|             for (const k of Object.keys(inner)) {
  #|               if (k === "__proto__") {
  #|                 Object.defineProperty(out, k, { value: H.decodeStructured(inner[k]), enumerable: true, writable: true, configurable: true });
  #|               } else {
  #|                 out[k] = H.decodeStructured(inner[k]);
  #|               }
  #|             }
  #|             return out;
  #|           }
  #|           default: break;
  #|         }
  #|       }
  #|       const out = {};
  #|       for (const k of Object.keys(v)) {
  #|         if (k === "__proto__") {
  #|           Object.defineProperty(out, k, { value: H.decodeStructured(v[k]), enumerable: true, writable: true, configurable: true });
  #|         } else {
  #|           out[k] = H.decodeStructured(v[k]);
  #|         }
  #|       }
  #|       return out;
  #|     }
  #|     return v;
  #|   };
  #|   H.extractEnvState = (env) => {
  #|     const state = env.__mf_test_state;
  #|     const doStorage = {};
  #|     for (const [doId, map] of state.do_storage) {
  #|       const store = {};
  #|       for (const [key, value] of map) store[key] = H.encodeStructured(value);
  #|       doStorage[doId] = store;
  #|     }
  #|     const doAlarms = {};
  #|     for (const [doId, ms] of state.do_alarms) doAlarms[doId] = ms;
  #|     return JSON.stringify({ doStorage, doAlarms });
  #|   };
  #|   H.buildEnv = (specJson, sqlCb, fetchCb, scopeToken, alsToken) => {
  #|     const spec = JSON.parse(specJson);
  #|     const state = {
  #|       do_storage: new Map(),
  #|       do_alarms: new Map(),
  #|     };
  #|     const checkCancelled = () => H.checkScope(scopeToken, alsToken);
  #|     const env = {};
  #|     for (const [key, value] of Object.entries(spec.vars || {})) {
  #|       env[key] = value;
  #|     }
  #|     for (const [doId, entries] of Object.entries(spec.doStorage || {})) {
  #|       const map = new Map();
  #|       for (const [key, value] of Object.entries(entries)) map.set(key, H.decodeStructured(value));
  #|       state.do_storage.set(doId, map);
  #|     }
  #|     for (const [doId, ms] of Object.entries(spec.doAlarms || {})) {
  #|       state.do_alarms.set(doId, Number(ms));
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
fn js_create_test_helpers() -> @cf_sys.JsValue {
  js_create_test_helpers_with(js_native_timers)
}

///|
let js_helpers_singleton : @cf_sys.JsValue = js_create_test_helpers()

///|
fn js_helpers() -> @cf_sys.JsValue {
  js_helpers_singleton
}

///|
extern "js" fn js_make_scope_pair(
  env : @cf_sys.JsValue,
  ctx : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (env, ctx) => ({ env, ctx })

///|
extern "js" fn js_check_can_start_sync(h : @cf_sys.JsValue) -> String =
  #| (H) => H.checkCanStartSync()

///|
extern "js" fn js_check_can_start_async(h : @cf_sys.JsValue) -> String =
  #| (H) => H.checkCanStartAsync()

///|
extern "js" fn js_build_test_env(
  h : @cf_sys.JsValue,
  spec_json : String,
  sql_cb : (String, String) -> @cf_sys.JsValue,
  fetch_cb : (String, String, String, Bytes) -> @cf_sys.JsValue,
  scope_token : @cf_sys.JsValue,
  als_token : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (H, specJson, sqlCb, fetchCb, scopeToken, alsToken) =>
  #|   H.buildEnv(specJson, sqlCb, fetchCb, scopeToken, alsToken)

///|
extern "js" fn js_make_test_ctx(
  h : @cf_sys.JsValue,
  scope_token : @cf_sys.JsValue,
  als_token : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (H, scopeToken, alsToken) => H.makeTestCtx(scopeToken, alsToken)

///|
extern "js" fn js_env_attach_ctx(
  env : @cf_sys.JsValue,
  ctx : @cf_sys.JsValue,
) -> Unit =
  #| (env, ctx) => { env.__mf_active_ctx = ctx; }

///|
extern "js" fn js_make_fetch_result(
  status : Int32,
  headers_json : String,
  body : Bytes,
) -> @cf_sys.JsValue =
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
  h : @cf_sys.JsValue,
  build_scope : (@cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
  work : (@cf_sys.JsValue, @cf_sys.JsValue) -> Unit,
  on_extract : (String) -> Unit,
  on_error : (String) -> Unit,
) -> Unit =
  #| (H, buildScope, work, onExtract, onError) => {
  #|   const savedFetch = H.saveGlobal("fetch");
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
  h : @cf_sys.JsValue,
  build_scope : (@cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
  start_work : (@cf_sys.JsValue, @cf_sys.JsValue, (Bool) -> Unit) -> Unit,
  on_extract : (String) -> Unit,
) -> @cf_sys.JsValue =
  #| (H, buildScope, startWork, onExtract) => (async () => {
  #|   const earlyErr = H.checkCanStartAsync();
  #|   if (earlyErr) throw new Error(earlyErr);
  #|   const release = await H.acquireLock();
  #|   const savedFetch = H.saveGlobal("fetch");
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
/// Count unresolved `wait_until` entries still pending on the JS test context.
extern "js" fn js_pending_unresolved(ctx : @cf_sys.JsValue) -> Int32 =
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
extern "js" fn js_pending_first_error(ctx : @cf_sys.JsValue) -> String =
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
/// `@workers.DurableObjectContext::from_js_state` can construct a real DO
/// context on the JS target.
extern "js" fn js_make_do_state(
  env : @cf_sys.JsValue,
  do_id : String,
  do_name : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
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
fn TestEnv::to_js_spec_json(self : TestEnv) -> String {
  let root : Map[String, Json] = Map([])
  let vars_obj : Map[String, Json] = Map([])
  self.vars.each(fn(k, v) { vars_obj.set(k, Json::string(v)) })
  root.set("vars", Json::object(vars_obj))
  let do_storage_obj : Map[String, Json] = Map([])
  self.do_storage.each(fn(do_id, store) {
    let store_obj : Map[String, Json] = Map([])
    store.each(fn(k, v) { store_obj.set(k, mock_structured_to_wire_json(v)) })
    do_storage_obj.set(do_id, Json::object(store_obj))
  })
  root.set("doStorage", Json::object(do_storage_obj))
  let do_alarms_obj : Map[String, Json] = Map([])
  self.do_alarms.each(fn(do_id, ms) {
    do_alarms_obj.set(do_id, Json::number(ms.to_double()))
  })
  root.set("doAlarms", Json::object(do_alarms_obj))
  @workers.stringify_json(Json::object(root))
}

///|
fn TestEnv::load_js_state_json(self : TestEnv, raw : String) -> Unit {
  let root = env_parse_object(raw)
  match root.get("doStorage") {
    Some(Object(do_storage_obj)) =>
      do_storage_obj.each(fn(do_id, val) {
        match val {
          Object(store_obj) => {
            let store : Map[String, @workers.StructuredValue] = Map([])
            store_obj.each(fn(k, v) {
              match mock_structured_from_wire_json(v) {
                Ok(sv) => store.set(k, sv)
                Err(_) => ()
              }
            })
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
  @workers.stringify_json(env_pairs_json(pairs))
}

///|
/// Build the mock JS `env` object (with all configured bindings, state, and
/// callbacks) for a TestEnv run on the JS target using the given helpers `h`.
fn TestEnv::build_js_env_with(
  self : TestEnv,
  h : @cf_sys.JsValue,
  scope_token : @cf_sys.JsValue,
  als_token : @cf_sys.JsValue,
) -> @cf_sys.JsValue {
  let sql_cb = fn(query : String, params_json : String) {
    let parsed = @workers.parse_json(params_json) catch { _ => Json::null() }
    let params = env_json_array(parsed)
    match self.call_sql_mock(query, params) {
      Some(rows) => @cf_sys.json_to_js_value(Json::array(rows))
      None => @cf_sys.js_null()
    }
  }
  let fetch_cb = fn(
    url : String,
    http_method : String,
    headers_json : String,
    body : Bytes,
  ) {
    let parsed_headers = @workers.parse_json(headers_json) catch {
      _ => Json::null()
    }
    let headers = env_json_pairs(parsed_headers)
    let (status, resp_headers, resp_body) = self.call_fetch_mock(
      url, http_method, headers, body,
    )
    js_make_fetch_result(status, js_pairs_json_string(resp_headers), resp_body)
  }
  js_build_test_env(
    h,
    self.to_js_spec_json(),
    sql_cb,
    fetch_cb,
    scope_token,
    als_token,
  )
}

///|
fn TestEnv::build_js_env(
  self : TestEnv,
  scope_token : @cf_sys.JsValue,
  als_token : @cf_sys.JsValue,
) -> @cf_sys.JsValue {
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
  work : async (@workers.Env, @workers.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let h = js_helpers()
  let start_err = js_check_can_start_sync(h)
  if start_err.length() > 0 {
    raise @cf_sys.CfError::from_message(start_err)
  }
  let completed : Ref[Bool] = { val: false, }
  let work_err : Ref[Error?] = { val: None, }
  let err_msg : Ref[String?] = { val: None, }
  let ctx_ref : Ref[@cf_sys.JsValue?] = { val: None, }
  let build_scope = fn(
    scope_token : @cf_sys.JsValue,
    als_token : @cf_sys.JsValue,
  ) -> @cf_sys.JsValue {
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
      let env = @workers.Env::from_js(js_env)
      let ctx = @workers.ExecutionContext::from_js(ctx_js)
      @workers.run_async(async fn() noraise {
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
    Some(msg) => raise @cf_sys.CfError::from_message(msg)
    None => ()
  }
  match ctx_ref.val {
    Some(ctx_js) => {
      let bg_err = js_pending_first_error(ctx_js)
      if bg_err.length() > 0 {
        raise @cf_sys.CfError::from_message(bg_err)
      }
      let pending = js_pending_unresolved(ctx_js)
      if !completed.val || pending > 0 {
        raise @cf_sys.CfError::from_message(
          "TestEnv::run detected unresolved async work (a native Promise or ctx.wait_until suspended the task). Use TestEnv::run_async for genuinely async test blocks.",
        )
      }
    }
    None =>
      if !completed.val {
        raise @cf_sys.CfError::from_message(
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
///   whereas global-resolving adapters (`@http.fetch`, `@cf_sys.caches()`)
///   resolve the restored process globals once teardown finishes.
pub async fn TestEnv::run_async(
  self : TestEnv,
  work : async (@workers.Env, @workers.ExecutionContext) -> Unit raise Error,
) -> Unit raise Error {
  let h = js_helpers()
  let start_err = js_check_can_start_async(h)
  if start_err.length() > 0 {
    raise @cf_sys.CfError::from_message(start_err)
  }
  let work_err : Ref[Error?] = { val: None, }
  let build_scope = fn(
    scope_token : @cf_sys.JsValue,
    als_token : @cf_sys.JsValue,
  ) -> @cf_sys.JsValue {
    let js_env = self.build_js_env(scope_token, als_token)
    let ctx_js = js_make_test_ctx(h, scope_token, als_token)
    js_env_attach_ctx(js_env, ctx_js)
    js_make_scope_pair(js_env, ctx_js)
  }
  let start_work = fn(
    js_env : @cf_sys.JsValue,
    ctx_js : @cf_sys.JsValue,
    on_done : (Bool) -> Unit,
  ) {
    let env = @workers.Env::from_js(js_env)
    let ctx = @workers.ExecutionContext::from_js(ctx_js)
    @workers.run_async(async fn() noraise {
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
  let _ = @cf_sys.await_promise(
    @cf_sys.JsPromise::from_js_value(
      js_run_async_scope(h, build_scope, start_work, fn(extracted) {
        self.load_js_state_json(extracted)
      }),
    ),
  )
  match work_err.val {
    Some(e) => raise e
    None => ()
  }
}

///|
/// Construct a real `@workers.DurableObjectContext` for this TestEnv on the
/// JS target, backed by the mock DO storage created from `env`. The returned
/// context must be used inside a surrounding `run` / `run_async` scope so its
/// storage ops hit the installed mock host.
pub fn TestEnv::do_context(
  self : TestEnv,
  env : @workers.Env,
  do_id : String,
  class_name~ : String = "TestDO",
  do_name~ : String? = None,
) -> @workers.DurableObjectContext {
  let _ = self
  let do_name_js = match do_name {
    Some(n) => @cf_sys.js_from_string(n)
    None => @cf_sys.js_undefined()
  }
  let state = js_make_do_state(env.raw_js(), do_id, do_name_js)
  @workers.DurableObjectContext::from_js_state(class_name, state)
}

///|
/// Dispatch a single HTTP request through a Worker handler using this TestEnv.
pub fn TestEnv::dispatch_request(
  self : TestEnv,
  handler : async (@http.Request, @workers.Env, @workers.ExecutionContext) -> @http.Response raise Error,
  req : @http.Request,
) -> @http.Response raise Error {
  let response : Ref[@http.Response?] = { val: None, }
  self.run(async fn(env, ctx) {
    let resp = handler(req, env, ctx)
    response.val = Some(resp)
  })
  match response.val {
    Some(resp) => resp
    None =>
      raise @cf_sys.CfError::from_message(
        "TestEnv handler did not return a response",
      )
  }
}
