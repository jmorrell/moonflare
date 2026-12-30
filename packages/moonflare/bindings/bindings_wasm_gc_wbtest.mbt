///|
fn mock_host_response(meta : String, body : Bytes) -> @transport.TransportResponse {
  { meta, body, }
}

///|
test "durable object client and storage operations" {
  @transport.reset_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  let alarm_present : Ref[Bool] = { val: false, }
  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      ops.val.push(op)
      metas.val.push(meta)
      bodies.val.push(body)
      let response : @transport.TransportResponse = match op {
        "do.fetch" =>
          {
            meta: "{\"status\":201,\"headers\":[[\"x-test\",\"yes\"],[\"content-type\",\"text/plain\"]]}",
            body: @runtime.encode_utf8("created"),
          }
        "do.storage.get" =>
          if meta.contains("\"key\":\"missing\"") {
            { meta: "{\"found\":false}", body: b"", }
          } else {
            { meta: "{\"found\":true,\"value\":{\"count\":3}}", body: b"", }
          }
        "do.storage.put" => { meta: "{\"ok\":true}", body: b"", }
        "do.storage.delete" => { meta: "{\"deleted\":true}", body: b"", }
        "do.storage.list" =>
          { meta: "{\"entries\":[[\"a\",1],[\"b\",\"two\"]]}", body: b"", }
        "do.storage.set_alarm" => {
          alarm_present.val = true
          { meta: "{\"ok\":true}", body: b"", }
        }
        "do.storage.get_alarm" =>
          if alarm_present.val {
            { meta: "{\"alarm\":1700000000000}", body: b"", }
          } else {
            { meta: "{\"alarm\":null}", body: b"", }
          }
        "do.storage.delete_alarm" => {
          alarm_present.val = false
          { meta: "{\"ok\":true}", body: b"", }
        }
        _ => { meta: "{}", body: b"", }
      }
      Ok(response)
    }),
  )
  let resp_status : Ref[Int32] = { val: 0, }
  let resp_text : Ref[String] = { val: "", }
  let resp_ok : Ref[Bool] = { val: false, }
  let resp_header : Ref[String?] = { val: None, }
  let resp_header_missing : Ref[String?] = { val: Some("x"), }
  let stored : Ref[Json?] = { val: None, }
  let stored_missing : Ref[Bool] = { val: false, }
  let deleted : Ref[Bool] = { val: false, }
  let listed : Ref[Array[(String, Json)]] = { val: [], }
  let alarm_before : Ref[Int64?] = { val: Some(1L), }
  let alarm_after : Ref[Int64?] = { val: None, }
  let alarm_deleted : Ref[Int64?] = { val: Some(1L), }
  @transport.run_async(async fn() noraise {
    let env = @runtime.Env::new()
    let ns = durable_object(env, "COUNTER")
    let stub = ns.get_by_name("room-1")
    let resp = stub.fetch(
      "https://do/inc",
      http_method="POST",
      headers=[("x-a", "b")],
      body=@runtime.encode_utf8("payload"),
    ) catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    resp_status.val = resp.status
    resp_text.val = resp.text()
    resp_ok.val = resp.ok()
    resp_header.val = resp.header("X-TEST")
    resp_header_missing.val = resp.header("missing")
    let stub2 = ns.get_by_id("id-123")
    let _ = stub2.fetch("https://do/x") catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    let storage : DurableObjectStorage = {
      do_id: "do-1",
      sql: { do_id: "do-1" },
      kv: { do_id: "do-1" },
    }
    stored.val = storage.get("key") catch { _ => None }
    let sm = storage.get("missing") catch { _ => Some(Json::string("err")) }
    stored_missing.val = match sm {
      None => true
      _ => false
    }
    storage.put("key", Json::number(5.0)) catch {
      _ => ()
    }
    deleted.val = storage.delete("key") catch { _ => false }
    listed.val = storage.list(prefix="a", limit=10) catch { _ => [] }
    alarm_before.val = storage.get_alarm() catch { _ => None }
    storage.set_alarm(1700000000000L) catch {
      _ => ()
    }
    alarm_after.val = storage.get_alarm() catch { _ => None }
    storage.delete_alarm() catch {
      _ => ()
    }
    alarm_deleted.val = storage.get_alarm() catch { _ => None }
  })
  assert_eq(resp_status.val, 201)
  assert_eq(resp_text.val, "created")
  assert_eq(resp_ok.val, true)
  assert_eq(resp_header.val, Some("yes"))
  assert_eq(resp_header_missing.val, None)
  assert_eq(ops.val[0], "do.fetch")
  assert_eq(metas.val[0].contains("\"binding\":\"COUNTER\""), true)
  assert_eq(metas.val[0].contains("\"name\":\"room-1\""), true)
  assert_eq(metas.val[0].contains("\"id\":null"), true)
  assert_eq(metas.val[0].contains("\"method\":\"POST\""), true)
  assert_eq(metas.val[0].contains("\"headers\":[[\"x-a\",\"b\"]]"), true)
  assert_eq(@runtime.decode_utf8_lossy(bodies.val[0]), "payload")
  assert_eq(metas.val[1].contains("\"id\":\"id-123\""), true)
  assert_eq(metas.val[1].contains("\"name\":null"), true)
  assert_eq(stored.val is Some(_), true)
  assert_eq(
    match stored.val {
      Some(v) => v.stringify()
      None => ""
    },
    "{\"count\":3}",
  )
  assert_eq(stored_missing.val, true)
  assert_eq(deleted.val, true)
  assert_eq(listed.val.length(), 2)
  assert_eq(listed.val[0].0, "a")
  assert_eq(listed.val[0].1.stringify(), "1")
  assert_eq(listed.val[1].0, "b")
  assert_eq(listed.val[1].1.stringify(), "\"two\"")
  assert_eq(alarm_before.val, None)
  assert_eq(alarm_after.val, Some(1700000000000L))
  assert_eq(alarm_deleted.val, None)
  assert_eq(metas.val[6].contains("\"prefix\":\"a\""), true)
  assert_eq(metas.val[6].contains("\"limit\":10"), true)
  assert_eq(metas.val[8].contains("\"scheduledTime\":1700000000000"), true)
  @transport.reset_for_test()
}

///|
test "durable object server registration and dispatch" {
  @transport.reset_for_test()
  @transport.set_mock_host(
    Some(fn(_op, _meta, _body) {
      Ok(mock_host_response("{\"value\":null}", b""))
    }),
  )
  let seen_class : Ref[String] = { val: "", }
  let seen_do_id : Ref[String] = { val: "", }
  let seen_do_name : Ref[String?] = { val: None, }
  let seen_storage_id : Ref[String] = { val: "", }
  let seen_method : Ref[String] = { val: "", }
  let seen_url : Ref[String] = { val: "", }
  let seen_headers : Ref[Int32] = { val: 0, }
  let seen_body : Ref[String] = { val: "", }
  let alarm_called : Ref[Bool] = { val: false, }
  let alarm_ctx_id : Ref[String] = { val: "", }
  on_durable_object_fetch("Counter", async fn(ctx, req) {
    let _ = ctx.storage.get("__async_probe") catch { _ => None }
    seen_class.val = ctx.class_name
    seen_do_id.val = ctx.do_id
    seen_do_name.val = ctx.do_name
    seen_storage_id.val = ctx.storage.do_id
    seen_method.val = req.http_method
    seen_url.val = req.url
    seen_headers.val = req.headers.length()
    seen_body.val = @runtime.decode_utf8_lossy(req.body)
    DurableObjectResponse::new(
      @runtime.encode_utf8(({ "ok": true } : Json).stringify()),
      status=200,
      headers=[("content-type", "application/json")],
    )
  })
  on_durable_object_alarm("Counter", async fn(ctx) {
    let _ = ctx.storage.get("__async_probe") catch { _ => None }
    alarm_called.val = true
    alarm_ctx_id.val = ctx.do_id
  })
  let in_meta : Ref[String] = { val: "", }
  let in_body : Ref[Bytes] = { val: b"", }
  let done_ok : Ref[Int32] = { val: -1, }
  let done_meta : Ref[String] = { val: "", }
  let done_body : Ref[Bytes] = { val: b"", }
  @transport.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, body) {
      done_ok.val = ok
      done_meta.val = meta
      done_body.val = body
    },
  })
  in_meta.val = "{\"className\":\"Counter\",\"doId\":\"do-1\",\"doName\":\"room-1\",\"method\":\"POST\",\"url\":\"https://do/hello\",\"headers\":[[\"x-h\",\"v\"]]}"
  in_body.val = @runtime.encode_utf8("hi")
  @transport.dispatch(1, @transport.KIND_DO_FETCH)
  assert_eq(done_ok.val, 1)
  assert_eq(done_meta.val.contains("\"status\":200"), true)
  assert_eq(
    done_meta.val.contains("[\"content-type\",\"application/json\"]"),
    true,
  )
  assert_eq(@runtime.decode_utf8_lossy(done_body.val), "{\"ok\":true}")
  assert_eq(seen_class.val, "Counter")
  assert_eq(seen_do_id.val, "do-1")
  assert_eq(seen_do_name.val, Some("room-1"))
  assert_eq(seen_storage_id.val, "do-1")
  assert_eq(seen_method.val, "POST")
  assert_eq(seen_url.val, "https://do/hello")
  assert_eq(seen_headers.val, 1)
  assert_eq(seen_body.val, "hi")
  done_ok.val = -1
  done_meta.val = ""
  done_body.val = b""
  in_meta.val = "{\"className\":\"Counter\",\"doId\":\"do-1\",\"doName\":\"room-1\"}"
  in_body.val = b""
  @transport.dispatch(2, @transport.KIND_DO_ALARM)
  assert_eq(done_ok.val, 1)
  assert_eq(done_meta.val.contains("\"ok\":true"), true)
  assert_eq(done_body.val.length(), 0)
  assert_eq(alarm_called.val, true)
  assert_eq(alarm_ctx_id.val, "do-1")
  @transport.reset_for_test()
}

///|
test "queue consumer dispatch ack retry and batch flags" {
  @transport.reset_for_test()
  let handler_ctx_task : Ref[Int] = { val: -1, }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      if op == "ctx.pass_through_on_exception" {
        let obj = parse_meta_object(meta) catch { _ => Map([]) }
        handler_ctx_task.val = obj_get_int_or(obj, "taskId", -1)
      }
      Ok(mock_host_response("{\"value\":null}", b""))
    }),
  )
  let queue_name : Ref[String] = { val: "", }
  let msg_count : Ref[Int] = { val: 0, }
  let msg0_id : Ref[String] = { val: "", }
  let msg0_ts : Ref[Int64] = { val: 0L, }
  let msg0_attempts : Ref[Int] = { val: 0, }
  let msg0_body : Ref[String] = { val: "", }
  let msg1_body : Ref[String] = { val: "", }
  on_queue(async fn(batch, env, ctx) {
    let _ = env.var_opt("__async_probe") catch { _ => None }
    queue_name.val = batch.queue_name
    msg_count.val = batch.messages.length()
    if batch.messages.length() >= 2 {
      let m0 = batch.messages[0]
      let m1 = batch.messages[1]
      msg0_id.val = m0.id
      msg0_ts.val = m0.timestamp_ms
      msg0_attempts.val = m0.attempts
      msg0_body.val = m0.body.stringify()
      msg1_body.val = m1.body.stringify()
    }
    ctx.pass_through_on_exception()
    batch.ack("id1")
    batch.retry("id2", delay_seconds=10)
  })
  let in_meta : Ref[String] = { val: "", }
  let in_body : Ref[Bytes] = { val: b"", }
  let done_ok : Ref[Int32] = { val: -1, }
  let done_meta : Ref[String] = { val: "", }
  @transport.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, _body) {
      done_ok.val = ok
      done_meta.val = meta
    },
  })
  in_meta.val = "{\"queue\":\"my-queue\",\"messages\":[{\"id\":\"id1\",\"timestamp\":1700000000000,\"attempts\":1,\"body\":{\"x\":1}},{\"id\":\"id2\",\"timestamp\":1700000001000,\"attempts\":2,\"body\":\"hello\"}]}"
  @transport.dispatch(7, @transport.KIND_QUEUE)
  assert_eq(done_ok.val, 1)
  assert_eq(queue_name.val, "my-queue")
  assert_eq(msg_count.val, 2)
  assert_eq(msg0_id.val, "id1")
  assert_eq(msg0_ts.val, 1700000000000L)
  assert_eq(msg0_attempts.val, 1)
  assert_eq(msg0_body.val, "{\"x\":1}")
  assert_eq(msg1_body.val, "\"hello\"")
  assert_eq(handler_ctx_task.val, 7)
  let out = @runtime.parse_json(done_meta.val) catch { _ => Json::null() }
  match out {
    Object(obj) => {
      assert_eq(obj_get_bool_or(obj, "ackAll", true), false)
      assert_eq(obj_get_bool_or(obj, "retryAll", true), false)
      let acks = match obj.get("acks") {
        Some(j) => string_array_from_json(j)
        None => []
      }
      assert_eq(acks.length(), 1)
      assert_eq(acks[0], "id1")
      let retries = match obj.get("retries") {
        Some(Array(arr)) => arr
        _ => []
      }
      assert_eq(retries.length(), 1)
      match retries[0] {
        Object(r) => {
          assert_eq(obj_get_string_or(r, "id", ""), "id2")
          assert_eq(obj_get_int_or(r, "delaySeconds", -1), 10)
        }
        _ => assert_eq(false, true)
      }
    }
    _ => assert_eq(false, true)
  }
  on_queue(async fn(batch, env, _ctx) {
    let _ = env.var_opt("__async_probe") catch { _ => None }
    batch.ack_all()
    batch.retry_all()
  })
  in_meta.val = "{\"queue\":\"my-queue\",\"messages\":[]}"
  @transport.dispatch(8, @transport.KIND_QUEUE)
  assert_eq(done_ok.val, 1)
  let out2 = @runtime.parse_json(done_meta.val) catch { _ => Json::null() }
  match out2 {
    Object(obj) => {
      assert_eq(obj_get_bool_or(obj, "ackAll", false), true)
      assert_eq(obj_get_bool_or(obj, "retryAll", false), true)
    }
    _ => assert_eq(false, true)
  }
  @transport.reset_for_test()
}

///|
test "cron scheduled trigger dispatch" {
  @transport.reset_for_test()
  let seen_task : Ref[Int] = { val: -1, }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      if op == "ctx.pass_through_on_exception" {
        let obj = parse_meta_object(meta) catch { _ => Map([]) }
        seen_task.val = obj_get_int_or(obj, "taskId", -1)
      }
      Ok(mock_host_response("{\"value\":null}", b""))
    }),
  )
  let seen_cron : Ref[String] = { val: "", }
  let seen_time : Ref[Int64] = { val: 0L, }
  on_scheduled(async fn(event, env, ctx) {
    let _ = env.var_opt("__async_probe") catch { _ => None }
    seen_cron.val = event.cron
    seen_time.val = event.scheduled_time_ms
    ctx.pass_through_on_exception()
  })
  let in_meta : Ref[String] = { val: "", }
  let in_body : Ref[Bytes] = { val: b"", }
  let done_ok : Ref[Int32] = { val: -1, }
  let done_meta : Ref[String] = { val: "", }
  @transport.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, _body) {
      done_ok.val = ok
      done_meta.val = meta
    },
  })
  in_meta.val = "{\"cron\":\"*/5 * * * *\",\"scheduledTime\":1700000000000}"
  @transport.dispatch(9, @transport.KIND_SCHEDULED)
  assert_eq(done_ok.val, 1)
  assert_eq(seen_cron.val, "*/5 * * * *")
  assert_eq(seen_time.val, 1700000000000L)
  assert_eq(seen_task.val, 9)
  assert_eq(done_meta.val.contains("\"ok\":true"), true)
  @transport.reset_for_test()
}

///|
test "outbound fetch binding and error propagation" {
  @transport.reset_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  let fail_next : Ref[Bool] = { val: false, }
  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      ops.val.push(op)
      metas.val.push(meta)
      bodies.val.push(body)
      if fail_next.val {
        Err("network down")
      } else if meta.contains("example.com/json") {
        Ok(
          mock_host_response(
            "{\"status\":200,\"headers\":[[\"content-type\",\"application/json\"],[\"X-Custom\",\"abc\"]]}",
            @runtime.encode_utf8("{\"hello\":\"world\"}"),
          ),
        )
      } else {
        Ok(
          mock_host_response(
            "{\"status\":404,\"headers\":[]}",
            @runtime.encode_utf8("nope"),
          ),
        )
      }
    }),
  )
  let status : Ref[Int32] = { val: 0, }
  let text : Ref[String] = { val: "", }
  let ok : Ref[Bool] = { val: false, }
  let json_hello : Ref[String?] = { val: None, }
  let ct : Ref[String?] = { val: None, }
  let custom : Ref[String?] = { val: None, }
  let missing : Ref[String?] = { val: Some("x"), }
  let status2 : Ref[Int32] = { val: 0, }
  let ok2 : Ref[Bool] = { val: true, }
  let error_msg : Ref[String?] = { val: None, }
  @transport.run_async(async fn() noraise {
    let resp = fetch("https://example.com/json") catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    status.val = resp.status
    text.val = resp.text()
    ok.val = resp.ok()
    ct.val = resp.header("content-type")
    custom.val = resp.header("x-custom")
    missing.val = resp.header("missing")
    let parsed = resp.json() catch { _ => Json::null() }
    json_hello.val = match parsed {
      Object(obj) => obj_get_string(obj, "hello")
      _ => None
    }
    let resp2 = fetch(
      "https://example.com/post",
      http_method="POST",
      headers=[("authorization", "Bearer t")],
      body=@runtime.encode_utf8("abc"),
    ) catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    status2.val = resp2.status
    ok2.val = resp2.ok()
    fail_next.val = true
    let _failed : FetchResponse = fetch("https://example.com/err") catch {
      @runtime.HostError(msg) => {
        error_msg.val = Some(msg)
        { status: 0, headers: [], body: b"", }
      }
    }
  })
  assert_eq(status.val, 200)
  assert_eq(text.val, "{\"hello\":\"world\"}")
  assert_eq(ok.val, true)
  assert_eq(json_hello.val, Some("world"))
  assert_eq(ct.val, Some("application/json"))
  assert_eq(custom.val, Some("abc"))
  assert_eq(missing.val, None)
  assert_eq(status2.val, 404)
  assert_eq(ok2.val, false)
  assert_eq(ops.val.length(), 3)
  assert_eq(ops.val[0], "fetch")
  assert_eq(metas.val[1].contains("\"method\":\"POST\""), true)
  assert_eq(metas.val[1].contains("\"authorization\",\"Bearer t\""), true)
  assert_eq(@runtime.decode_utf8_lossy(bodies.val[1]), "abc")
  assert_eq(error_msg.val, Some("network down"))
  @transport.reset_for_test()
}

///|
test "tcp socket connect metadata and read/write error propagation" {
  @transport.reset_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      ops.val.push(op)
      metas.val.push(meta)
      match op {
        "sockets.connect" => Ok(mock_host_response("{\"handle\":7}", b""))
        "sockets.write" | "sockets.read" | "sockets.close" =>
          Err("socket io failure")
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let write_err : Ref[Bool] = { val: false, }
  let read_err : Ref[Bool] = { val: false, }
  let close_err : Ref[Bool] = { val: false, }
  @transport.run_async(async fn() noraise {
    let sock = connect_tcp(
      "example.com",
      443,
      secure_transport="on",
      allow_half_open=true,
    ) catch {
      @runtime.HostError(_) => TcpSocket::{ handle: 0 }
    }
    let _ = sock.write(b"hello") catch {
      @runtime.HostError(_) => write_err.val = true
    }
    let _ : Bytes? = sock.read() catch {
      @runtime.HostError(_) => {
        read_err.val = true
        None
      }
    }
    let _ = sock.close() catch {
      @runtime.HostError(_) => close_err.val = true
    }
  })
  assert_eq(ops.val[0], "sockets.connect")
  assert_eq(metas.val[0].contains("\"hostname\":\"example.com\""), true)
  assert_eq(metas.val[0].contains("\"port\":443"), true)
  assert_eq(metas.val[0].contains("\"secureTransport\":\"on\""), true)
  assert_eq(metas.val[0].contains("\"allowHalfOpen\":true"), true)
  assert_eq(write_err.val, true)
  assert_eq(read_err.val, true)
  assert_eq(close_err.val, true)
  assert_eq(ops.val[3], "sockets.close")
  @transport.reset_for_test()
}

///|
test "tcp socket close succeeds and is repeatable" {
  @transport.reset_for_test()
  let close_calls : Ref[Int32] = { val: 0, }
  @transport.set_mock_host(
    Some(fn(op, _meta, _body) {
      match op {
        "sockets.connect" => Ok(mock_host_response("{\"handle\":11}", b""))
        "sockets.close" => {
          close_calls.val = close_calls.val + 1
          Ok(mock_host_response("{\"ok\":true}", b""))
        }
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let closed : Ref[Bool] = { val: false, }
  @transport.run_async(async fn() noraise {
    let sock = connect_tcp("example.com", 80) catch {
      @runtime.HostError(_) => TcpSocket::{ handle: 0 }
    }
    sock.close() catch {
      @runtime.HostError(_) => ()
    }
    sock.close() catch {
      @runtime.HostError(_) => ()
    }
    closed.val = true
  })
  assert_eq(closed.val, true)
  assert_eq(close_calls.val, 2)
  @transport.reset_for_test()
}

///|
test "fetch_stream returns metadata and body handle on wasm" {
  @transport.reset_for_test()
  let metas : Ref[Array[String]] = { val: [], }
  let stream_ops : Ref[Array[String]] = { val: [], }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      match op {
        "fetch" => {
          metas.val.push(meta)
          if meta.contains("\"url\":\"https://example.com/empty\"") {
            Ok(
              mock_host_response(
                "{\"status\":204,\"url\":\"https://example.com/empty\",\"redirected\":false,\"headers\":[],\"streamHandle\":0}",
                b"",
              ),
            )
          } else {
            Ok(
              mock_host_response(
                "{\"status\":200,\"url\":\"https://example.com/final\",\"redirected\":true,\"headers\":[[\"content-type\",\"text/plain\"],[\"x-test\",\"yes\"]],\"streamHandle\":31}",
                b"",
              ),
            )
          }
        }
        "stream.read_all" => {
          stream_ops.val.push(op)
          Ok(mock_host_response("{\"ok\":true}", @runtime.encode_utf8("streamed-fetch")))
        }
        "stream.cancel" => {
          stream_ops.val.push(op)
          Ok(mock_host_response("{\"ok\":true}", b""))
        }
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let status : Ref[Int32] = { val: 0, }
  let url : Ref[String] = { val: "", }
  let redirected : Ref[Bool] = { val: false, }
  let ok_flag : Ref[Bool] = { val: false, }
  let header_ct : Ref[String?] = { val: None, }
  let header_missing : Ref[String?] = { val: Some("x"), }
  let text_val : Ref[String?] = { val: None, }
  let empty_text : Ref[String?] = { val: None, }
  let canceled : Ref[Bool] = { val: false, }
  @transport.run_async(async fn() noraise {
    let resp = fetch_stream(
      "https://example.com/start",
      timeout_ms=50,
      redirect="manual",
    ) catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_handle(0),
      }
    }
    status.val = resp.status
    url.val = resp.url
    redirected.val = resp.redirected
    ok_flag.val = resp.ok()
    header_ct.val = resp.header("content-type")
    header_missing.val = resp.header("missing")
    text_val.val = Some(resp.text() catch { _ => "" })
    let empty_resp = fetch_stream("https://example.com/empty") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_handle(0),
      }
    }
    empty_text.val = Some(empty_resp.text() catch { _ => "" })
    let cancel_resp = fetch_stream("https://example.com/start") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_handle(0),
      }
    }
    cancel_resp.cancel() catch { _ => () }
    canceled.val = true
  })
  assert_eq(status.val, 200)
  assert_eq(url.val, "https://example.com/final")
  assert_eq(redirected.val, true)
  assert_eq(ok_flag.val, true)
  assert_eq(header_ct.val, Some("text/plain"))
  assert_eq(header_missing.val, None)
  assert_eq(text_val.val, Some("streamed-fetch"))
  assert_eq(empty_text.val, Some(""))
  assert_eq(canceled.val, true)
  assert_eq(metas.val.length(), 3)
  assert_eq(metas.val[0].contains("\"streamResponse\":true"), true)
  assert_eq(metas.val[0].contains("\"timeoutMs\":50"), true)
  assert_eq(metas.val[0].contains("\"redirect\":\"manual\""), true)
  assert_eq(stream_ops.val.length(), 2)
  assert_eq(stream_ops.val[0], "stream.read_all")
  assert_eq(stream_ops.val[1], "stream.cancel")
  @transport.reset_for_test()
}

///|
test "structured logging emits core.log with levels and optional data on wasm" {
  @transport.reset_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      ops.val.push(op)
      metas.val.push(meta)
      Ok(mock_host_response("{\"ok\":true}", b""))
    }),
  )
  @runtime.log_info("hello")
  @runtime.log_info(
    "with-data",
    data={ "n": 3 },
  )
  @runtime.log_warn("warned")
  @runtime.log_error("failed", data=Json::string("boom"))
  assert_eq(ops.val.length(), 4)
  assert_eq(ops.val[0], "core.log")
  assert_eq(ops.val[1], "core.log")
  assert_eq(ops.val[2], "core.log")
  assert_eq(ops.val[3], "core.log")
  assert_eq(metas.val[0].contains("\"level\":\"info\""), true)
  assert_eq(metas.val[0].contains("\"event\":\"hello\""), true)
  assert_eq(metas.val[0].contains("\"data\""), false)
  assert_eq(metas.val[1].contains("\"data\":{\"n\":3}"), true)
  assert_eq(metas.val[2].contains("\"level\":\"warn\""), true)
  assert_eq(metas.val[2].contains("\"event\":\"warned\""), true)
  assert_eq(metas.val[3].contains("\"level\":\"error\""), true)
  assert_eq(metas.val[3].contains("\"data\":\"boom\""), true)
  // Logging is infallible: a failing host transport must be swallowed.
  @transport.set_mock_host(
    Some(fn(_op, _meta, _body) { Err("log transport failed") }),
  )
  @runtime.log_error("still-safe")
  @transport.reset_for_test()
}

///|
test "queue consumer decodes binary body_bytes slices without corrupting JSON" {
  @transport.reset_for_test()
  let seen : Ref[Array[(String, String, Bytes?)]] = { val: [] }
  on_queue(fn(batch, _env, _ctx) {
    for m in batch.messages {
      seen.val.push((m.id, m.body.stringify(), m.body_bytes))
    }
    batch.ack("bin1")
    batch.retry_all()
  })
  let in_meta : Ref[String] = { val: "" }
  let in_body : Ref[Bytes] = { val: b"" }
  let done_ok : Ref[Int32] = { val: -1 }
  let done_meta : Ref[String] = { val: "" }
  @transport.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, _body) {
      done_ok.val = ok
      done_meta.val = meta
    },
  })
  in_meta.val = "{\"queue\":\"q-bin\",\"messages\":[{\"id\":\"bin1\",\"timestamp\":1700000000000,\"attempts\":1,\"body\":null,\"bodyOffset\":0,\"bodyLength\":3},{\"id\":\"empty-bin\",\"timestamp\":1700000000001,\"attempts\":1,\"body\":null,\"bodyOffset\":3,\"bodyLength\":0},{\"id\":\"json1\",\"timestamp\":1700000000002,\"attempts\":2,\"body\":{\"k\":\"v\"}},{\"id\":\"bin2\",\"timestamp\":1700000000003,\"attempts\":1,\"body\":null,\"bodyOffset\":3,\"bodyLength\":2}]}"
  in_body.val = b"\x00\x01\xff\xde\xad"
  @transport.dispatch(21, @transport.KIND_QUEUE)
  assert_eq(done_ok.val, 1)
  assert_eq(seen.val.length(), 4)
  assert_eq(seen.val[0], ("bin1", "null", Some(b"\x00\x01\xff")))
  assert_eq(seen.val[1], ("empty-bin", "null", Some(b"")))
  assert_eq(seen.val[2], ("json1", "{\"k\":\"v\"}", None))
  assert_eq(seen.val[3], ("bin2", "null", Some(b"\xde\xad")))
  assert_eq(done_meta.val.contains("\"retryAll\":true"), true)
  assert_eq(done_meta.val.contains("\"acks\":[\"bin1\"]"), true)
  @transport.reset_for_test()
}

///|
test "on_tail supports timestamp aliases and decimal/scientific numeric strings on wasm-gc" {
  @transport.reset_for_test()
  let timestamps : Ref[Array[Int64]] = { val: [] }
  on_tail(fn(events, _env, _ctx) {
    for ev in events {
      timestamps.val.push(ev.event_timestamp)
    }
  })
  let in_meta : Ref[String] = { val: "" }
  let done_ok : Ref[Int32] = { val: -1 }
  @transport.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { b"" },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, _meta, _body) { done_ok.val = ok },
  })
  in_meta.val = "{\"events\":[{\"eventTimestamp\":1700000000000},{\"event_timestamp\":1700000000001},{\"timestamp\":1700000000002},{\"eventTimestamp\":null,\"event_timestamp\":null,\"timestamp\":\"1700000000003.75\"},{\"eventTimestamp\":\"1.7e12\"},{\"event_timestamp\":\"1.7E+12\"},{\"timestamp\":\"-2.5e3\"},{\"eventTimestamp\":\".5e2\"},{\"eventTimestamp\":\"+42.\"},{\"eventTimestamp\":\"001.5e2\"},{\"eventTimestamp\":\"not-a-num\"},{\"eventTimestamp\":\"1e999\"}]}"
  @transport.dispatch(22, @transport.KIND_TAIL)
  assert_eq(done_ok.val, 1)
  assert_eq(
    timestamps.val,
    [
      1700000000000L,
      1700000000001L,
      1700000000002L,
      1700000000003L,
      1700000000000L,
      1700000000000L,
      -2500L,
      50L,
      42L,
      150L,
      0L,
      0L,
    ],
  )
  @transport.reset_for_test()
}
