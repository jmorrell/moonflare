///|
extern "js" fn wb_js_raw_throw(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }

///|
extern "js" fn wb_js_delay_ms(ms : Int32) -> @runtime.JsAny =
  #| (ms) => new Promise((r) => setTimeout(() => r(undefined), ms))

///|
extern "js" fn wb_js_rejected_promise(msg : String) -> @runtime.JsAny =
  #| (msg) => Promise.reject(new Error(msg))

///|
extern "js" fn wb_js_env_active_ctx_wait_until(
  env : @runtime.JsAny,
  p : @runtime.JsAny,
) -> Unit =
  #| (env, p) => { env.__mf_active_ctx.waitUntil(p); }

///|
extern "js" fn wb_js_install_accessor_fetch_and_throwing_caches() -> @runtime.JsAny =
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
extern "js" fn wb_js_check_and_restore_probe(probe : @runtime.JsAny) -> String =
  #| (probe) => probe.checkAndRestore()

///|
extern "js" fn wb_js_probe_abandoned_sync_promise(h : @runtime.JsAny) -> Bool =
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
  a : @runtime.JsAny,
  b : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (a, b) => Promise.all([a, b])

///|
extern "js" fn wb_js_fetch_returns_promise_check() -> Bool =
  #| () => {
  #|   const p = globalThis.fetch("https://example.com/p");
  #|   return Boolean(p && typeof p.then === "function");
  #| }

///|
extern "js" fn wb_js_r2_put_extra_http_meta(
  env : @runtime.JsAny,
  binding : String,
  key : String,
) -> @runtime.JsAny =
  #| (env, binding, key) => env[binding].put(key, "hello", {
  #|   httpMetadata: { contentType: "text/plain", cacheControl: "max-age=60" },
  #| })

///|
extern "js" fn wb_js_r2_head_cache_control(
  env : @runtime.JsAny,
  binding : String,
  key : String,
) -> @runtime.JsAny =
  #| (env, binding, key) => env[binding].head(key).then((h) => (h && h.httpMetadata && h.httpMetadata.cacheControl) || "")

///|
test "TestEnv accessor-backed fetch, throwing caches setter, and pre-existing __mf_test preserved (js)" {
  let probe = wb_js_install_accessor_fetch_and_throwing_caches()
  let env = TestEnv::new()
    .with_kv("KV")
    .with_fetch_mock(fn(_url, _m, _h, _b) { (200, [], @runtime.encode_utf8("mocked")) })
  let sync_fetch_body : Ref[String] = { val: "" }
  env.run(async fn(_env, _ctx) {
    let resp = @bindings.fetch("https://example.com/a") catch {
      _ => { status: 0, headers: [], body: b"" }
    }
    sync_fetch_body.val = resp.text()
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
  let sync_bg_failed : Ref[Bool] = { val: false }
  let _ = env1.run(async fn(e, _ctx) {
    let do_ctx = env1.do_context(e, "do-sync")
    do_ctx.storage.put("a", Json::number(1.0)) catch { _ => () }
    wb_js_env_active_ctx_wait_until(e.raw_js(), wb_js_rejected_promise("sync-bg-boom"))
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
  let env = TestEnv::new().with_kv("KV")
  let leaked_after_abort : Ref[Bool] = { val: false }
  let unresolved_err : Ref[Bool] = { val: false }
  let _ = env.run(async fn(e, _ctx) {
    let _ = @runtime.await_js(wb_js_delay_ms(1)) catch { _ => @runtime.js_undefined() }
    leaked_after_abort.val = true
    let ns = @bindings.kv(e, "KV")
    ns.put("leaked", "bad") catch { _ => () }
  }) catch {
    @runtime.HostError(_) => unresolved_err.val = true
    _ => ()
  }
  assert_eq(unresolved_err.val, true)
  assert_eq(leaked_after_abort.val, false)
  assert_eq(env.kv_get("KV", "leaked"), None)
  assert_eq(js_globals_clean(), true)

  let env2 = TestEnv::new().with_kv("KV")
  let nested_rejected : Ref[Bool] = { val: false }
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
  let env1 = TestEnv::new().with_kv("KV")
  let sync_threw : Ref[Bool] = { val: false }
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
  let env2 = TestEnv::new().with_kv("KV")
  let async_threw : Ref[Bool] = { val: false }
  env2.run_async(async fn(env, _ctx) {
    let ns = @bindings.kv(env, "KV")
    ns.put("written", "before-throw") catch { _ => () }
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
  assert_eq(env2.kv_get("KV", "written"), Some("before-throw"))

  // 3. Subsequent run_async must run immediately (lock was released!)
  let follow_up : Ref[String?] = { val: None }
  env2.run_async(async fn(env, _ctx) {
    let ns = @bindings.kv(env, "KV")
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
      let _ = @runtime.await_js(wb_js_delay_ms(10)) catch { _ => @runtime.js_undefined() }
      do_ctx.storage.put("delayed", Json::string("from-do-wait-until")) catch { _ => () }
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
  let env2 = TestEnv::new().with_kv("KV")
  let async_bg_failed : Ref[Bool] = { val: false }
  env2.run_async(async fn(env, _ctx) {
    wb_js_env_active_ctx_wait_until(env.raw_js(), wb_js_rejected_promise("early-async-bg-boom"))
    let _ = @runtime.await_js(wb_js_delay_ms(10)) catch { _ => @runtime.js_undefined() }
    let ns = @bindings.kv(env, "KV")
    ns.put("fg", "done") catch { _ => () }
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("early-async-bg-boom"))
      async_bg_failed.val = true
    }
    _ => ()
  }
  assert_eq(async_bg_failed.val, true)
  assert_eq(env2.kv_get("KV", "fg"), Some("done"))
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
  let got1 : Ref[String] = { val: "" }
  let got2 : Ref[String] = { val: "" }
  let clean1 : Ref[Bool] = { val: false }
  let clean2 : Ref[Bool] = { val: false }
  let p1 = @runtime.run_js_promise(async fn() {
    env1.run_async(async fn(_e, _c) {
      let _ = @runtime.await_js(wb_js_delay_ms(10)) catch { _ => @runtime.js_undefined() }
      let resp = @bindings.fetch("https://example.com/1") catch {
        _ => { status: 0, headers: [], body: b"" }
      }
      got1.val = resp.text()
    })
    clean1.val = js_globals_clean()
    @runtime.js_undefined()
  })
  let p2 = @runtime.run_js_promise(async fn() {
    env2.run_async(async fn(_e, _c) {
      let _ = @runtime.await_js(wb_js_delay_ms(5)) catch { _ => @runtime.js_undefined() }
      let resp = @bindings.fetch("https://example.com/2") catch {
        _ => { status: 0, headers: [], body: b"" }
      }
      got2.val = resp.text()
    })
    clean2.val = js_globals_clean()
    @runtime.js_undefined()
  })
  let _ = @runtime.await_js(wb_js_promise_all_two(p1, p2)) catch { _ => @runtime.js_undefined() }
  assert_eq(got1.val, "one")
  assert_eq(got2.val, "two")
  assert_eq(clean1.val, true)
  assert_eq(clean2.val, true)
}

///|
async test "TestEnv fetch mock returns Promise and R2 preserves extra httpMetadata across JS round-trips (js)" {
  let env = TestEnv::new()
    .with_r2("R2")
    .with_fetch_mock(fn(_u, _m, _h, _b) { (200, [], b"ok") })
  let fetch_is_promise : Ref[Bool] = { val: false }
  env.run_async(async fn(e, _ctx) {
    fetch_is_promise.val = wb_js_fetch_returns_promise_check()
    let _ = @runtime.await_js(wb_js_r2_put_extra_http_meta(e.raw_js(), "R2", "k")) catch {
      _ => @runtime.js_undefined()
    }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(fetch_is_promise.val, true)
  let cc : Ref[String] = { val: "" }
  env.run_async(async fn(e, _ctx) {
    let v = @runtime.await_js(wb_js_r2_head_cache_control(e.raw_js(), "R2", "k")) catch {
      _ => @runtime.js_undefined()
    }
    cc.val = @runtime.js_as_string(v)
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(cc.val, "max-age=60")
  assert_eq(js_globals_clean(), true)
}
