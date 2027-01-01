///|
test "TestEnv env vars, fetch mock, and DO storage end-to-end" {
  let test_env = TestEnv::new()
    .with_var("GREETING", "hello")
    .with_do_storage("DO")
    .with_fetch_mock(fn(url, http_method, headers, body) {
      let _ = (http_method, headers)
      if url.contains("upstream") {
        (200, [("content-type", "text/plain")], body)
      } else {
        (404, [], b"")
      }
    })
  test_env.do_storage_put("DO", "seed", Json::string("initial"))
  let handler = async fn(
    req : @http.Request,
    env : @workers.Env,
    ctx : @workers.ExecutionContext,
  ) {
    let _ = ctx
    let greeting_text = env.var_opt("GREETING").unwrap_or("missing")
    let do_ctx = test_env.do_context(env, "DO")
    let seeded = match (do_ctx.storage.get("seed") catch { _ => None }) {
      Some(String(s)) => s
      _ => ""
    }
    do_ctx.storage.put("last", Json::string(greeting_text)) catch {
      _ => ()
    }
    let last = match (do_ctx.storage.get("last") catch { _ => None }) {
      Some(String(s)) => s
      _ => ""
    }
    let payload = req.json() catch { _ => Json::null() }
    let payload_name = match payload {
      Object(obj) =>
        match obj.get("name") {
          Some(String(s)) => s
          _ => ""
        }
      _ => ""
    }
    let upstream = @http.fetch(
      "https://example.com/upstream",
      http_method="POST",
      body=@workers.encode_utf8(payload_name),
    ) catch {
      _ => @http.Response::new(b"", status=0)
    }
    @http.Response::json(
      {
        "greeting": greeting_text,
        "seeded": seeded,
        "last": last,
        "upstream": upstream.read_text(),
        "payload_name": payload_name,
      },
      status=201,
    )
  }
  let req = test_json_request("https://example.com/run", { "name": "bob" })
  let resp = test_env.dispatch_request(handler, req)
  assert_eq(resp.status, 201)
  assert_eq(
    resp.header("content-type"),
    Some("application/json; charset=utf-8"),
  )
  let body = @workers.parse_json(resp.body_text()) catch { _ => Json::null() }
  match body {
    Object(obj) => {
      assert_eq(obj.get("greeting"), Some(Json::string("hello")))
      assert_eq(obj.get("seeded"), Some(Json::string("initial")))
      assert_eq(obj.get("last"), Some(Json::string("hello")))
      assert_eq(obj.get("upstream"), Some(Json::string("bob")))
      assert_eq(obj.get("payload_name"), Some(Json::string("bob")))
    }
    _ => assert_true(false)
  }
  assert_eq(test_env.do_storage_get("DO", "last"), Some(Json::string("hello")))
  assert_eq(
    test_env.do_storage_get("DO", "seed"),
    Some(Json::string("initial")),
  )
}

///|
test "TestEnv run with fetch mock and router" {
  let test_env = TestEnv::new()
    .with_var("ROUTE", "ok")
    .with_fetch_mock(fn(url, http_method, headers, body) {
      let _ = (http_method, headers)
      if url.contains("upstream") {
        (200, [("content-type", "text/plain")], body)
      } else {
        (404, [], b"")
      }
    })
  let router : @router.Router[@workers.Env] = @router.Router::new()
  let _ = router.get("/ping", async fn(_req, env, _ctx) {
    let route_text = env.var_opt("ROUTE").unwrap_or("")
    let upstream = @http.fetch(
      "https://example.com/upstream",
      http_method="POST",
      body=@workers.encode_utf8("echo"),
    ) catch {
      _ => @http.Response::new(b"", status=0)
    }
    @http.Response::json({
      "route": route_text,
      "upstream_status": upstream.status,
      "upstream_body": upstream.read_text(),
    })
  })
  let handler = async fn(
    req : @http.Request,
    env : @workers.Env,
    ctx : @workers.ExecutionContext,
  ) {
    router.handle(req, env, ctx)
  }
  let req = test_request("https://example.com/ping?x=1")
  let resp = test_env.dispatch_request(handler, req)
  assert_eq(resp.status, 200)
  let body = @workers.parse_json(resp.body_text()) catch { _ => Json::null() }
  match body {
    Object(obj) => {
      assert_eq(obj.get("route"), Some(Json::string("ok")))
      assert_eq(obj.get("upstream_status"), Some(Json::number(200.0)))
      assert_eq(obj.get("upstream_body"), Some(Json::string("echo")))
    }
    _ => assert_true(false)
  }
}

///|
test "TestEnv outbound fetch mock (body echo)" {
  let env = TestEnv::new().with_fetch_mock(fn(url, _method, _headers, body) {
    if url.contains("echo") {
      (200, [("content-type", "text/plain")], body)
    } else {
      (404, [], b"")
    }
  })
  let upstream : Ref[String] = { val: "", }
  env.run(async fn(env, ctx) {
    let _ = (env, ctx)
    let resp = @http.fetch(
      "https://x/echo",
      http_method="POST",
      body=@workers.encode_utf8("hello"),
    ) catch {
      _ => @http.Response::new(b"", status=0)
    }
    upstream.val = resp.read_text()
  })
  assert_eq(upstream.val, "hello")
}

///|
test "TestEnv DO storage + alarms via TestEnv helpers (all targets)" {
  let env = TestEnv::new().with_do_storage("do-1")
  env.do_storage_put("do-1", "b", Json::string("two"))
  env.do_storage_put("do-1", "a", Json::string("one"))
  assert_eq(env.do_storage_get("do-1", "a"), Some(Json::string("one")))
  let listed = env.do_storage_list("do-1")
  assert_eq(listed.length(), 2)
  assert_eq(listed[0].0, "a")
  assert_eq(listed[1].0, "b")
  assert_eq(env.do_storage_delete("do-1", "a"), true)
  assert_eq(env.do_storage_delete("do-1", "a"), false)
  env.do_storage_put("do-1", "c", Json::string("three"))
  env.do_storage_delete_all("do-1")
  assert_eq(env.do_storage_list("do-1").length(), 0)
  assert_eq(env.do_alarm_get("do-1"), None)
  env.do_alarm_set("do-1", 123L)
  assert_eq(env.do_alarm_get("do-1"), Some(123L))
  env.do_alarm_delete("do-1")
  assert_eq(env.do_alarm_get("do-1"), None)
}

///|
test "TestEnv SQL mock configured + unconfigured raises (all targets)" {
  let env = TestEnv::new().with_sql_rows("SELECT 1", [{ "one": 1 }])
  let rows = env.sql_exec("do-1", "SELECT 1", []) catch { _ => [] }
  assert_eq(rows.length(), 1)
  let raised : Ref[Bool] = { val: false, }
  let _ = env.sql_exec("do-1", "SELECT nope", []) catch {
    _ => {
      raised.val = true
      []
    }
  }
  assert_eq(raised.val, true)
}

///|
async test "TestEnv run_async awaits work" {
  let env = TestEnv::new().with_do_storage("DO")
  env.do_storage_put("DO", "k", Json::string("v"))
  let got : Ref[Json?] = { val: None, }
  env.run_async(async fn(e, ctx) {
    let _ = ctx
    let do_ctx = env.do_context(e, "DO")
    got.val = do_ctx.storage.get("k") catch { _ => None }
  }) catch {
    _ => ()
  }
  assert_eq(got.val, Some(Json::string("v")))
}

///|
async test "TestEnv run_async drains nested wait_until (all targets)" {
  let env = TestEnv::new().with_do_storage("DO")
  env.do_storage_put("DO", "k", Json::string("v"))
  let outer : Ref[Bool] = { val: false, }
  let inner : Ref[Bool] = { val: false, }
  env.run_async(async fn(e, ctx) {
    let do_ctx = env.do_context(e, "DO")
    let _ = do_ctx.storage.get("k") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      let _ = do_ctx.storage.get("k") catch { _ => None }
      ctx.wait_until(async fn() noraise {
        let _ = do_ctx.storage.get("k") catch { _ => None }
        inner.val = true
      })
      outer.val = true
    })
  }) catch {
    _ => ()
  }
  assert_eq(outer.val, true)
  assert_eq(inner.val, true)
}

///|
async test "TestEnv run_async extracts state even when work raises (all targets)" {
  let env = TestEnv::new().with_do_storage("DO")
  let mutated : Ref[Bool] = { val: false, }
  let raised : Ref[Bool] = { val: false, }
  env.run_async(async fn(e, ctx) {
    let _ = ctx
    let do_ctx = env.do_context(e, "DO")
    do_ctx.storage.put("k", Json::string("v")) catch {
      _ => ()
    }
    mutated.val = true
    raise @cf_sys.CfError::from_message("boom")
  }) catch {
    _ => raised.val = true
  }
  assert_eq(raised.val, true)
  assert_eq(mutated.val, true)
  assert_eq(env.do_storage_get("DO", "k"), Some(Json::string("v")))
}

///|
test "TestEnv DO storage via do_context binding (all targets)" {
  let test_env = TestEnv::new().with_do_storage("do-1")
  test_env.do_storage_put("do-1", "seed", Json::string("s"))
  let got : Ref[Json?] = { val: None, }
  let deleted : Ref[Bool] = { val: false, }
  let alarm : Ref[Int64?] = { val: None, }
  test_env.run(async fn(env, ctx) {
    let _ = ctx
    let do_ctx = test_env.do_context(env, "do-1")
    let storage = do_ctx.storage
    got.val = storage.get("seed") catch { _ => None }
    storage.put("k", Json::string("v")) catch {
      _ => ()
    }
    deleted.val = storage.delete("seed") catch { _ => false }
    storage.set_alarm(123L) catch {
      _ => ()
    }
    alarm.val = storage.get_alarm() catch { _ => None }
  })
  assert_eq(got.val, Some(Json::string("s")))
  assert_eq(deleted.val, true)
  assert_eq(test_env.do_storage_get("do-1", "k"), Some(Json::string("v")))
  assert_eq(test_env.do_storage_get("do-1", "seed"), None)
  assert_eq(alarm.val, Some(123L))
  assert_eq(test_env.do_alarm_get("do-1"), Some(123L))
}

///|
test "TestEnv DO SQL via do_context binding (all targets)" {
  let test_env = TestEnv::new()
    .with_do_storage("do-1")
    .with_sql_rows("SELECT 1", [{ "one": 1 }])
  let rows_count : Ref[Int32] = { val: 0, }
  let raised : Ref[Bool] = { val: false, }
  test_env.run(fn(env, ctx) {
    let _ = ctx
    let do_ctx = test_env.do_context(env, "do-1")
    let sql = do_ctx.storage.sql
    let res = sql.exec("SELECT 1") catch {
      _ => { rows: [], column_names: [], rows_read: 0L, rows_written: 0L, }
    }
    rows_count.val = res.rows.length()
    let _ = sql.exec("SELECT nope") catch {
      _ => {
        raised.val = true
        { rows: [], column_names: [], rows_read: 0L, rows_written: 0L, }
      }
    }
  })
  assert_eq(rows_count.val, 1)
  assert_eq(raised.val, true)
}

///|
test "TestEnv DO sync KV and transaction_sync commit + rollback (both targets)" {
  let test_env = TestEnv::new().with_do_storage("do-sync")
  let committed_val : Ref[Json?] = { val: None, }
  let rolled_back_val : Ref[Json?] = { val: Some(Json::string("stale")), }
  let listed_count : Ref[Int32] = { val: 0, }
  let caught_err : Ref[Bool] = { val: false, }
  test_env.run(fn(env, _ctx) {
    let do_ctx = test_env.do_context(env, "do-sync")
    let _ = do_ctx.storage.transaction_sync(() => {
      do_ctx.storage.kv.put("k:1", Json::number(10.0))
      do_ctx.storage.kv.put("k:2", Json::number(20.0))
    }) catch {
      _ => ()
    }
    committed_val.val = do_ctx.storage.kv.get("k:1") catch { _ => None }
    listed_count.val = (do_ctx.storage.kv.list(prefix="k:") catch { _ => [] }).length()
    let _ = do_ctx.storage.transaction_sync(() => {
      do_ctx.storage.kv.put("k:rollback", Json::string("should-not-persist"))
      fail("abort tx")
    }) catch {
      _ => caught_err.val = true
    }
    rolled_back_val.val = do_ctx.storage.kv.get("k:rollback") catch {
      _ => Some(Json::string("err"))
    }
  })
  assert_eq(committed_val.val, Some(Json::number(10.0)))
  assert_eq(listed_count.val, 2)
  assert_eq(caught_err.val, true)
  assert_eq(rolled_back_val.val, None)
}

///|
test "TestEnv DO block_concurrency_while via do_context (all targets)" {
  let test_env = TestEnv::new().with_do_storage("do-1")
  let result : Ref[Int32] = { val: 0, }
  test_env.run(async fn(env, ctx) {
    let _ = ctx
    let do_ctx = test_env.do_context(env, "do-1")
    let r = do_ctx.block_concurrency_while(async fn() {
      let _ = do_ctx.storage.get("k") catch { _ => None }
      42
    }) catch {
      _ => -1
    }
    result.val = r
  })
  assert_eq(result.val, 42)
}

///|
test "TestEnv delete_alarm clears do_alarm_get after run (all targets)" {
  let test_env = TestEnv::new().with_do_storage("do-1")
  test_env.do_alarm_set("do-1", 999L)
  test_env.run(async fn(env, ctx) {
    let _ = ctx
    let do_ctx = test_env.do_context(env, "do-1")
    do_ctx.storage.delete_alarm() catch {
      _ => ()
    }
  })
  assert_eq(test_env.do_alarm_get("do-1"), None)
}

///|
test "TestEnv unconfigured DO storage, alarm, and SQL ops raise CfError (all targets)" {
  let test_env = TestEnv::new().with_sql_rows("SELECT 1", [{ "one": 1 }])
  let errs : Ref[Int32] = { val: 0, }
  test_env.run(async fn(env, _ctx) {
    let do_ctx = test_env.do_context(env, "unconfigured-do")
    let storage = do_ctx.storage
    let _ = storage.get("k") catch {
      _ => {
        errs.val += 1
        None
      }
    }
    storage.put("k", Json::string("v")) catch {
      _ => errs.val += 1
    }
    let _ = storage.delete("k") catch {
      _ => {
        errs.val += 1
        false
      }
    }
    let _ = storage.list() catch {
      _ => {
        errs.val += 1
        []
      }
    }
    storage.set_alarm(123L) catch {
      _ => errs.val += 1
    }
    let _ = storage.get_alarm() catch {
      _ => {
        errs.val += 1
        None
      }
    }
    storage.delete_alarm() catch {
      _ => errs.val += 1
    }
    let _ = storage.sql.exec("SELECT 1") catch {
      _ => {
        errs.val += 1
        { rows: [], column_names: [], rows_read: 0L, rows_written: 0L, }
      }
    }
    let _ = storage.sql.database_size() catch {
      _ => {
        errs.val += 1
        0L
      }
    }
  })
  assert_eq(errs.val, 9)
  assert_eq(test_env.do_alarm_get("unconfigured-do"), None)
}

///|
async test "TestEnv unconfigured DO put in run_async does not poison env (all targets)" {
  let test_env = TestEnv::new().with_do_storage("DO")
  let put_err : Ref[Bool] = { val: false, }
  test_env.run_async(async fn(env, _ctx) {
    let do_ctx = test_env.do_context(env, "DO")
    do_ctx.storage.put("before", Json::string("saved")) catch {
      _ => ()
    }
    let missing_ctx = test_env.do_context(env, "missing-do")
    missing_ctx.storage.put("x", Json::string("y")) catch {
      _ => put_err.val = true
    }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(put_err.val, true)
  assert_eq(
    test_env.do_storage_get("DO", "before"),
    Some(Json::string("saved")),
  )
  // Subsequent run_async must not block or fail.
  let after_read : Ref[Json?] = { val: None, }
  test_env.run_async(async fn(env, _ctx) {
    let do_ctx = test_env.do_context(env, "DO")
    after_read.val = do_ctx.storage.get("before") catch { _ => None }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(after_read.val, Some(Json::string("saved")))
}

///|
test "TestEnv negative DO storage list limit rejected (all targets)" {
  let test_env = TestEnv::new().with_do_storage("do-1")
  test_env.do_storage_put("do-1", "a", Json::number(1.0))

  let do_neg_err : Ref[Bool] = { val: false, }

  test_env.run(async fn(env, _ctx) {
    let do_ctx = test_env.do_context(env, "do-1")
    let _ = do_ctx.storage.list(limit=-1) catch {
      _ => {
        do_neg_err.val = true
        []
      }
    }
  })

  assert_eq(do_neg_err.val, true)
}

///|
test "TestEnv fetch normalizes method and strips GET/HEAD body (all targets)" {
  let seen_methods : Array[String] = []
  let seen_bodies : Array[Int32] = []
  let env = TestEnv::new().with_fetch_mock(fn(
    _url,
    http_method,
    _headers,
    body,
  ) {
    seen_methods.push(http_method)
    seen_bodies.push(body.length())
    (200, [], b"ok")
  })
  env.run(async fn(_env, _ctx) {
    let _ = @http.fetch(
      "https://example.com/a",
      http_method="get",
      body=@workers.encode_utf8("ignored"),
    ) catch {
      _ => @http.Response::new(b"", status=0)
    }
    let _ = @http.fetch(
      "https://example.com/b",
      http_method="head",
      body=@workers.encode_utf8("ignored"),
    ) catch {
      _ => @http.Response::new(b"", status=0)
    }
    let _ = @http.fetch(
      "https://example.com/c",
      http_method="post",
      body=@workers.encode_utf8("kept"),
    ) catch {
      _ => @http.Response::new(b"", status=0)
    }
  })
  assert_eq(seen_methods, ["GET", "HEAD", "POST"])
  assert_eq(seen_bodies, [0, 0, 4])
}

///|
async test "TestEnv nested run_async rejected without deadlock (all targets)" {
  let env1 = TestEnv::new().with_do_storage("DO")
  let env2 = TestEnv::new()
  let nested_err : Ref[Bool] = { val: false, }
  env1.run_async(async fn(e, _ctx) {
    let do_ctx = env1.do_context(e, "DO")
    do_ctx.storage.put("outer", Json::string("ok")) catch {
      _ => ()
    }
    env2.run_async(fn(_e2, _c2) { () }) catch {
      @cf_sys.CfError(_, ..) => nested_err.val = true
      _ => ()
    }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(nested_err.val, true)
  assert_eq(env1.do_storage_get("DO", "outer"), Some(Json::string("ok")))
}

///|
test "TestEnv run_async inside sync run rejected immediately (all targets)" {
  let env1 = TestEnv::new()
  let env2 = TestEnv::new()
  let nested_err : Ref[Bool] = { val: false, }
  env1.run(async fn(_env, _ctx) {
    env2.run_async(fn(_e2, _c2) { () }) catch {
      @cf_sys.CfError(_, ..) => nested_err.val = true
      _ => ()
    }
  })
  assert_eq(nested_err.val, true)
}

///|
test "TestEnv DO SQL column_names empty for non-object array rows (all targets)" {
  let env = TestEnv::new()
    .with_do_storage("do-arr")
    .with_sql_rows("SELECT ARR", [
      Json::array([Json::number(1.0), Json::number(2.0)]),
    ])
  let cols : Ref[Array[String]] = { val: ["sentinel"], }
  env.run(fn(e, _ctx) {
    let do_ctx = env.do_context(e, "do-arr")
    let res = do_ctx.storage.sql.exec("SELECT ARR") catch {
      _ => { rows: [], column_names: ["err"], rows_read: 0L, rows_written: 0L, }
    }
    cols.val = res.column_names
  })
  assert_eq(cols.val, [])
}

///|
async test "TestEnv nested run_async inside ctx.wait_until rejected without deadlock (all targets)" {
  let env1 = TestEnv::new()
  let env2 = TestEnv::new()
  let nested_err : Ref[Bool] = { val: false, }
  env1.run_async(fn(_e, ctx) {
    ctx.wait_until(async fn() noraise {
      env2.run_async(fn(_e2, _c2) { () }) catch {
        @cf_sys.CfError(_, ..) => nested_err.val = true
        _ => ()
      }
    })
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(nested_err.val, true)
}

///|
test "test_request and test_json_request accept Map headers via &ToHeaders" {
  let req = test_request("https://example.com/check", http_method="OPTIONS", headers={
    "origin": "https://app.example.com",
    "x-req": "1",
  })
  assert_eq(req.header("origin"), Some("https://app.example.com"))
  assert_eq(req.header("x-req"), Some("1"))

  let json_req = test_json_request(
    "https://example.com/items",
    { "title": "hello" },
    headers={ "x-auth": "tok" },
  )
  assert_eq(json_req.header("content-type"), Some("application/json"))
  assert_eq(json_req.header("x-auth"), Some("tok"))
}

///|
test "TestEnv fetch mock supports unified &FetchInput (String, Url, Request with preservation and overrides)" {
  let seen : Array[(String, String, String, String)] = []
  let env = TestEnv::new().with_fetch_mock(fn(url, http_method, headers, body) {
    let hdr_str = headers.map(fn(p) { "\{p.0}=\{p.1}" }).join(",")
    seen.push((url, http_method, hdr_str, @workers.decode_utf8_lossy(body)))
    (200, [], @workers.encode_utf8("\{http_method}:\{url}"))
  })
  env.run(async fn(_e, _ctx) {
    let _ = @http.fetch("https://example.com/str")
    let _ = @http.fetch(@http.Url::parse("https://example.com/url?k=1"))
    let post_req = test_request(
      "https://example.com/req",
      http_method="POST",
      headers=[("x-tok", "secret")],
      body=@workers.encode_utf8("req-body"),
    )
    let _ = @http.fetch(post_req)
    let _ = @http.fetch(
      post_req,
      http_method="PUT",
      headers=[("x-override", "1")],
      body=@workers.encode_utf8("put-body"),
    )
  })
  assert_eq(seen.length(), 4)
  assert_eq(seen[0], ("https://example.com/str", "GET", "", ""))
  assert_eq(seen[1], ("https://example.com/url?k=1", "GET", "", ""))
  assert_eq(
    seen[2],
    ("https://example.com/req", "POST", "x-tok=secret", "req-body"),
  )
  assert_eq(
    seen[3],
    ("https://example.com/req", "PUT", "x-override=1", "put-body"),
  )
}
