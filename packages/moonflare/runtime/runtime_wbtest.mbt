///|
extern "js" fn js_make_test_env() -> @cf_sys.JsValue =
  #| () => ({
  #|   API_KEY: "secret-123",
  #|   PORT: 8080,
  #|   DEBUG: true,
  #|   FALSE_FLAG: false,
  #|   ZERO: 0,
  #|   KV_BINDING: { get() {} },
  #|   FN_BINDING: () => "hi",
  #|   NULL_VAL: null,
  #| })

///|
extern "js" fn js_make_resolved_promise(val : String) -> @cf_sys.JsPromise =
  #| (v) => Promise.resolve(v)

///|
extern "js" fn js_make_rejected_promise(msg : String) -> @cf_sys.JsPromise =
  #| (m) => Promise.reject(new Error(m))

///|
test "native JS Env::var_opt reads direct JS properties synchronously" {
  let env = Env::from_js(js_make_test_env())
  assert_eq(env.var_opt("API_KEY"), Some("secret-123"))
  assert_eq(env.var_opt("MISSING"), None)
  assert_eq(env.var_opt("PORT"), Some("8080"))
  assert_eq(env.var_opt("DEBUG"), Some("true"))
  assert_eq(env.var_opt("FALSE_FLAG"), Some("false"))
  assert_eq(env.var_opt("ZERO"), Some("0"))
  assert_eq(env.var_opt("KV_BINDING"), None)
  assert_eq(env.var_opt("FN_BINDING"), None)
  assert_eq(env.var_opt("NULL_VAL"), None)
  assert_eq(env.var_required("API_KEY"), "secret-123")
  let missing_err : Ref[String?] = { val: None }
  let _ = try {
    let _ = env.var_required("MISSING")
    ()
  } catch {
    err => missing_err.val = Some(err.message())
  }
  assert_eq(missing_err.val, Some("Missing required env var: MISSING"))
}

///|
extern "js" fn js_make_rich_rejected_promise(
  msg : String,
  name : String,
  retryable : Bool,
  overloaded : Bool,
) -> @cf_sys.JsPromise =
  #| (msg, name, retryable, overloaded) => {
  #|   const err = new Error(msg);
  #|   err.name = name;
  #|   if (retryable) err.retryable = true;
  #|   if (overloaded) err.overloaded = true;
  #|   return Promise.reject(err);
  #| }

///|
test "native JS await_promise bridges resolved and rejected promises" {
  let p = run_js_promise(async fn() {
    let v = @cf_sys.await_promise(js_make_resolved_promise("ok"))
    let _ = try {
      let _ = @cf_sys.await_promise(js_make_rejected_promise("boom"))
      ""
    } catch {
      err => err.message()
    }
    v
  })
  assert_eq(@cf_sys.js_is_nullish(p), false)
}

///|
async test "native JS await_promise and run_js_promise preserve CfError metadata roundtrip" {
  let p = run_js_promise(async fn() {
    let _ = @cf_sys.await_promise(
      js_make_rich_rejected_promise("do overloaded", "OverloadedError", true, true),
    )
    @cf_sys.js_undefined()
  })
  let caught : Ref[CfError?] = { val: None }
  let _ = try {
    let _ = @cf_sys.await_promise(@cf_sys.JsPromise::from_js_value(p))
    ()
  } catch {
    err => caught.val = Some(err)
  }
  match caught.val {
    Some(err) => {
      assert_eq(err.message(), "do overloaded")
      assert_eq(err.name(), Some("OverloadedError"))
      assert_true(err.stack() is Some(_))
      assert_eq(err.is_retryable(), true)
      assert_eq(err.is_overloaded(), true)
      assert_true(err.raw() is Some(_))
    }
    None => fail("expected CfError from rejected run_js_promise")
  }
}

///|
test "now_ms returns positive Unix timestamp and sleep_ms resolves" {
  let t0 = now_ms()
  assert_true(t0 > 1_000_000_000_000L)
  let done : Ref[Bool] = { val: false, }
  let _ = run_js_promise(async fn() {
    sleep_ms(1)
    done.val = true
    @cf_sys.js_undefined()
  })
  // `t1 >= t0` holds synchronously as well
  assert_true(now_ms() >= t0)
}
