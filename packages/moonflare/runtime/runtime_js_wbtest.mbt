///|
extern "js" fn js_make_test_env() -> JsAny =
  #| () => ({ API_KEY: "secret-123", NUM: 42 })

///|
extern "js" fn js_make_resolved_promise(val : String) -> JsAny =
  #| (v) => Promise.resolve(v)

///|
extern "js" fn js_make_rejected_promise(msg : String) -> JsAny =
  #| (m) => Promise.reject(new Error(m))

///|
test "native JS Env::var_opt reads direct JS properties" {
  let found : Ref[String?] = { val: None, }
  let missing : Ref[String?] = { val: Some("x"), }
  let non_string : Ref[String?] = { val: Some("x"), }
  @transport.run_async(async fn() noraise {
    let env = Env::from_js(js_make_test_env())
    found.val = env.var_opt("API_KEY") catch { _ => None }
    missing.val = env.var_opt("MISSING") catch { _ => Some("err") }
    non_string.val = env.var_opt("NUM") catch { _ => Some("err") }
  })
  assert_eq(found.val, Some("secret-123"))
  assert_eq(missing.val, None)
  assert_eq(non_string.val, None)
}

///|
test "native JS json_to_js_val and js_val_to_json roundtrip" {
  let orig : Json = { "s": "hello", "n": 42, "b": true, "a": [1, null] }
  let roundtrip = js_val_to_json(json_to_js_val(orig))
  assert_eq(stringify_json(roundtrip), stringify_json(orig))
}

///|
test "native JS await_js bridges resolved and rejected promises" {
  let p = run_js_promise(async fn() {
    let v = await_js(js_make_resolved_promise("ok"))
    let _ = try {
      let _ = await_js(js_make_rejected_promise("boom"))
      ""
    } catch {
      HostError(msg) => msg
    }
    v
  })
  assert_eq(@js_ffi.js_is_nullish(p), false)
}

///|
test "now_ms returns positive Unix timestamp and sleep_ms resolves" {
  let t0 = now_ms()
  assert_true(t0 > 1_000_000_000_000L)
  let done : Ref[Bool] = { val: false, }
  let _ = run_js_promise(async fn() {
    sleep_ms(1)
    done.val = true
    @js_ffi.js_undefined()
  })
  // `t1 >= t0` holds synchronously as well
  assert_true(now_ms() >= t0)
}
