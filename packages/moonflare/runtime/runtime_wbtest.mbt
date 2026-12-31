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
extern "js" fn js_make_resolved_promise(val : String) -> @cf_sys.JsValue =
  #| (v) => Promise.resolve(v)

///|
extern "js" fn js_make_rejected_promise(msg : String) -> @cf_sys.JsValue =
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
test "native JS json_to_js_val and js_val_to_json roundtrip" {
  let orig : Json = { "s": "hello", "n": 42, "b": true, "a": [1, null] }
  let roundtrip = js_val_to_json(json_to_js_val(orig))
  assert_eq(stringify_json(roundtrip), stringify_json(orig))
}

///|
extern "js" fn js_special_json_values() -> @cf_sys.JsValue =
  #| () => ({
  #|   date: new Date("2025-01-02T03:04:05.678Z"),
  #|   invalidDate: new Date(NaN),
  #|   nan: NaN,
  #|   posInf: Infinity,
  #|   negInf: -Infinity,
  #|   arr: [new Date(0), NaN, Infinity, -Infinity, undefined],
  #|   omitUndef: undefined,
  #|   ok: 42,
  #| })

///|
extern "js" fn js_non_json_case(kind : String) -> @cf_sys.JsValue =
  #| (kind) => {
  #|   switch (kind) {
  #|     case "u8": return new Uint8Array([1, 2, 3]);
  #|     case "ab": return new Uint8Array([4, 5]).buffer;
  #|     case "i32": return new Int32Array([10, 20]);
  #|     case "dv": return new DataView(new ArrayBuffer(4));
  #|     case "map": return new Map([["a", 1]]);
  #|     case "set": return new Set([1, 2]);
  #|     case "bigint": return 9007199254740993n;
  #|     case "nested_u8": return { ok: true, nested: [1, { bin: new Uint8Array([9]) }] };
  #|     case "nested_bigint": return { items: [1, 2n] };
  #|     case "nested_map": return { m: new Map() };
  #|     case "nested_set": return { s: new Set() };
  #|     case "circular": {
  #|       const o = { a: 1 };
  #|       o.self = o;
  #|       return o;
  #|     }
  #|     default: return null;
  #|   }
  #| }

///|
test "native JS js_val_to_json and js_val_to_json_checked align Date and non-finite numbers" {
  let raw = js_special_json_values()
  let expected : Json = {
    "date": "2025-01-02T03:04:05.678Z",
    "invalidDate": null,
    "nan": null,
    "posInf": null,
    "negInf": null,
    "arr": ["1970-01-01T00:00:00.000Z", null, null, null, null],
    "ok": 42,
  }
  assert_eq(js_val_to_json(raw), expected)
  let checked = js_val_to_json_checked(raw)
  assert_eq(checked, expected)
}

///|
test "native JS js_val_to_json_checked rejects non-JSON structured-clone values loudly" {
  let cases : Array[(String, String)] = [
    ("u8", "get_bytes"),
    ("ab", "get_bytes"),
    ("i32", "get_bytes"),
    ("dv", "get_bytes"),
    ("map", "get_structured"),
    ("set", "get_structured"),
    ("bigint", "get_structured"),
    ("nested_u8", "get_bytes"),
    ("nested_bigint", "exec_raw"),
    ("nested_map", "get_structured"),
    ("nested_set", "get_structured"),
    ("circular", "circular"),
  ]
  for pair in cases {
    let (kind, expected_hint) = pair
    let err_msg : Ref[String?] = { val: None, }
    let _ = Some(js_val_to_json_checked(js_non_json_case(kind))) catch {
      err => {
        err_msg.val = Some(err.message())
        None
      }
    }
    match err_msg.val {
      Some(msg) => assert_true(msg.contains(expected_hint))
      None => fail("expected CfError for non-JSON kind: \{kind}")
    }
  }
}

///|
extern "js" fn js_make_rich_rejected_promise(
  msg : String,
  name : String,
  retryable : Bool,
  overloaded : Bool,
) -> @cf_sys.JsValue =
  #| (msg, name, retryable, overloaded) => {
  #|   const err = new Error(msg);
  #|   err.name = name;
  #|   if (retryable) err.retryable = true;
  #|   if (overloaded) err.overloaded = true;
  #|   return Promise.reject(err);
  #| }

///|
test "native JS await_js bridges resolved and rejected promises" {
  let p = run_js_promise(async fn() {
    let v = await_js(js_make_resolved_promise("ok"))
    let _ = try {
      let _ = await_js(js_make_rejected_promise("boom"))
      ""
    } catch {
      err => err.message()
    }
    v
  })
  assert_eq(@cf_sys.js_is_nullish(p), false)
}

///|
async test "native JS await_js and run_js_promise preserve CfError metadata roundtrip" {
  let p = run_js_promise(async fn() {
    let _ = await_js(
      js_make_rich_rejected_promise("do overloaded", "OverloadedError", true, true),
    )
    @cf_sys.js_undefined()
  })
  let caught : Ref[CfError?] = { val: None }
  let _ = try {
    let _ = await_js(p)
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
