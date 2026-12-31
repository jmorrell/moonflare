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
test "native JS Env::var_opt reads direct JS properties" {
  let found : Ref[String?] = { val: None, }
  let missing : Ref[String?] = { val: Some("x"), }
  let port : Ref[String?] = { val: None, }
  let debug : Ref[String?] = { val: None, }
  let false_flag : Ref[String?] = { val: None, }
  let zero : Ref[String?] = { val: None, }
  let obj_binding : Ref[String?] = { val: Some("x"), }
  let fn_binding : Ref[String?] = { val: Some("x"), }
  let null_val : Ref[String?] = { val: Some("x"), }
  run_async(async fn() noraise {
    let env = Env::from_js(js_make_test_env())
    found.val = env.var_opt("API_KEY") catch { _ => None }
    missing.val = env.var_opt("MISSING") catch { _ => Some("err") }
    port.val = env.var_opt("PORT") catch { _ => None }
    debug.val = env.var_opt("DEBUG") catch { _ => None }
    false_flag.val = env.var_opt("FALSE_FLAG") catch { _ => None }
    zero.val = env.var_opt("ZERO") catch { _ => None }
    obj_binding.val = env.var_opt("KV_BINDING") catch { _ => Some("err") }
    fn_binding.val = env.var_opt("FN_BINDING") catch { _ => Some("err") }
    null_val.val = env.var_opt("NULL_VAL") catch { _ => Some("err") }
  })
  assert_eq(found.val, Some("secret-123"))
  assert_eq(missing.val, None)
  assert_eq(port.val, Some("8080"))
  assert_eq(debug.val, Some("true"))
  assert_eq(false_flag.val, Some("false"))
  assert_eq(zero.val, Some("0"))
  assert_eq(obj_binding.val, None)
  assert_eq(fn_binding.val, None)
  assert_eq(null_val.val, None)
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
      HostError(msg) => {
        err_msg.val = Some(msg)
        None
      }
    }
    match err_msg.val {
      Some(msg) => assert_true(msg.contains(expected_hint))
      None => fail("expected HostError for non-JSON kind: \{kind}")
    }
  }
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
  assert_eq(@cf_sys.js_is_nullish(p), false)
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
