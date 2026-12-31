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
fn js_globals_clean() -> Bool {
  js_globals_clean_raw()
}

///|
extern "js" fn js_sync_promise_probe_raw(h : @cf_sys.JsValue) -> String =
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
fn js_sync_promise_probe() -> String {
  js_sync_promise_probe_raw(js_helpers())
}

///|
priv struct TestKv {
  storage : @bindings.DurableObjectStorage
}

///|
fn test_kv(te : TestEnv, env : @runtime.Env, do_id : String) -> TestKv {
  let do_ctx = te.do_context(env, do_id)
  { storage: do_ctx.storage, }
}

///|
async fn TestKv::put(
  self : TestKv,
  key : String,
  value : String,
) -> Unit raise @runtime.HostError {
  self.storage.put(key, Json::string(value))
}

///|
async fn TestKv::get(
  self : TestKv,
  key : String,
) -> String? raise @runtime.HostError {
  match self.storage.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn test_kv_get(te : TestEnv, key : String) -> String? {
  match te.do_storage_get("KV", key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
extern "js" fn wb_js_raw_throw(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }

///|
extern "js" fn wb_js_delay_ms(ms : Int32) -> @cf_sys.JsValue =
  #| (ms) => new Promise((r) => setTimeout(() => r(undefined), ms))

///|
extern "js" fn wb_js_rejected_promise(msg : String) -> @cf_sys.JsValue =
  #| (msg) => Promise.reject(new Error(msg))

///|
extern "js" fn wb_js_env_active_ctx_wait_until(
  env : @cf_sys.JsValue,
  p : @cf_sys.JsValue,
) -> Unit =
  #| (env, p) => { env.__mf_active_ctx.waitUntil(p); }

///|
extern "js" fn wb_js_install_accessor_fetch_and_throwing_caches() -> @cf_sys.JsValue =
  #| () => {
  #|   const save = (name) => (Object.prototype.hasOwnProperty.call(globalThis, name)
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, name) }
  #|     : { had: false, desc: null });
  #|   const savedFetch = save("fetch");
  #|   const savedCaches = save("caches");
  #|   const savedHelper = save("__mf_test");
  #|   const sentinelFetch = () => "original-fetch";
  #|   let backing = sentinelFetch;
  #|   let setterCalls = 0;
  #|   Object.defineProperty(globalThis, "fetch", {
  #|     configurable: true,
  #|     enumerable: true,
  #|     get() { return backing; },
  #|     set(v) { setterCalls += 1; backing = v; },
  #|   });
  #|   Object.defineProperty(globalThis, "caches", {
  #|     configurable: true,
  #|     enumerable: true,
  #|     get() { return "original-caches"; },
  #|     set() { setterCalls += 1; throw new Error("caches setter must not be called"); },
  #|   });
  #|   const preExistingHelper = { marker: 42 };
  #|   globalThis.__mf_test = preExistingHelper;
  #|   return {
  #|     checkAndRestore() {
  #|       const fetchOk = globalThis.fetch === sentinelFetch && backing === sentinelFetch;
  #|       const cachesOk = globalThis.caches === "original-caches";
  #|       const helperOk = globalThis.__mf_test === preExistingHelper && globalThis.__mf_test.marker === 42;
  #|       const settersZero = setterCalls === 0;
  #|       const restore = (name, saved) => {
  #|         if (saved.had) Object.defineProperty(globalThis, name, saved.desc);
  #|         else delete globalThis[name];
  #|       };
  #|       restore("fetch", savedFetch);
  #|       restore("caches", savedCaches);
  #|       restore("__mf_test", savedHelper);
  #|       return JSON.stringify({ fetchOk, cachesOk, helperOk, settersZero });
  #|     },
  #|   };
  #| }

///|
extern "js" fn wb_js_check_and_restore_probe(probe : @cf_sys.JsValue) -> String =
  #| (probe) => probe.checkAndRestore()

///|
extern "js" fn wb_js_probe_abandoned_sync_promise(h : @cf_sys.JsValue) -> Bool =
  #| (H) => {
  #|   const token = { cancelled: false };
  #|   const SyncPromise = H.makeSyncPromise(token);
  #|   let trigger = null;
  #|   const pendingThenable = { then(ok) { trigger = ok; } };
  #|   let callbackRan = false;
  #|   SyncPromise.resolve(pendingThenable).then(() => { callbackRan = true; });
  #|   token.cancelled = true;
  #|   if (typeof trigger === "function") trigger("late");
  #|   return !callbackRan;
  #| }

///|
extern "js" fn wb_js_promise_all_two(
  a : @cf_sys.JsValue,
  b : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (a, b) => Promise.all([a, b])

///|
extern "js" fn wb_js_fetch_returns_promise_check() -> Bool =
  #| () => {
  #|   const p = globalThis.fetch("https://example.com/p");
  #|   return Boolean(p && typeof p.then === "function");
  #| }

///|
test "TestEnv accessor-backed fetch, throwing caches setter, and pre-existing __mf_test preserved (js)" {
  let probe = wb_js_install_accessor_fetch_and_throwing_caches()
  let env = TestEnv::new()
    .with_do_storage("KV")
    .with_fetch_mock(fn(_url, _m, _h, _b) {
      (200, [], @runtime.encode_utf8("mocked"))
    })
  let sync_fetch_body : Ref[String] = { val: "", }
  env.run(async fn(_env, _ctx) {
    let resp = @bindings.fetch("https://example.com/a") catch {
      _ => @http.Response::new(b"", status=0)
    }
    sync_fetch_body.val = resp.read_text()
  })
  let summary = wb_js_check_and_restore_probe(probe)
  let parsed = @runtime.parse_json(summary) catch { _ => Json::null() }
  assert_eq(sync_fetch_body.val, "mocked")
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("fetchOk"), Some(Json::boolean(true)))
      assert_eq(obj.get("cachesOk"), Some(Json::boolean(true)))
      assert_eq(obj.get("helperOk"), Some(Json::boolean(true)))
      assert_eq(obj.get("settersZero"), Some(Json::boolean(true)))
    }
    _ => assert_true(false)
  }
  assert_eq(js_globals_clean(), true)
}

///|
test "TestEnv sync run rejected wait_until fails loudly and do_context leaves globals clean (js)" {
  let env1 = TestEnv::new().with_do_storage("do-sync")
  let sync_bg_failed : Ref[Bool] = { val: false, }
  let _ = env1.run(async fn(e, _ctx) {
    let do_ctx = env1.do_context(e, "do-sync")
    do_ctx.storage.put("a", Json::number(1.0)) catch {
      _ => ()
    }
    wb_js_env_active_ctx_wait_until(
      e.raw_js(),
      wb_js_rejected_promise("sync-bg-boom"),
    )
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("sync-bg-boom"))
      sync_bg_failed.val = true
    }
    _ => ()
  }
  assert_eq(sync_bg_failed.val, true)
  assert_eq(env1.do_storage_get("do-sync", "a"), Some(Json::number(1.0)))
  assert_eq(js_globals_clean(), true)
}

///|
test "TestEnv sync run gates abandoned continuations and rejects nested run_async (js)" {
  assert_eq(wb_js_probe_abandoned_sync_promise(js_helpers()), true)
  let env = TestEnv::new().with_do_storage("KV")
  let leaked_after_abort : Ref[Bool] = { val: false, }
  let unresolved_err : Ref[Bool] = { val: false, }
  let _ = env.run(async fn(e, _ctx) {
    let _ = @runtime.await_js(wb_js_delay_ms(1)) catch {
      _ => @cf_sys.js_undefined()
    }
    leaked_after_abort.val = true
    let ns = test_kv(env, e, "KV")
    ns.put("leaked", "bad") catch {
      _ => ()
    }
  }) catch {
    @runtime.HostError(_) => unresolved_err.val = true
    _ => ()
  }
  assert_eq(unresolved_err.val, true)
  assert_eq(leaked_after_abort.val, false)
  assert_eq(test_kv_get(env, "leaked"), None)
  assert_eq(js_globals_clean(), true)

  let env2 = TestEnv::new().with_do_storage("KV")
  let nested_rejected : Ref[Bool] = { val: false, }
  env.run(async fn(_e, _ctx) {
    env2.run_async(async fn(e2, _c2) {
      let _ = e2.var_opt("_") catch { _ => None }
    }) catch {
      @runtime.HostError(_) => nested_rejected.val = true
      _ => ()
    }
  })
  assert_eq(nested_rejected.val, true)
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv raw JS throws (sync and post-await) in run_async keep globals clean, extract mutations, and unlock scope (js)" {
  // 1. Synchronous raw JS throw inside run_async
  let env1 = TestEnv::new().with_do_storage("KV")
  let sync_threw : Ref[Bool] = { val: false, }
  env1.run_async(async fn(e, _ctx) {
    wb_js_raw_throw("sync-raw-boom")
    let _ = e.var_opt("_") catch { _ => None }
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("sync-raw-boom"))
      sync_threw.val = true
    }
    _ => ()
  }
  assert_eq(sync_threw.val, true)
  assert_eq(js_globals_clean(), true)

  // 2. Post-await raw JS throw after KV write: mutation MUST be extracted,
  //    globals MUST be clean, and scope lock MUST be unlocked!
  let env2 = TestEnv::new().with_do_storage("KV")
  let async_threw : Ref[Bool] = { val: false, }
  env2.run_async(async fn(env, _ctx) {
    let ns = test_kv(env2, env, "KV")
    ns.put("written", "before-throw") catch {
      _ => ()
    }
    wb_js_raw_throw("post-await-raw-boom")
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("post-await-raw-boom"))
      async_threw.val = true
    }
    _ => ()
  }
  assert_eq(async_threw.val, true)
  assert_eq(js_globals_clean(), true)
  assert_eq(test_kv_get(env2, "written"), Some("before-throw"))

  // 3. Subsequent run_async must run immediately (lock was released!)
  let follow_up : Ref[String?] = { val: None, }
  env2.run_async(async fn(env, _ctx) {
    let ns = test_kv(env2, env, "KV")
    follow_up.val = ns.get("written") catch { _ => None }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(follow_up.val, Some("before-throw"))
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv do_context leaves globals clean and drains delayed DO wait_until (js)" {
  let test_env = TestEnv::new().with_do_storage("do-bg")
  test_env.run_async(async fn(env, _ctx) {
    let _ = env.var_opt("_") catch { _ => None }
    let do_ctx = test_env.do_context(env, "do-bg")
    do_ctx.wait_until(async fn() noraise {
      let _ = @runtime.await_js(wb_js_delay_ms(10)) catch {
        _ => @cf_sys.js_undefined()
      }
      do_ctx.storage.put("delayed", Json::string("from-do-wait-until")) catch {
        _ => ()
      }
    })
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(
    test_env.do_storage_get("do-bg", "delayed"),
    Some(Json::string("from-do-wait-until")),
  )
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv early wait_until rejection in run_async is caught cleanly (js)" {
  // wait_until rejects BEFORE foreground delay completes ->
  // must NOT trigger unhandledRejection and MUST surface error on drain!
  let env2 = TestEnv::new().with_do_storage("KV")
  let async_bg_failed : Ref[Bool] = { val: false, }
  env2.run_async(async fn(env, _ctx) {
    wb_js_env_active_ctx_wait_until(
      env.raw_js(),
      wb_js_rejected_promise("early-async-bg-boom"),
    )
    let _ = @runtime.await_js(wb_js_delay_ms(10)) catch {
      _ => @cf_sys.js_undefined()
    }
    let ns = test_kv(env2, env, "KV")
    ns.put("fg", "done") catch {
      _ => ()
    }
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("early-async-bg-boom"))
      async_bg_failed.val = true
    }
    _ => ()
  }
  assert_eq(async_bg_failed.val, true)
  assert_eq(test_kv_get(env2, "fg"), Some("done"))
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv concurrent sibling run_async scopes serialize cleanly (js)" {
  let env1 = TestEnv::new().with_fetch_mock(fn(_u, _m, _h, _b) {
    (200, [], @runtime.encode_utf8("one"))
  })
  let env2 = TestEnv::new().with_fetch_mock(fn(_u, _m, _h, _b) {
    (200, [], @runtime.encode_utf8("two"))
  })
  let got1 : Ref[String] = { val: "", }
  let got2 : Ref[String] = { val: "", }
  let clean1 : Ref[Bool] = { val: false, }
  let clean2 : Ref[Bool] = { val: false, }
  let p1 = @runtime.run_js_promise(async fn() {
    env1.run_async(async fn(_e, _c) {
      let _ = @runtime.await_js(wb_js_delay_ms(10)) catch {
        _ => @cf_sys.js_undefined()
      }
      let resp = @bindings.fetch("https://example.com/1") catch {
        _ => @http.Response::new(b"", status=0)
      }
      got1.val = resp.read_text()
    })
    clean1.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let p2 = @runtime.run_js_promise(async fn() {
    env2.run_async(async fn(_e, _c) {
      let _ = @runtime.await_js(wb_js_delay_ms(5)) catch {
        _ => @cf_sys.js_undefined()
      }
      let resp = @bindings.fetch("https://example.com/2") catch {
        _ => @http.Response::new(b"", status=0)
      }
      got2.val = resp.read_text()
    })
    clean2.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let _ = @runtime.await_js(wb_js_promise_all_two(p1, p2)) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_eq(got1.val, "one")
  assert_eq(got2.val, "two")
  assert_eq(clean1.val, true)
  assert_eq(clean2.val, true)
}

///|
async test "TestEnv fetch mock returns Promise (js)" {
  let env = TestEnv::new().with_fetch_mock(fn(_u, _m, _h, _b) {
    (200, [], b"ok")
  })
  let fetch_is_promise : Ref[Bool] = { val: false, }
  env.run_async(async fn(_e, _ctx) {
    fetch_is_promise.val = wb_js_fetch_returns_promise_check()
    let _ = @bindings.fetch("https://example.com") catch {
      _ => @http.Response::new(b"", status=0)
    }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(fetch_is_promise.val, true)
  assert_eq(js_globals_clean(), true)
} ///|

///|
extern "js" fn wb_js_async_depth(h : @cf_sys.JsValue) -> Int32 =
  #| (H) => H.asyncDepth | 0

///|
extern "js" fn wb_js_sync_depth(h : @cf_sys.JsValue) -> Int32 =
  #| (H) => H.syncDepth | 0

///|
extern "js" fn wb_js_probe_sync_promise_cycles_and_iterables(
  h : @cf_sys.JsValue,
) -> String =
  #| (H) => {
  #|   const SyncPromise = H.makeSyncPromise(null);
  #|   let selfCycleType = "";
  #|   let selfCycleMsg = "";
  #|   let resolveSelf = null;
  #|   const pSelf = new SyncPromise((res) => { resolveSelf = res; });
  #|   resolveSelf(pSelf);
  #|   pSelf.catch((e) => {
  #|     selfCycleType = e ? e.name : "";
  #|     selfCycleMsg = e && e.message ? String(e.message) : String(e);
  #|   });
  #|   let foreignCycleType = "";
  #|   let foreignCycleMsg = "";
  #|   const cyclicThenable = { then(ok) { ok(cyclicThenable); } };
  #|   SyncPromise.resolve(cyclicThenable).catch((e) => {
  #|     foreignCycleType = e ? e.name : "";
  #|     foreignCycleMsg = e && e.message ? String(e.message) : String(e);
  #|   });
  #|   let allNonIterType = "";
  #|   SyncPromise.all(1).catch((e) => {
  #|     allNonIterType = e ? e.name : "";
  #|   });
  #|   let allSettledNonIterType = "";
  #|   SyncPromise.allSettled({}).catch((e) => {
  #|     allSettledNonIterType = e ? e.name : "";
  #|   });
  #|   return JSON.stringify({
  #|     selfCycleType,
  #|     selfCycleMsg,
  #|     foreignCycleType,
  #|     foreignCycleMsg,
  #|     allNonIterType,
  #|     allSettledNonIterType,
  #|   });
  #| }

///|
extern "js" fn wb_js_install_do_incarnation_probe() -> @cf_sys.JsValue =
  #| () => {
  #|   const save = (name) => (Object.prototype.hasOwnProperty.call(globalThis, name)
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, name) }
  #|     : { had: false, desc: null });
  #|   const savedInc = save("__mf_do_incarnations");
  #|   const savedNext = save("__mf_do_next_incarnation");
  #|   const originalMap = new WeakMap();
  #|   const sentinelObj = { tag: "sentinel" };
  #|   originalMap.set(sentinelObj, 999);
  #|   let counter = 17;
  #|   let setterCalls = 0;
  #|   Object.defineProperty(globalThis, "__mf_do_incarnations", {
  #|     value: originalMap,
  #|     configurable: true,
  #|     writable: true,
  #|     enumerable: false,
  #|   });
  #|   Object.defineProperty(globalThis, "__mf_do_next_incarnation", {
  #|     configurable: true,
  #|     enumerable: true,
  #|     get() { return counter; },
  #|     set(v) { setterCalls += 1; counter = v; throw new Error("incarnation setter must not be called"); },
  #|   });
  #|   return {
  #|     check() {
  #|       return JSON.stringify({
  #|         sameMap: globalThis.__mf_do_incarnations === originalMap,
  #|         sentinelIntact: originalMap.get(sentinelObj) === 999,
  #|         counterVal: globalThis.__mf_do_next_incarnation,
  #|         setterCalls,
  #|       });
  #|     },
  #|     restore() {
  #|       const restoreOne = (name, saved) => {
  #|         if (saved.had) Object.defineProperty(globalThis, name, saved.desc);
  #|         else delete globalThis[name];
  #|       };
  #|       restoreOne("__mf_do_incarnations", savedInc);
  #|       restoreOne("__mf_do_next_incarnation", savedNext);
  #|     },
  #|   };
  #| }

///|
extern "js" fn wb_js_probe_check(probe : @cf_sys.JsValue) -> String =
  #| (probe) => probe.check()

///|
extern "js" fn wb_js_probe_restore(probe : @cf_sys.JsValue) -> Unit =
  #| (probe) => { probe.restore(); }

///|
extern "js" fn wb_js_with_exclusive_lock(
  h : @cf_sys.JsValue,
  work : () -> @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (H, work) => (async () => {
  #|   const release = await H.acquireLock();
  #|   try {
  #|     return await work();
  #|   } finally {
  #|     H.NativePromise.resolve().then(release);
  #|   }
  #| })()

///|
extern "js" fn wb_js_set_als_null(h : @cf_sys.JsValue) -> Unit =
  #| (H) => { H.als = null; }

///|
extern "js" fn wb_js_install_fail_on_caches_define(
  h : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (H) => {
  #|   const origDefine = H.defineMockGlobal;
  #|   const savedFetch = Object.prototype.hasOwnProperty.call(globalThis, "fetch")
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, "fetch") }
  #|     : { had: false, desc: null };
  #|   const sentinelFetch = () => "rollback-sentinel";
  #|   Object.defineProperty(globalThis, "fetch", {
  #|     value: sentinelFetch,
  #|     configurable: true,
  #|     writable: true,
  #|     enumerable: true,
  #|   });
  #|   let directNonConfigErr = "";
  #|   try {
  #|     origDefine("__mf_do_incarnations", {}, {
  #|       had: true,
  #|       desc: { configurable: false, writable: false, value: {} },
  #|     });
  #|   } catch (e) {
  #|     directNonConfigErr = e && e.message ? String(e.message) : String(e);
  #|   }
  #|   H.defineMockGlobal = (name, value, saved) => {
  #|     if (name === "__mf_do_incarnations") {
  #|       throw new TypeError("Cannot mock non-configurable global '__mf_do_incarnations'");
  #|     }
  #|     return origDefine(name, value, saved);
  #|   };
  #|   return {
  #|     directNonConfigErr() { return directNonConfigErr; },
  #|     fetchIntact() { return globalThis.fetch === sentinelFetch; },
  #|     restore() {
  #|       H.defineMockGlobal = origDefine;
  #|       if (savedFetch.had) Object.defineProperty(globalThis, "fetch", savedFetch.desc);
  #|       else delete globalThis.fetch;
  #|     },
  #|   };
  #| }

///|
extern "js" fn wb_js_rollback_direct_err(probe : @cf_sys.JsValue) -> String =
  #| (probe) => probe.directNonConfigErr()

///|
extern "js" fn wb_js_rollback_fetch_intact(probe : @cf_sys.JsValue) -> Bool =
  #| (probe) => Boolean(probe.fetchIntact())

///|
extern "js" fn wb_js_check_without_als_probe(h : @cf_sys.JsValue) -> String =
  #| (H) => {
  #|   const prevDepth = H.asyncDepth;
  #|   H.asyncDepth = 1;
  #|   const msg = H.checkCanStartAsync();
  #|   H.asyncDepth = prevDepth;
  #|   return msg;
  #| }

///|
async test "TestEnv post-await ctx.wait_until and do_ctx.wait_until panics during foreground await do not deadlock and unblock sibling (js)" {
  // 1. Ordinary ctx.wait_until panics post-await at 5ms while foreground awaits 40ms
  let env1 = TestEnv::new().with_do_storage("KV")
  let env_sib1 = TestEnv::new().with_do_storage("KV")
  let err1 : Ref[String] = { val: "", }
  let clean1 : Ref[Bool] = { val: false, }
  let depth1 : Ref[Int32] = { val: -1, }
  let sib1_ok : Ref[Bool] = { val: false, }
  let sib1_clean : Ref[Bool] = { val: false, }
  let p1 = @runtime.run_js_promise(async fn() {
    env1.run_async(async fn(e, ctx) {
      let ns = test_kv(env1, e, "KV")
      ns.put("before", "saved1") catch {
        _ => ()
      }
      ctx.wait_until(async fn() noraise {
        let _ = @runtime.await_js(wb_js_delay_ms(5)) catch {
          _ => @cf_sys.js_undefined()
        }
        wb_js_raw_throw("ctx-bg-post-await-boom")
      })
      let _ = @runtime.await_js(wb_js_delay_ms(40)) catch {
        _ => @cf_sys.js_undefined()
      }
    }) catch {
      @runtime.HostError(msg) => err1.val = msg
      _ => ()
    }
    depth1.val = wb_js_async_depth(js_helpers())
    clean1.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let p_sib1 = @runtime.run_js_promise(async fn() {
    env_sib1.run_async(async fn(e, _ctx) {
      let ns = test_kv(env_sib1, e, "KV")
      ns.put("sib", "ok1") catch {
        _ => ()
      }
      sib1_ok.val = true
    }) catch {
      _ => ()
    }
    sib1_clean.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let _ = @runtime.await_js(wb_js_promise_all_two(p1, p_sib1)) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(err1.val.contains("ctx-bg-post-await-boom"))
  assert_eq(depth1.val, 0)
  assert_eq(clean1.val, true)
  assert_eq(sib1_ok.val, true)
  assert_eq(sib1_clean.val, true)
  assert_eq(test_kv_get(env1, "before"), Some("saved1"))
  assert_eq(test_kv_get(env_sib1, "sib"), Some("ok1"))

  // 2. Durable Object do_ctx.wait_until panics post-await at 5ms while foreground awaits 40ms
  let env2 = TestEnv::new().with_do_storage("do-panic")
  let env_sib2 = TestEnv::new().with_do_storage("KV")
  let err2 : Ref[String] = { val: "", }
  let clean2 : Ref[Bool] = { val: false, }
  let depth2 : Ref[Int32] = { val: -1, }
  let sib2_ok : Ref[Bool] = { val: false, }
  let sib2_clean : Ref[Bool] = { val: false, }
  let p2 = @runtime.run_js_promise(async fn() {
    env2.run_async(async fn(e, _ctx) {
      let do_ctx = env2.do_context(e, "do-panic")
      do_ctx.storage.put("k", Json::string("saved2")) catch {
        _ => ()
      }
      do_ctx.wait_until(async fn() noraise {
        let _ = @runtime.await_js(wb_js_delay_ms(5)) catch {
          _ => @cf_sys.js_undefined()
        }
        wb_js_raw_throw("do-bg-post-await-boom")
      })
      let _ = @runtime.await_js(wb_js_delay_ms(40)) catch {
        _ => @cf_sys.js_undefined()
      }
    }) catch {
      @runtime.HostError(msg) => err2.val = msg
      _ => ()
    }
    depth2.val = wb_js_async_depth(js_helpers())
    clean2.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let p_sib2 = @runtime.run_js_promise(async fn() {
    env_sib2.run_async(async fn(e, _ctx) {
      let ns = test_kv(env_sib2, e, "KV")
      ns.put("sib", "ok2") catch {
        _ => ()
      }
      sib2_ok.val = true
    }) catch {
      _ => ()
    }
    sib2_clean.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let _ = @runtime.await_js(wb_js_promise_all_two(p2, p_sib2)) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(err2.val.contains("do-bg-post-await-boom"))
  assert_eq(depth2.val, 0)
  assert_eq(clean2.val, true)
  assert_eq(sib2_ok.val, true)
  assert_eq(sib2_clean.val, true)
  assert_eq(env2.do_storage_get("do-panic", "k"), Some(Json::string("saved2")))
  assert_eq(test_kv_get(env_sib2, "sib"), Some("ok2"))
  // Let abandoned 40ms foreground timers settle cleanly before test finishes.
  let _ = @runtime.await_js(wb_js_delay_ms(50)) catch {
    _ => @cf_sys.js_undefined()
  }
}

///|
async test "TestEnv abandoned wait_until continuation cannot hit Scope 2 fetch mock (js)" {
  let env1 = TestEnv::new().with_fetch_mock(fn(_u, _m, _h, _b) {
    (200, [], @runtime.encode_utf8("scope1"))
  })
  let scope2_urls : Array[String] = []
  let env2 = TestEnv::new().with_fetch_mock(fn(url, _m, _h, _b) {
    scope2_urls.push(url)
    (200, [], @runtime.encode_utf8("scope2"))
  })
  let task2_resumed : Ref[Bool] = { val: false, }
  let stale_kv_err : Ref[String] = { val: "", }
  let scope1_env : Ref[@runtime.Env?] = { val: None, }
  let scope1_kv : Ref[TestKv?] = { val: None, }
  let scope1_err : Ref[String] = { val: "", }
  let scope1_clean : Ref[Bool] = { val: false, }
  let scope2_body : Ref[String] = { val: "", }
  let scope2_clean : Ref[Bool] = { val: false, }

  // Queue Scope 1 and Scope 2 back-to-back on the FIFO lock so Scope 2 is
  // guaranteed to own globalThis.fetch when Scope 1's abandoned task 2's timer fires.
  let p1 = @runtime.run_js_promise(async fn() {
    env1.with_do_storage("KV") |> ignore
    env1.run_async(async fn(e, ctx) {
      scope1_env.val = Some(e)
      scope1_kv.val = Some(test_kv(env1, e, "KV"))
      let _ = e.var_opt("_") catch { _ => None }
      // Task 1 panics during draining at 5ms
      ctx.wait_until(async fn() noraise {
        let _ = @runtime.await_js(wb_js_delay_ms(5)) catch {
          _ => @cf_sys.js_undefined()
        }
        wb_js_raw_throw("task1-drain-boom")
      })
      // Task 2 sleeps 25ms then attempts to call global fetch (now Scope 2's mock!)
      ctx.wait_until(async fn() noraise {
        let _ = @runtime.await_js(wb_js_delay_ms(25)) catch {
          _ => @cf_sys.js_undefined()
        }
        task2_resumed.val = true
        let _ = @bindings.fetch("https://example.com/leaked") catch {
          _ => @http.Response::new(b"", status=0)
        }
      })
    }) catch {
      @runtime.HostError(msg) => scope1_err.val = msg
      _ => ()
    }
    scope1_clean.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let p2 = @runtime.run_js_promise(async fn() {
    env2.run_async(async fn(_e, _ctx) {
      let _ = @runtime.await_js(wb_js_delay_ms(50)) catch {
        _ => @cf_sys.js_undefined()
      }
      match scope1_kv.val {
        Some(old_kv) => {
          let _ = old_kv.get("k") catch {
            @runtime.HostError(msg) => {
              stale_kv_err.val = msg
              None
            }
          }
        }
        None => ()
      }
      let resp = @bindings.fetch("https://example.com/legit") catch {
        _ => @http.Response::new(b"", status=0)
      }
      scope2_body.val = resp.read_text()
    }) catch {
      _ => ()
    }
    scope2_clean.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let _ = @runtime.await_js(wb_js_promise_all_two(p1, p2)) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(scope1_err.val.contains("task1-drain-boom"))
  assert_eq(scope1_clean.val, true)
  assert_eq(scope2_body.val, "scope2")
  assert_eq(scope2_urls, ["https://example.com/legit"])
  assert_eq(task2_resumed.val, false)
  assert_true(stale_kv_err.val.contains("abandoned continuation"))
  assert_eq(scope2_clean.val, true)
}

///|
async test "TestEnv concurrent run_async calls sharing the same TestEnv preserve all mutations (js)" {
  let shared = TestEnv::new().with_do_storage("KV")
  let call2_saw_a : Ref[String?] = { val: None, }
  let clean1 : Ref[Bool] = { val: false, }
  let clean2 : Ref[Bool] = { val: false, }
  let p1 = @runtime.run_js_promise(async fn() {
    shared.run_async(async fn(e, _ctx) {
      let _ = @runtime.await_js(wb_js_delay_ms(10)) catch {
        _ => @cf_sys.js_undefined()
      }
      let ns = test_kv(shared, e, "KV")
      ns.put("a", "first") catch {
        _ => ()
      }
    })
    clean1.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let p2 = @runtime.run_js_promise(async fn() {
    shared.run_async(async fn(e, _ctx) {
      let ns = test_kv(shared, e, "KV")
      call2_saw_a.val = ns.get("a") catch { _ => None }
      ns.put("b", "second") catch {
        _ => ()
      }
    })
    clean2.val = js_globals_clean()
    @cf_sys.js_undefined()
  })
  let _ = @runtime.await_js(wb_js_promise_all_two(p1, p2)) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_eq(call2_saw_a.val, Some("first"))
  assert_eq(test_kv_get(shared, "a"), Some("first"))
  assert_eq(test_kv_get(shared, "b"), Some("second"))
  assert_eq(clean1.val, true)
  assert_eq(clean2.val, true)
}

///|
async test "TestEnv missing AsyncLocalStorage fallback rejects nested run_async without deadlock (js)" {
  // Acquire the shared helper lock so our isolated H2 instance owns globalThis
  // exclusively without racing against other concurrent async tests.
  let check_msg : Ref[String] = { val: "", }
  let nested_err : Ref[String] = { val: "", }
  let depth_after : Ref[Int32] = { val: -1, }
  let clean_after : Ref[Bool] = { val: false, }
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() {
      @runtime.run_js_promise(async fn() {
        let h2 = js_create_test_helpers()
        wb_js_set_als_null(h2)
        check_msg.val = wb_js_check_without_als_probe(h2)
        let env1 = TestEnv::new().with_do_storage("KV")
        let env2 = TestEnv::new().with_do_storage("KV")
        let build_scope = fn(
          e : TestEnv,
          scope_token : @cf_sys.JsValue,
          als_token : @cf_sys.JsValue,
        ) {
          let js_env = e.build_js_env_with(h2, scope_token, als_token)
          let ctx_js = js_make_test_ctx(h2, scope_token, als_token)
          js_env_attach_ctx(js_env, ctx_js)
          js_make_scope_pair(js_env, ctx_js)
        }
        let _ = @runtime.await_js(
          js_run_async_scope(
            h2,
            fn(st, at) { build_scope(env1, st, at) },
            fn(_js_env, _ctx_js, on_done) {
              @runtime.run_async(async fn() noraise {
                let _ = @runtime.await_js(
                  js_run_async_scope(
                    h2,
                    fn(st, at) { build_scope(env2, st, at) },
                    fn(_e2, _c2, done2) { done2(false) },
                    fn(_) { () },
                  ),
                ) catch {
                  @runtime.HostError(msg) => {
                    nested_err.val = msg
                    @cf_sys.js_undefined()
                  }
                }
                on_done(false)
              })
            },
            fn(_) { () },
          ),
        ) catch {
          _ => @cf_sys.js_undefined()
        }
        depth_after.val = wb_js_async_depth(h2)
        clean_after.val = js_globals_clean()
        @cf_sys.js_undefined()
      })
    }),
  ) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(check_msg.val.contains("without AsyncLocalStorage"))
  assert_true(nested_err.val.contains("without AsyncLocalStorage"))
  assert_eq(depth_after.val, 0)
  assert_eq(clean_after.val, true)
}

///|
test "TestEnv preserves pre-existing DO incarnation WeakMap and accessor counter in sync run (js)" {
  let probe = wb_js_install_do_incarnation_probe()
  let env = TestEnv::new().with_do_storage("do-inc-sync")
  env.run(async fn(e, _ctx) {
    let do_ctx = env.do_context(e, "do-inc-sync")
    do_ctx.storage.put("k1", Json::string("sync")) catch {
      _ => ()
    }
  })
  let after_sync = wb_js_probe_check(probe)
  wb_js_probe_restore(probe)
  let parsed = @runtime.parse_json(after_sync) catch { _ => Json::null() }
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("sameMap"), Some(Json::boolean(true)))
      assert_eq(obj.get("sentinelIntact"), Some(Json::boolean(true)))
      assert_eq(obj.get("counterVal"), Some(Json::number(17.0)))
      assert_eq(obj.get("setterCalls"), Some(Json::number(0.0)))
    }
    _ => assert_true(false)
  }
  assert_eq(env.do_storage_get("do-inc-sync", "k1"), Some(Json::string("sync")))
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv preserves pre-existing DO incarnation WeakMap and accessor counter in run_async (js)" {
  let after_async : Ref[String] = { val: "", }
  let clean_after : Ref[Bool] = { val: false, }
  let env = TestEnv::new().with_do_storage("do-inc-async")
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() {
      @runtime.run_js_promise(async fn() {
        let probe = wb_js_install_do_incarnation_probe()
        let h2 = js_create_test_helpers()
        let _ = @runtime.await_js(
          js_run_async_scope(
            h2,
            fn(st, at) {
              let js_env = env.build_js_env_with(h2, st, at)
              let ctx_js = js_make_test_ctx(h2, st, at)
              js_env_attach_ctx(js_env, ctx_js)
              js_make_scope_pair(js_env, ctx_js)
            },
            fn(js_env, _ctx_js, on_done) {
              let e = @runtime.Env::from_js(js_env)
              @runtime.run_async(async fn() noraise {
                let do_ctx = env.do_context(e, "do-inc-async")
                do_ctx.storage.put("k2", Json::string("async")) catch {
                  _ => ()
                }
                on_done(false)
              })
            },
            fn(extracted) { env.load_js_state_json(extracted) },
          ),
        ) catch {
          _ => @cf_sys.js_undefined()
        }
        after_async.val = wb_js_probe_check(probe)
        wb_js_probe_restore(probe)
        clean_after.val = js_globals_clean()
        @cf_sys.js_undefined()
      })
    }),
  ) catch {
    _ => @cf_sys.js_undefined()
  }
  let parsed = @runtime.parse_json(after_async.val) catch { _ => Json::null() }
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("sameMap"), Some(Json::boolean(true)))
      assert_eq(obj.get("sentinelIntact"), Some(Json::boolean(true)))
      assert_eq(obj.get("counterVal"), Some(Json::number(17.0)))
      assert_eq(obj.get("setterCalls"), Some(Json::number(0.0)))
    }
    _ => assert_true(false)
  }
  assert_eq(
    env.do_storage_get("do-inc-async", "k2"),
    Some(Json::string("async")),
  )
  assert_eq(clean_after.val, true)
}

///|
test "TestEnv SyncPromise cycle detection and non-iterable all/allSettled reject with TypeError (js)" {
  let raw = wb_js_probe_sync_promise_cycles_and_iterables(js_helpers())
  let parsed = @runtime.parse_json(raw) catch { _ => Json::null() }
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("selfCycleType"), Some(Json::string("TypeError")))
      match obj.get("selfCycleMsg") {
        Some(String(s)) => assert_true(s.contains("Chaining cycle"))
        _ => assert_true(false)
      }
      assert_eq(obj.get("foreignCycleType"), Some(Json::string("TypeError")))
      match obj.get("foreignCycleMsg") {
        Some(String(s)) => assert_true(s.contains("Chaining cycle"))
        _ => assert_true(false)
      }
      assert_eq(obj.get("allNonIterType"), Some(Json::string("TypeError")))
      assert_eq(
        obj.get("allSettledNonIterType"),
        Some(Json::string("TypeError")),
      )
    }
    _ => assert_true(false)
  }
}

///|
test "TestEnv mid-install non-configurable global failure rolls back partial installs in sync run (js)" {
  let h = js_helpers()
  let probe = wb_js_install_fail_on_caches_define(h)
  let direct_err = wb_js_rollback_direct_err(probe)
  let env = TestEnv::new().with_do_storage("KV")
  let sync_err : Ref[String] = { val: "", }
  let _ = env.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
  }) catch {
    @runtime.HostError(msg) => sync_err.val = msg
    _ => ()
  }
  let fetch_ok_after_sync = wb_js_rollback_fetch_intact(probe)
  let sync_depth_after = wb_js_sync_depth(h)
  wb_js_probe_restore(probe)

  assert_true(direct_err.contains("Cannot mock non-configurable global"))
  assert_true(
    sync_err.val.contains(
      "Cannot mock non-configurable global '__mf_do_incarnations'",
    ),
  )
  assert_eq(fetch_ok_after_sync, true)
  assert_eq(sync_depth_after, 0)
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv mid-install non-configurable global failure rolls back partial installs and unlocks in run_async (js)" {
  let async_err : Ref[String] = { val: "", }
  let fetch_ok : Ref[Bool] = { val: false, }
  let depth_after : Ref[Int32] = { val: -1, }
  let follow_up_ok : Ref[Bool] = { val: false, }
  let clean_after : Ref[Bool] = { val: false, }
  let env = TestEnv::new().with_do_storage("KV")
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() {
      @runtime.run_js_promise(async fn() {
        let h2 = js_create_test_helpers()
        let probe = wb_js_install_fail_on_caches_define(h2)
        let build_scope = fn(st : @cf_sys.JsValue, at : @cf_sys.JsValue) {
          let js_env = env.build_js_env_with(h2, st, at)
          let ctx_js = js_make_test_ctx(h2, st, at)
          js_env_attach_ctx(js_env, ctx_js)
          js_make_scope_pair(js_env, ctx_js)
        }
        let _ = @runtime.await_js(
          js_run_async_scope(
            h2,
            build_scope,
            fn(_e, _c, on_done) { on_done(false) },
            fn(extracted) { env.load_js_state_json(extracted) },
          ),
        ) catch {
          @runtime.HostError(msg) => {
            async_err.val = msg
            @cf_sys.js_undefined()
          }
        }
        fetch_ok.val = wb_js_rollback_fetch_intact(probe)
        depth_after.val = wb_js_async_depth(h2)
        wb_js_probe_restore(probe)
        // Follow-up run on the same helper proves lock was cleanly released.
        let _ = @runtime.await_js(
          js_run_async_scope(
            h2,
            build_scope,
            fn(js_env, _c, on_done) {
              let e = @runtime.Env::from_js(js_env)
              @runtime.run_async(async fn() noraise {
                let ns = test_kv(env, e, "KV")
                ns.put("after", "rollback") catch {
                  _ => ()
                }
                follow_up_ok.val = true
                on_done(false)
              })
            },
            fn(extracted) { env.load_js_state_json(extracted) },
          ),
        ) catch {
          _ => @cf_sys.js_undefined()
        }
        clean_after.val = js_globals_clean()
        @cf_sys.js_undefined()
      })
    }),
  ) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(
    async_err.val.contains(
      "Cannot mock non-configurable global '__mf_do_incarnations'",
    ),
  )
  assert_eq(fetch_ok.val, true)
  assert_eq(depth_after.val, 0)
  assert_eq(follow_up_ok.val, true)
  assert_eq(test_kv_get(env, "after"), Some("rollback"))
  assert_eq(clean_after.val, true)
}

///|
async test "TestEnv nested run_async inside delayed wait_until (during drain) rejected without deadlock (js)" {
  let env1 = TestEnv::new().with_do_storage("KV")
  let env2 = TestEnv::new().with_do_storage("KV")
  let nested_err : Ref[String] = { val: "", }
  env1.run_async(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      let _ = @runtime.await_js(wb_js_delay_ms(10)) catch {
        _ => @cf_sys.js_undefined()
      }
      env2.run_async(async fn(e2, _c2) {
        let _ = e2.var_opt("_") catch { _ => None }
      }) catch {
        @runtime.HostError(msg) => nested_err.val = msg
        _ => ()
      }
    })
  }) catch {
    _ => assert_true(false)
  }
  let depth_after = wb_js_async_depth(js_helpers())
  let clean_after = js_globals_clean()
  assert_true(nested_err.val.contains("cannot be nested"))
  assert_eq(depth_after, 0)
  assert_eq(clean_after, true)
}

///|
extern "js" fn wb_js_process_listener_count(event : String) -> Int32 =
  #| (ev) => (typeof process !== "undefined" && typeof process.listenerCount === "function")
  #|   ? (process.listenerCount(ev) | 0)
  #|   : 0

///|
extern "js" fn wb_js_never_settling_promise() -> @cf_sys.JsValue =
  #| () => new Promise(() => {})

///|
extern "js" fn wb_js_install_counting_fetch_sentinel() -> @cf_sys.JsValue =
  #| () => {
  #|   const saved = Object.prototype.hasOwnProperty.call(globalThis, "fetch")
  #|     ? { had: true, desc: Object.getOwnPropertyDescriptor(globalThis, "fetch") }
  #|     : { had: false, desc: null };
  #|   let calls = 0;
  #|   const sentinel = () => {
  #|     calls += 1;
  #|     return Promise.resolve({
  #|       status: 200,
  #|       headers: { forEach() {} },
  #|       arrayBuffer: () => Promise.resolve(new Uint8Array(0).buffer),
  #|     });
  #|   };
  #|   Object.defineProperty(globalThis, "fetch", {
  #|     value: sentinel,
  #|     configurable: true,
  #|     writable: true,
  #|     enumerable: true,
  #|   });
  #|   return {
  #|     calls() { return calls | 0; },
  #|     hasDoInc() {
  #|       return ("__mf_do_incarnations" in globalThis) || ("__mf_do_next_incarnation" in globalThis);
  #|     },
  #|     restore() {
  #|       if (saved.had) Object.defineProperty(globalThis, "fetch", saved.desc);
  #|       else delete globalThis.fetch;
  #|     },
  #|   };
  #| }

///|
extern "js" fn wb_js_sentinel_calls(probe : @cf_sys.JsValue) -> Int32 =
  #| (p) => p.calls()

///|
extern "js" fn wb_js_sentinel_has_do_inc(probe : @cf_sys.JsValue) -> Bool =
  #| (p) => Boolean(p.hasDoInc())

///|
extern "js" fn wb_js_try_call_unit(f : () -> Unit) -> String =
  #| (f) => {
  #|   try {
  #|     f();
  #|     return "";
  #|   } catch (e) {
  #|     return e && e.message ? String(e.message) : String(e);
  #|   }
  #| }

///|
extern "js" fn wb_js_probe_sync_promise_oneshot_parity(
  h : @cf_sys.JsValue,
) -> String =
  #| (H) => {
  #|   const SyncPromise = H.makeSyncPromise(null);
  #|   // 1. Self-resolving one-shot thenable that deletes its own `.then` before resolving to itself.
  #|   const oneShot = {
  #|     tag: "self-ok",
  #|     then(ok) {
  #|       delete this.then;
  #|       ok(this);
  #|     },
  #|   };
  #|   let fulfilledSelf = false;
  #|   let rejectedSelf = "";
  #|   SyncPromise.resolve(oneShot).then(
  #|     (v) => { fulfilledSelf = (v === oneShot && v.tag === "self-ok"); },
  #|     (e) => { rejectedSelf = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   // 2. One-shot Symbol.iterator getter passed to SyncPromise.all and SyncPromise.allSettled.
  #|   const makeOneShotIterable = (vals) => {
  #|     let reads = 0;
  #|     return {
  #|       get [Symbol.iterator]() {
  #|         reads += 1;
  #|         if (reads > 1) throw new Error("Symbol.iterator read more than once");
  #|         return () => vals[Symbol.iterator]();
  #|       },
  #|       getReads() { return reads; },
  #|     };
  #|   };
  #|   const iterAll = makeOneShotIterable([SyncPromise.resolve(10), 20]);
  #|   let allVals = null;
  #|   let allErr = "";
  #|   SyncPromise.all(iterAll).then(
  #|     (v) => { allVals = v; },
  #|     (e) => { allErr = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   const iterSettled = makeOneShotIterable([SyncPromise.resolve(30), 40]);
  #|   let settledVals = null;
  #|   let settledErr = "";
  #|   SyncPromise.allSettled(iterSettled).then(
  #|     (v) => { settledVals = v.map((x) => x.value); },
  #|     (e) => { settledErr = e && e.message ? String(e.message) : String(e); },
  #|   );
  #|   return JSON.stringify({
  #|     fulfilledSelf,
  #|     rejectedSelf,
  #|     allVals,
  #|     allErr,
  #|     allReads: iterAll.getReads(),
  #|     settledVals,
  #|     settledErr,
  #|     settledReads: iterSettled.getReads(),
  #|   });
  #| }

///|
async test "TestEnv multiple post-await wait_until panics on same promise under strict rejections leave zero leaked listeners (js)" {
  let env = TestEnv::new().with_do_storage("KV")
  let err_msg : Ref[String] = { val: "", }
  let base_uncaught : Ref[Int32] = { val: -1, }
  let base_unhandled : Ref[Int32] = { val: -1, }
  let after_uncaught : Ref[Int32] = { val: -1, }
  let after_unhandled : Ref[Int32] = { val: -1, }
  let clean : Ref[Bool] = { val: false, }
  let depth : Ref[Int32] = { val: -1, }
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() -> @cf_sys.JsValue {
      base_uncaught.val = wb_js_process_listener_count("uncaughtException")
      base_unhandled.val = wb_js_process_listener_count("unhandledRejection")
      let h_iso = js_create_test_helpers()
      let build_iso = fn(st : @cf_sys.JsValue, at : @cf_sys.JsValue) {
        let js_env = env.build_js_env_with(h_iso, st, at)
        let ctx_js = js_make_test_ctx(h_iso, st, at)
        js_env_attach_ctx(js_env, ctx_js)
        js_make_scope_pair(js_env, ctx_js)
      }
      let start_iso = fn(
        js_env : @cf_sys.JsValue,
        ctx_js : @cf_sys.JsValue,
        on_done : (Bool) -> Unit,
      ) {
        let e = @runtime.Env::from_js(js_env)
        let ctx = @runtime.ExecutionContext::from_js(ctx_js)
        @runtime.run_async(async fn() noraise {
          let ns = test_kv(env, e, "KV")
          ns.put("k", "saved") catch {
            _ => ()
          }
          let shared = wb_js_delay_ms(5)
          ctx.wait_until(async fn() noraise {
            let _ = @runtime.await_js(shared) catch {
              _ => @cf_sys.js_undefined()
            }
            wb_js_raw_throw("multi-panic-one")
          })
          ctx.wait_until(async fn() noraise {
            let _ = @runtime.await_js(shared) catch {
              _ => @cf_sys.js_undefined()
            }
            wb_js_raw_throw("multi-panic-two")
          })
          let _ = @runtime.await_js(wb_js_delay_ms(40)) catch {
            _ => @cf_sys.js_undefined()
          }
          on_done(false)
        })
      }
      let p = js_run_async_scope(h_iso, build_iso, start_iso, fn(extracted) {
        env.load_js_state_json(extracted)
      })
      wb_js_promise_catch_str(p, fn(msg) { err_msg.val = msg }, fn() {
        clean.val = js_globals_clean()
        depth.val = wb_js_async_depth(h_iso)
        after_uncaught.val = wb_js_process_listener_count("uncaughtException")
        after_unhandled.val = wb_js_process_listener_count("unhandledRejection")
      })
    }),
  )
  // Wait past the abandoned 40ms foreground timer to ensure clean silence.
  let _ = @runtime.await_js(wb_js_delay_ms(50)) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(err_msg.val.contains("multi-panic-"))
  assert_eq(clean.val, true)
  assert_eq(depth.val, 0)
  assert_eq(test_kv_get(env, "k"), Some("saved"))
  assert_eq(after_uncaught.val, base_uncaught.val)
  assert_eq(after_unhandled.val, base_unhandled.val)
}

///|
async test "TestEnv abandoned wait_until cannot escape after teardown to call original fetch or recreate DO globals (js)" {
  let sentinel_calls : Ref[Int32] = { val: -1, }
  let has_do_inc : Ref[Bool] = { val: true, }
  let task2_ran : Ref[Bool] = { val: false, }
  let scope_err : Ref[String] = { val: "", }
  let stale_do_err : Ref[String] = { val: "", }
  let clean_after : Ref[Bool] = { val: false, }
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() {
      @runtime.run_js_promise(async fn() {
        let probe = wb_js_install_counting_fetch_sentinel()
        let h2 = js_create_test_helpers()
        let env = TestEnv::new()
          .with_do_storage("do-esc")
          .with_fetch_mock(fn(_u, _m, _h, _b) { (200, [], b"mock") })
        let stale_env_ref : Ref[@runtime.Env?] = { val: None, }
        let _ = @runtime.await_js(
          js_run_async_scope(
            h2,
            fn(st, at) {
              let js_env = env.build_js_env_with(h2, st, at)
              let ctx_js = js_make_test_ctx(h2, st, at)
              js_env_attach_ctx(js_env, ctx_js)
              js_make_scope_pair(js_env, ctx_js)
            },
            fn(js_env, ctx_js, on_done) {
              let e = @runtime.Env::from_js(js_env)
              let ctx = @runtime.ExecutionContext::from_js(ctx_js)
              stale_env_ref.val = Some(e)
              ctx.wait_until(async fn() noraise {
                let _ = @runtime.await_js(wb_js_delay_ms(5)) catch {
                  _ => @cf_sys.js_undefined()
                }
                wb_js_raw_throw("escape-panic-1")
              })
              ctx.wait_until(async fn() noraise {
                let _ = @runtime.await_js(wb_js_delay_ms(20)) catch {
                  _ => @cf_sys.js_undefined()
                }
                task2_ran.val = true
                let _ = @bindings.fetch(
                  "https://example.com/should-never-hit-real",
                ) catch {
                  _ => @http.Response::new(b"", status=0)
                }
                let _ = env.do_context(e, "do-esc")
              })
              on_done(false)
            },
            fn(extracted) { env.load_js_state_json(extracted) },
          ),
        ) catch {
          @runtime.HostError(msg) => {
            scope_err.val = msg
            @cf_sys.js_undefined()
          }
        }
        // Directly calling do_context on the stale env after teardown must throw
        // immediately without recreating __mf_do_incarnations.
        match stale_env_ref.val {
          Some(stale_e) =>
            stale_do_err.val = wb_js_try_call_unit(fn() {
              let _ = env.do_context(stale_e, "do-esc")
            })
          None => ()
        }
        // Wait past Task 2's 20ms timer to prove ScopedPromise dropped it.
        let _ = @runtime.await_js(wb_js_delay_ms(40)) catch {
          _ => @cf_sys.js_undefined()
        }
        sentinel_calls.val = wb_js_sentinel_calls(probe)
        has_do_inc.val = wb_js_sentinel_has_do_inc(probe)
        clean_after.val = js_globals_clean()
        wb_js_probe_restore(probe)
        @cf_sys.js_undefined()
      })
    }),
  ) catch {
    _ => @cf_sys.js_undefined()
  }
  assert_true(scope_err.val.contains("escape-panic-1"))
  assert_eq(task2_ran.val, false)
  assert_eq(sentinel_calls.val, 0)
  assert_true(stale_do_err.val.contains("abandoned continuation"))
  assert_eq(has_do_inc.val, false)
  assert_eq(clean_after.val, true)
}

///|
extern "js" fn wb_js_queue_microtask_throw(msg : String) -> Unit =
  #| (msg) => { queueMicrotask(() => { throw new Error(msg); }); }

///|
async test "TestEnv MoonBit foreground error skips wait_until drain without deadlock or masking (js)" {
  // 1. Foreground raises HostError("fg_boom") while a wait_until task never settles.
  let env1 = TestEnv::new().with_do_storage("KV")
  let err1 : Ref[String] = { val: "", }
  env1.run_async(async fn(e, _ctx) {
    let ns = test_kv(env1, e, "KV")
    ns.put("k1", "saved1") catch {
      _ => ()
    }
    wb_js_env_active_ctx_wait_until(e.raw_js(), wb_js_never_settling_promise())
    raise @runtime.HostError("fg_boom")
  }) catch {
    @runtime.HostError(msg) => err1.val = msg
    _ => ()
  }
  assert_eq(err1.val, "fg_boom")
  assert_eq(test_kv_get(env1, "k1"), Some("saved1"))
  assert_eq(js_globals_clean(), true)
  assert_eq(wb_js_async_depth(js_helpers()), 0)

  // 2. Foreground raises HostError("fg_boom") while a wait_until task rejects with "bg_err".
  let env2 = TestEnv::new().with_do_storage("KV")
  let err2 : Ref[String] = { val: "", }
  env2.run_async(async fn(e, _ctx) {
    let ns = test_kv(env2, e, "KV")
    ns.put("k2", "saved2") catch {
      _ => ()
    }
    wb_js_env_active_ctx_wait_until(
      e.raw_js(),
      wb_js_rejected_promise("bg_err"),
    )
    raise @runtime.HostError("fg_boom")
  }) catch {
    @runtime.HostError(msg) => err2.val = msg
    _ => ()
  }
  assert_eq(err2.val, "fg_boom")
  assert_eq(test_kv_get(env2, "k2"), Some("saved2"))
  assert_eq(js_globals_clean(), true)
  assert_eq(wb_js_async_depth(js_helpers()), 0)

  // 3. Foreground raises HostError("fg_boom") in the same microtask checkpoint
  //    as TWO queued raw microtask throws: unified checkpoint flush absorbs both
  //    without crashing under --unhandled-rejections=strict, preserves "fg_boom",
  //    and restores process listener counts to baseline before returning.
  //    Run under exclusive lock on `js_helpers()` using an isolated helper so
  //    sibling concurrent tests cannot skew process listener counts.
  let env3 = TestEnv::new().with_do_storage("KV")
  let err3 : Ref[String] = { val: "", }
  let base_uncaught : Ref[Int32] = { val: -1, }
  let base_unhandled : Ref[Int32] = { val: -1, }
  let after_uncaught : Ref[Int32] = { val: -1, }
  let after_unhandled : Ref[Int32] = { val: -1, }
  let clean3 : Ref[Bool] = { val: false, }
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() -> @cf_sys.JsValue {
      base_uncaught.val = wb_js_process_listener_count("uncaughtException")
      base_unhandled.val = wb_js_process_listener_count("unhandledRejection")
      let h_iso = js_create_test_helpers()
      let build_iso = fn(st : @cf_sys.JsValue, at : @cf_sys.JsValue) {
        let js_env = env3.build_js_env_with(h_iso, st, at)
        let ctx_js = js_make_test_ctx(h_iso, st, at)
        js_env_attach_ctx(js_env, ctx_js)
        js_make_scope_pair(js_env, ctx_js)
      }
      let start_iso = fn(
        js_env : @cf_sys.JsValue,
        _ctx_js : @cf_sys.JsValue,
        on_done : (Bool) -> Unit,
      ) {
        let e = @runtime.Env::from_js(js_env)
        @runtime.run_async(async fn() noraise {
          let mut failed = false
          try {
            let ns = test_kv(env3, e, "KV")
            ns.put("k3", "saved3") catch {
              _ => ()
            }
            wb_js_queue_microtask_throw("fg-race-panic-one")
            wb_js_queue_microtask_throw("fg-race-panic-two")
            raise @runtime.HostError("fg_boom")
          } catch {
            @runtime.HostError(msg) => {
              err3.val = msg
              failed = true
            }
          }
          on_done(failed)
        })
      }
      let p = js_run_async_scope(h_iso, build_iso, start_iso, fn(extracted) {
        env3.load_js_state_json(extracted)
      })
      wb_js_promise_finally_run(p, fn() {
        clean3.val = js_globals_clean()
        after_uncaught.val = wb_js_process_listener_count("uncaughtException")
        after_unhandled.val = wb_js_process_listener_count("unhandledRejection")
      })
    }),
  )
  assert_eq(err3.val, "fg_boom")
  assert_eq(test_kv_get(env3, "k3"), Some("saved3"))
  assert_eq(clean3.val, true)
  assert_eq(after_uncaught.val, base_uncaught.val)
  assert_eq(after_unhandled.val, base_unhandled.val)
}

///|
extern "js" fn wb_js_probe_sync_promise_iterator_strict(
  h : @cf_sys.JsValue,
) -> String =
  #| (h) => {
  #|   const SP = h.makeSyncPromise(null);
  #|   const out = {};
  #|   // 1. One-shot `next` getter: must be read ONCE and fulfill [42].
  #|   let nextReads = 0;
  #|   let idx = 0;
  #|   const oneShotIter = {
  #|     [Symbol.iterator]() {
  #|       return {
  #|         get next() {
  #|           nextReads++;
  #|           if (nextReads > 1) throw new Error("next read twice");
  #|           return function () {
  #|             if (idx++ === 0) return { value: 42, done: false };
  #|             return { value: undefined, done: true };
  #|           };
  #|         },
  #|       };
  #|     },
  #|   };
  #|   out.oneShotErr = "";
  #|   SP.all(oneShotIter).then(
  #|     (v) => { out.oneShotVals = v; },
  #|     (e) => { out.oneShotErr = String(e && e.message || e); },
  #|   );
  #|   out.oneShotNextReads = nextReads;
  #|   // 2. Primitive iterator result `42`: must reject with TypeError.
  #|   const primStepIter = {
  #|     [Symbol.iterator]() {
  #|       return { next() { return 42; } };
  #|     },
  #|   };
  #|   SP.all(primStepIter).then(
  #|     () => { out.primAllType = "fulfilled"; },
  #|     (e) => { out.primAllType = e instanceof TypeError ? "TypeError" : String(e); },
  #|   );
  #|   SP.allSettled(primStepIter).then(
  #|     () => { out.primSettledType = "fulfilled"; },
  #|     (e) => { out.primSettledType = e instanceof TypeError ? "TypeError" : String(e); },
  #|   );
  #|   // 3. Callable `next` shadowing `.call`: must invoke via Reflect.apply.
  #|   let callIdx = 0;
  #|   const nextCallable = function () {
  #|     if (callIdx++ === 0) return { value: 99, done: false };
  #|     return { value: undefined, done: true };
  #|   };
  #|   nextCallable.call = () => { throw new Error("shadowed .call invoked"); };
  #|   const shadowCallIter = { [Symbol.iterator]() { return { next: nextCallable }; } };
  #|   out.shadowCallErr = "";
  #|   SP.all(shadowCallIter).then(
  #|     (v) => { out.shadowCallVals = v; },
  #|     (e) => { out.shadowCallErr = String(e && e.message || e); },
  #|   );
  #|   return JSON.stringify(out);
  #| }

///|
test "TestEnv SyncPromise one-shot self-resolving thenable and strict iterator protocol parity (js)" {
  let raw = wb_js_probe_sync_promise_oneshot_parity(js_helpers())
  let parsed = @runtime.parse_json(raw) catch { _ => Json::null() }
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("fulfilledSelf"), Some(Json::boolean(true)))
      assert_eq(obj.get("rejectedSelf"), Some(Json::string("")))
      assert_eq(obj.get("allErr"), Some(Json::string("")))
      assert_eq(obj.get("allReads"), Some(Json::number(1.0)))
      assert_eq(
        obj.get("allVals"),
        Some(Json::array([Json::number(10.0), Json::number(20.0)])),
      )
      assert_eq(obj.get("settledErr"), Some(Json::string("")))
      assert_eq(obj.get("settledReads"), Some(Json::number(1.0)))
      assert_eq(
        obj.get("settledVals"),
        Some(Json::array([Json::number(30.0), Json::number(40.0)])),
      )
    }
    _ => assert_true(false)
  }
  let strict_raw = wb_js_probe_sync_promise_iterator_strict(js_helpers())
  let strict_parsed = @runtime.parse_json(strict_raw) catch {
    _ => Json::null()
  }
  match strict_parsed {
    Object(obj) => {
      assert_eq(obj.get("oneShotErr"), Some(Json::string("")))
      assert_eq(obj.get("oneShotNextReads"), Some(Json::number(1.0)))
      assert_eq(obj.get("oneShotVals"), Some(Json::array([Json::number(42.0)])))
      assert_eq(obj.get("primAllType"), Some(Json::string("TypeError")))
      assert_eq(obj.get("primSettledType"), Some(Json::string("TypeError")))
      assert_eq(obj.get("shadowCallErr"), Some(Json::string("")))
      assert_eq(
        obj.get("shadowCallVals"),
        Some(Json::array([Json::number(99.0)])),
      )
    }
    _ => assert_true(false)
  }
}

///|
extern "js" fn wb_js_queue_nested_microtask_throw(
  depth : Int32,
  msg : String,
) -> Unit =
  #| (depth, msg) => {
  #|   const step = (n) => {
  #|     if (n <= 1) {
  #|       queueMicrotask(() => { throw new Error(msg); });
  #|     } else {
  #|       queueMicrotask(() => step(n - 1));
  #|     }
  #|   };
  #|   step(depth | 0);
  #| }

///|

///|
extern "js" fn wb_js_floating_unhandled_reject(msg : String) -> Unit =
  #| (msg) => { void Promise.reject(new Error(msg)); }

///|
extern "js" fn wb_js_guard_handler_count(h : @cf_sys.JsValue) -> Int32 =
  #| (h) => (h && h._guardHandlers ? h._guardHandlers.size : -1) | 0

///|
extern "js" fn wb_js_guard_installed(h : @cf_sys.JsValue) -> Bool =
  #| (h) => Boolean(h && h._guardInstalled)

///|

///|
extern "js" fn wb_js_stub_set_immediate() -> @cf_sys.JsValue =
  #| () => {
  #|   const had = Object.prototype.hasOwnProperty.call(globalThis, "setImmediate");
  #|   const desc = had ? Object.getOwnPropertyDescriptor(globalThis, "setImmediate") : undefined;
  #|   Object.defineProperty(globalThis, "setImmediate", {
  #|     value: () => ({ unref() {} }),
  #|     writable: true,
  #|     enumerable: desc ? desc.enumerable : true,
  #|     configurable: true,
  #|   });
  #|   return { had, desc };
  #| }

///|
extern "js" fn wb_js_restore_set_immediate(saved : @cf_sys.JsValue) -> Unit =
  #| (saved) => {
  #|   if (saved && saved.had && saved.desc) {
  #|     Object.defineProperty(globalThis, "setImmediate", saved.desc);
  #|   } else {
  #|     delete globalThis.setImmediate;
  #|   }
  #| }

///|

///|
extern "js" fn wb_js_promise_catch_str(
  p : @cf_sys.JsValue,
  on_err : (String) -> Unit,
  on_finally : () -> Unit,
) -> @cf_sys.JsValue =
  #| (p, onErr, onFinally) =>
  #|   p.catch((e) => { onErr(e && e.message ? String(e.message) : String(e)); }).finally(onFinally)

///|
extern "js" fn wb_js_promise_finally_run(
  p : @cf_sys.JsValue,
  cleanup : () -> Unit,
) -> @cf_sys.JsValue =
  #| (p, cleanup) => p.finally(cleanup)

///|
extern "js" fn wb_js_promise_then_str(
  p : @cf_sys.JsValue,
  on_val : (String) -> Unit,
) -> @cf_sys.JsValue =
  #| (p, onVal) => p.then((s) => { onVal(String(s)); })

///|

///|
extern "js" fn wb_js_install_fail_on_next_inc(
  h : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (H) => {
  #|   const orig = H.defineMockGlobal;
  #|   H.defineMockGlobal = (name, val, saved) => {
  #|     if (name === "__mf_do_next_incarnation") {
  #|       throw new TypeError("Cannot redefine property: __mf_do_next_incarnation");
  #|     }
  #|     return orig(name, val, saved);
  #|   };
  #|   return () => { H.defineMockGlobal = orig; };
  #| }

///|
extern "js" fn wb_js_scoped_qm_token_count(h : @cf_sys.JsValue) -> Int32 =
  #| (h) => (h && h._scopedQmTokens ? h._scopedQmTokens.size : -1) | 0

///|
extern "js" fn wb_js_run_thunk(f : @cf_sys.JsValue) -> Unit =
  #| (f) => { if (typeof f === "function") f(); }

///|
extern "js" fn wb_js_probe_unscoped_qm_and_rethrow(
  h : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (H) => (async () => {
  #|   // 1. Verify unscoped queueMicrotask preserves a caller's pre-existing mock
  #|   //    while a scoped run_async wrapper is installed.
  #|   const hadQm = Object.prototype.hasOwnProperty.call(globalThis, "queueMicrotask");
  #|   const qmDesc = hadQm ? Object.getOwnPropertyDescriptor(globalThis, "queueMicrotask") : undefined;
  #|   let mockCalls = 0;
  #|   const queued = [];
  #|   Object.defineProperty(globalThis, "queueMicrotask", {
  #|     value: (fn) => { mockCalls++; queued.push(fn); },
  #|     writable: true,
  #|     enumerable: qmDesc ? qmDesc.enumerable : true,
  #|     configurable: true,
  #|   });
  #|   const tok = { kind: "probe", id: 999999 };
  #|   let unscopedRan = false;
  #|   try {
  #|     H._registerScopedQm(tok);
  #|     // Called outside ALS -> must delegate to the caller's mock, NOT native queueMicrotask.
  #|     globalThis.queueMicrotask(() => { unscopedRan = true; });
  #|   } finally {
  #|     H._unregisterScopedQm(tok);
  #|     if (hadQm && qmDesc) Object.defineProperty(globalThis, "queueMicrotask", qmDesc);
  #|     else delete globalThis.queueMicrotask;
  #|   }
  #|   return JSON.stringify({ mockCalls, queuedLen: queued.length, unscopedRan });
  #| })()

///|
async test "TestEnv continuous exception guard covers nested microtask throws and floating rejections across teardown (js)" {
  // 1-deep through 8-deep nested queueMicrotask throws must never crash Node
  // (including Node 22.23.3) under --unhandled-rejections=strict and must all
  // surface as errors with clean globals upon return.
  for depth in [1, 3, 4, 5, 6, 8] {
    let env = TestEnv::new().with_do_storage("KV")
    let err_msg : Ref[String] = { val: "", }
    env.run_async(async fn(e, _ctx) {
      let ns = test_kv(env, e, "KV")
      ns.put("k", "saved") catch {
        _ => ()
      }
      wb_js_queue_nested_microtask_throw(depth, "nested-guard-gap-\{depth}")
    }) catch {
      @runtime.HostError(msg) => err_msg.val = msg
      _ => ()
    }
    let clean = js_globals_clean()
    assert_eq(test_kv_get(env, "k"), Some("saved"))
    assert_eq(clean, true)
    assert_true(err_msg.val.contains("nested-guard-gap-\{depth}"))
  }

  // Foreground HostError combined with a 4-deep nested queueMicrotask throw
  // must preserve the foreground error without crashing Node 22.23.3.
  let env_fg_deep = TestEnv::new().with_do_storage("KV")
  let fg_deep_msg : Ref[String] = { val: "", }
  env_fg_deep.run_async(async fn(e, _ctx) {
    let ns = test_kv(env_fg_deep, e, "KV")
    ns.put("k", "saved-fg-deep") catch {
      _ => ()
    }
    wb_js_queue_nested_microtask_throw(4, "fg-deep-nested-boom")
    raise @runtime.HostError("fg_deep_primary")
  }) catch {
    @runtime.HostError(msg) => fg_deep_msg.val = msg
    _ => ()
  }
  assert_eq(fg_deep_msg.val, "fg_deep_primary")
  assert_eq(test_kv_get(env_fg_deep, "k"), Some("saved-fg-deep"))
  assert_eq(js_globals_clean(), true)

  // A floating unawaited Promise.reject() during otherwise successful work
  // must surface as an error instead of being silently swallowed.
  let env_rej = TestEnv::new().with_do_storage("KV")
  let rej_msg : Ref[String] = { val: "", }
  env_rej.run_async(async fn(e, _ctx) {
    let ns = test_kv(env_rej, e, "KV")
    ns.put("k", "saved-rej") catch {
      _ => ()
    }
    wb_js_floating_unhandled_reject("floating-unhandled-boom")
  }) catch {
    @runtime.HostError(msg) => rej_msg.val = msg
    _ => ()
  }
  let clean_rej = js_globals_clean()
  assert_eq(test_kv_get(env_rej, "k"), Some("saved-rej"))
  assert_eq(clean_rej, true)
  assert_true(rej_msg.val.contains("floating-unhandled-boom"))

  // Acquire exclusive lock on `js_helpers()` before mutating `globalThis` or
  // running a private isolated helper so concurrent sibling async tests never
  // race on shared globals or stubbed `setImmediate`.
  let iso_env = TestEnv::new().with_do_storage("KV")
  let iso_ran : Ref[Bool] = { val: false, }
  let iso_guard_count : Ref[Int32] = { val: -1, }
  let iso_guard_installed : Ref[Bool] = { val: true, }
  let iso_clean_after : Ref[Bool] = { val: false, }
  let iso_unscoped_qm_json : Ref[String] = { val: "", }
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() -> @cf_sys.JsValue {
      // Stub `setImmediate` BEFORE creating `h_iso` to verify eager module-load
      // timer capture prevents pre-init stubs from poisoning or deadlocking
      // `_scheduleRefMacrotask` / `_scheduleDeferred`.
      let orig_si = wb_js_stub_set_immediate()
      let h_iso = js_create_test_helpers()
      let build_iso = fn(st : @cf_sys.JsValue, at : @cf_sys.JsValue) {
        let js_env = iso_env.build_js_env_with(h_iso, st, at)
        let ctx_js = js_make_test_ctx(h_iso, st, at)
        js_env_attach_ctx(js_env, ctx_js)
        js_make_scope_pair(js_env, ctx_js)
      }
      let start_iso = fn(
        js_env : @cf_sys.JsValue,
        _ctx_js : @cf_sys.JsValue,
        on_done : (Bool) -> Unit,
      ) {
        let e = @runtime.Env::from_js(js_env)
        @runtime.run_async(async fn() noraise {
          let ns = test_kv(iso_env, e, "KV")
          ns.put("iso", "ok") catch {
            _ => ()
          }
          iso_ran.val = true
          on_done(false)
        })
      }
      let p = js_run_async_scope(h_iso, build_iso, start_iso, fn(extracted) {
        iso_env.load_js_state_json(extracted)
      })
      wb_js_promise_finally_run(p, fn() {
        wb_js_restore_set_immediate(orig_si)
        iso_guard_count.val = wb_js_guard_handler_count(h_iso)
        iso_guard_installed.val = wb_js_guard_installed(h_iso)
        iso_clean_after.val = js_globals_clean()
      })
    }),
  )
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() -> @cf_sys.JsValue {
      let h_iso2 = js_create_test_helpers()
      let p2 = wb_js_probe_unscoped_qm_and_rethrow(h_iso2)
      wb_js_promise_then_str(p2, fn(s) { iso_unscoped_qm_json.val = s })
    }),
  )
  // Verify partial-install failure (throwing on `__mf_do_next_incarnation`)
  // never leaks `_scopedQm`, `_guardHandlers`, or `asyncDepth`.
  let partial_threw : Ref[Bool] = { val: false, }
  let partial_qm_tokens : Ref[Int32] = { val: -1, }
  let partial_clean : Ref[Bool] = { val: false, }
  let partial_depth : Ref[Int32] = { val: -1, }
  let _ = @runtime.await_js(
    wb_js_with_exclusive_lock(js_helpers(), fn() -> @cf_sys.JsValue {
      let h_iso3 = js_create_test_helpers()
      let restore_def = wb_js_install_fail_on_next_inc(h_iso3)
      let p3_env = TestEnv::new().with_do_storage("KV")
      let build_p3 = fn(st : @cf_sys.JsValue, at : @cf_sys.JsValue) {
        let js_env = p3_env.build_js_env_with(h_iso3, st, at)
        let ctx_js = js_make_test_ctx(h_iso3, st, at)
        js_env_attach_ctx(js_env, ctx_js)
        js_make_scope_pair(js_env, ctx_js)
      }
      let start_p3 = fn(
        _js_env : @cf_sys.JsValue,
        _ctx_js : @cf_sys.JsValue,
        on_done : (Bool) -> Unit,
      ) {
        on_done(false)
      }
      let p3 = js_run_async_scope(h_iso3, build_p3, start_p3, fn(extracted) {
        p3_env.load_js_state_json(extracted)
      })
      wb_js_promise_catch_str(p3, fn(_msg) { partial_threw.val = true }, fn() {
        wb_js_run_thunk(restore_def)
        partial_qm_tokens.val = wb_js_scoped_qm_token_count(h_iso3)
        partial_clean.val = js_globals_clean()
        partial_depth.val = wb_js_async_depth(h_iso3)
      })
    }),
  )
  assert_eq(iso_ran.val, true)
  assert_eq(test_kv_get(iso_env, "iso"), Some("ok"))
  assert_eq(iso_guard_count.val, 0)
  assert_eq(iso_guard_installed.val, false)
  assert_eq(iso_clean_after.val, true)
  assert_eq(js_globals_clean(), true)
  assert_true(iso_unscoped_qm_json.val.contains("\"mockCalls\":1"))
  assert_true(iso_unscoped_qm_json.val.contains("\"unscopedRan\":false"))
  assert_eq(partial_threw.val, true)
  assert_eq(partial_qm_tokens.val, 0)
  assert_eq(partial_clean.val, true)
  assert_eq(partial_depth.val, 0)
}

///|
async test "TestEnv stale JS Worker and DO contexts do not run wait_until or block_concurrency_while in a later scope (js)" {
  let stale_ctx : Ref[@runtime.ExecutionContext?] = { val: None, }
  let stale_do : Ref[@bindings.DurableObjectContext?] = { val: None, }
  let env1 = TestEnv::new().with_do_storage("KV").with_do_storage("do-1")
  env1.run_async(async fn(e1, ctx1) {
    let _ = e1.var_opt("_") catch { _ => None }
    stale_ctx.val = Some(ctx1)
    stale_do.val = Some(env1.do_context(e1, "do-1"))
  })

  let stale_ran : Ref[Bool] = { val: false, }
  let stale_bcw_err : Ref[String] = { val: "", }
  let env2 = TestEnv::new().with_do_storage("KV").with_do_storage("do-1")
  env2.run_async(async fn(e2, _ctx2) {
    match stale_ctx.val {
      Some(old_ctx) =>
        old_ctx.wait_until(async fn() noraise {
          stale_ran.val = true
          let ns = test_kv(env2, e2, "KV")
          ns.put("leaked_worker", "bad") catch {
            _ => ()
          }
        })
      None => assert_true(false)
    }
    match stale_do.val {
      Some(old_do) => {
        old_do.wait_until(async fn() noraise {
          stale_ran.val = true
          let ns = test_kv(env2, e2, "KV")
          ns.put("leaked_do", "bad") catch {
            _ => ()
          }
        })
        let _ = old_do.block_concurrency_while(async fn() {
          stale_ran.val = true
          let ns = test_kv(env2, e2, "KV")
          ns.put("leaked_bcw", "bad") catch {
            _ => ()
          }
          42
        }) catch {
          @runtime.HostError(msg) => {
            stale_bcw_err.val = msg
            0
          }
          _ => 0
        }
      }
      None => assert_true(false)
    }
    let ns = test_kv(env2, e2, "KV")
    ns.put("ok", "scope2") catch {
      _ => ()
    }
  })
  assert_eq(stale_ran.val, false)
  assert_true(stale_bcw_err.val.contains("abandoned continuation"))
  assert_eq(test_kv_get(env2, "leaked_worker"), None)
  assert_eq(test_kv_get(env2, "leaked_do"), None)
  assert_eq(test_kv_get(env2, "leaked_bcw"), None)
  assert_eq(test_kv_get(env2, "ok"), Some("scope2"))
  assert_eq(js_globals_clean(), true)
}

///|
test "TestEnv globals clean after normal and throwing runs (js)" {
  let env = TestEnv::new().with_do_storage("DO")
  env.do_storage_put("DO", "k", Json::string("v"))
  env.run(async fn(e, ctx) {
    let _ = ctx
    let do_ctx = env.do_context(e, "DO")
    let _ = do_ctx.storage.get("k") catch { _ => None }
  })
  assert_eq(js_globals_clean(), true)
  let raised : Ref[Bool] = { val: false, }
  let _ = env.run(async fn(e, ctx) {
    let _ = ctx
    let do_ctx = env.do_context(e, "DO")
    let _ = do_ctx.storage.get("k") catch { _ => None }
    raise @runtime.HostError("boom")
  }) catch {
    _ => raised.val = true
  }
  assert_eq(raised.val, true)
  assert_eq(js_globals_clean(), true)
}

///|
async test "TestEnv run_async globals clean after throwing run (js)" {
  let env = TestEnv::new().with_do_storage("DO")
  let raised : Ref[Bool] = { val: false, }
  env.run_async(async fn(e, ctx) {
    let _ = ctx
    let do_ctx = env.do_context(e, "DO")
    let _ = do_ctx.storage.get("k") catch { _ => None }
    raise @runtime.HostError("boom")
  }) catch {
    _ => raised.val = true
  }
  assert_eq(raised.val, true)
  assert_eq(js_globals_clean(), true)
}

///|
test "TestEnv SyncPromise chaining, throw, and all (js)" {
  let raw = js_sync_promise_probe()
  let parsed = @runtime.parse_json(raw) catch { _ => Json::null() }
  match parsed {
    Object(obj) => {
      match obj.get("chain") {
        Some(Array(arr)) => {
          assert_eq(arr.length(), 1)
          match arr[0] {
            Number(n, ..) => assert_eq(n.to_int(), 20)
            _ => assert_true(false)
          }
        }
        _ => assert_true(false)
      }
      assert_eq(obj.get("thrown"), Some(Json::string("boom")))
      assert_eq(obj.get("caught"), Some(Json::string("caught-err")))
      assert_eq(obj.get("finallyRan"), Some(Json::boolean(true)))
      assert_eq(obj.get("finallyVal"), Some(Json::number(7.0)))
      assert_eq(obj.get("allRejected"), Some(Json::string("nope")))
      assert_eq(obj.get("nestedRejected"), Some(Json::string("nested-rej")))
      match obj.get("setValues") {
        Some(Array(arr)) => {
          assert_eq(arr.length(), 2)
          assert_eq(arr[0], Json::number(4.0))
          assert_eq(arr[1], Json::number(5.0))
        }
        _ => assert_true(false)
      }
      assert_eq(obj.get("adoptedThenable"), Some(Json::number(99.0)))
      match obj.get("allValues") {
        Some(Array(arr)) => {
          assert_eq(arr.length(), 2)
          assert_eq(arr[0], Json::number(2.0))
          assert_eq(arr[1], Json::number(3.0))
        }
        _ => assert_true(false)
      }
      assert_eq(obj.get("propagated"), Some(Json::string("r")))
    }
    _ => assert_true(false)
  }
}
