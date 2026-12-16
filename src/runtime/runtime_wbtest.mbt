///|
test "mock host_call works across all 3 targets" {
  reset_runtime_for_test()
  set_mock_host(
    Some(fn(op, meta, body) {
      let m : Map[String, Json] = Map([])
      m.set("op", Json::string(op))
      m.set("echo", Json::string(meta))
      Ok({ meta: Json::object(m).stringify(), body, })
    }),
  )
  let out : Ref[String] = { val: "", }
  run_async_for_test(async fn() noraise {
    let payload = encode_utf8("hello")
    let res = host_call("kv.get", Json::string("k1"), body=payload) catch {
      _ => { meta: "err", body: b"", }
    }
    out.val = res.meta + "|" + decode_utf8_lossy(res.body)
  })
  assert_eq(out.val, "{\"op\":\"kv.get\",\"echo\":\"\\\"k1\\\"\"}|hello")
  reset_runtime_for_test()
}

///|
test "env var_opt reads mock env" {
  reset_runtime_for_test()
  set_mock_host(
    Some(fn(op, meta, _body) {
      if op == "env.var" && meta.contains("API_KEY") {
        Ok({ meta: "{\"value\":\"secret-123\"}", body: b"", })
      } else {
        Ok({ meta: "{\"value\":null}", body: b"", })
      }
    }),
  )
  let found : Ref[String?] = { val: None, }
  let missing : Ref[String?] = { val: Some("x"), }
  run_async_for_test(async fn() noraise {
    let env = Env::new()
    found.val = env.var_opt("API_KEY") catch { _ => None }
    missing.val = env.var_opt("MISSING") catch { _ => Some("err") }
  })
  assert_eq(found.val, Some("secret-123"))
  assert_eq(missing.val, None)
  reset_runtime_for_test()
}
