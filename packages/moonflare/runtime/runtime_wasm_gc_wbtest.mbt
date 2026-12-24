///|
test "mock host_call works on wasm-gc" {
  @transport.reset_for_test()
  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      let resp : Json = { "op": op, "echo": meta }
      Ok({ meta: resp.stringify(), body })
    }),
  )
  let out : Ref[String] = { val: "" }
  @transport.run_async(async fn() noraise {
    let payload = encode_utf8("hello")
    let res = @transport.host_call("kv.get", Json::string("k1"), body=payload) catch {
      _ => { meta: "err", body: b"" }
    }
    out.val = res.meta + "|" + decode_utf8_lossy(res.body)
  })
  assert_eq(out.val, "{\"op\":\"kv.get\",\"echo\":\"\\\"k1\\\"\"}|hello")
  @transport.reset_for_test()
}

///|
test "env var_opt reads mock env" {
  @transport.reset_for_test()
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      if op == "env.var" && meta.contains("API_KEY") {
        Ok({ meta: "{\"value\":\"secret-123\"}", body: b"" })
      } else {
        Ok({ meta: "{\"value\":null}", body: b"" })
      }
    }),
  )
  let found : Ref[String?] = { val: None }
  let missing : Ref[String?] = { val: Some("x") }
  @transport.run_async(async fn() noraise {
    let env = Env::new()
    found.val = env.var_opt("API_KEY") catch { _ => None }
    missing.val = env.var_opt("MISSING") catch { _ => Some("err") }
  })
  assert_eq(found.val, Some("secret-123"))
  assert_eq(missing.val, None)
  @transport.reset_for_test()
}

///|
test "host_call fails fast when no transport is installed" {
  @transport.reset_for_test()
  let got_err : Ref[Bool] = { val: false }
  @transport.run_async(async fn() noraise {
    let _ = @transport.host_call("kv.get", Json::string("k")) catch {
      @transport.TransportError(msg) => {
        got_err.val = msg.contains("No platform host transport")
        { meta: "", body: b"" }
      }
    }
  })
  assert_eq(got_err.val, true)
  assert_eq(@transport.pending_call_count(), 0)
  @transport.reset_for_test()
}

///|
test "real suspend/resume handles reverse-order interleaved tasks and drains cleanly" {
  @transport.reset_for_test()
  let in_meta : Ref[String] = { val: "" }
  let in_body : Ref[Bytes] = { val: b"" }
  let queued : Array[(Int, String, String)] = []
  let completed : Map[Int, String] = Map([])

  @transport.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(call_id, op, meta, _body) {
      queued.push((call_id, op, meta))
    },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(task_id, ok, meta, body) {
      completed.set(task_id, "\{ok}:\{meta}:\{decode_utf8_lossy(body)}")
    },
  })

  @transport.register_raw_fetch(async fn(payload, _task_id, _props) {
    let first = @transport.host_call("kv.get", Json::string(payload.meta))
    let second = @transport.host_call("kv.get", Json::string(first.meta))
    {
      meta: "{\"ok\":true}",
      body: encode_utf8(payload.meta + "->" + second.meta),
    }
  })

  // Dispatch two overlapping tasks A (10) and B (20).
  in_meta.val = "reqA"
  in_body.val = b""
  @transport.dispatch(10, @transport.KIND_FETCH)

  in_meta.val = "reqB"
  in_body.val = b""
  @transport.dispatch(20, @transport.KIND_FETCH)

  assert_eq(queued.length(), 2)
  assert_eq(@transport.pending_call_count(), 2)
  let (call_a1, _, _) = queued[0]
  let (call_b1, _, _) = queued[1]

  // Resolve B's first call BEFORE A's first call (reverse order!).
  in_meta.val = "valB1"
  in_body.val = b""
  @transport.resolve(call_b1, 1)
  assert_eq(queued.length(), 3)
  let (call_b2, _, _) = queued[2]

  // Duplicate resolve on call_b1 must be a safe no-op.
  @transport.resolve(call_b1, 1)
  assert_eq(queued.length(), 3)

  // Finish B completely before A even wakes up.
  in_meta.val = "valB2"
  in_body.val = b""
  @transport.resolve(call_b2, 1)
  assert_eq(completed.get(20), Some("1:{\"ok\":true}:reqB->valB2"))
  assert_eq(completed.get(10), None)
  assert_eq(@transport.pending_call_count(), 1)

  // Now finish A.
  in_meta.val = "valA1"
  @transport.resolve(call_a1, 1)
  assert_eq(queued.length(), 4)
  let (call_a2, _, _) = queued[3]
  in_meta.val = "valA2"
  @transport.resolve(call_a2, 1)
  assert_eq(completed.get(10), Some("1:{\"ok\":true}:reqA->valA2"))
  assert_eq(@transport.pending_call_count(), 0)

  @transport.reset_for_test()
}

///|
test "TransportError Show, Debug, and message" {
  let err : @transport.TransportError = @transport.TransportError::TransportError(
    "transport boom",
  )
  assert_eq(err.message(), "transport boom")
  assert_eq(err.to_string(), "transport boom")
  assert_eq("\{err}", "transport boom")
}
