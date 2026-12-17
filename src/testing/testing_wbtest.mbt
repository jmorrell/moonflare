///|
test "TestEnv env vars, kv, r2, queue, d1 end-to-end" {
  let test_env = TestEnv::new()
    .with_var("GREETING", "hello")
    .with_kv("KV")
    .with_r2("R2")
    .with_queue("QUEUE")
    .with_d1_mock("DB", fn(sql, params) {
      let _ = params
      if sql.contains("FROM items") {
        [
          Json::object(
            Map([
              ("id", Json::number(1.0)),
              ("name", Json::string("alice")),
            ]),
          ),
        ]
      } else {
        []
      }
    })
  test_env.kv_put("KV", "seed", "initial")
  test_env.r2_put("R2", "seed.txt", @runtime.encode_utf8("seed-body"))
  let handler = async fn(
    req : @http.Request,
    env : @runtime.Env,
    ctx : @runtime.ExecutionContext,
  ) {
    let _ = ctx
    let greeting = env.var_opt("GREETING") catch { _ => None }
    let greeting_text = match greeting {
      Some(v) => v
      None => "missing"
    }
    let ns = @bindings.kv(env, "KV")
    let seeded = ns.get("seed") catch { _ => None }
    ns.put("last", greeting_text) catch { _ => () }
    let last = ns.get("last") catch { _ => None }
    let bucket = @bindings.r2(env, "R2")
    let _ = bucket.put_text(
      "out.txt",
      "saved",
      content_type="text/plain",
    ) catch {
      _ => {
        key: "",
        size: 0,
        etag: "",
        http_metadata: Map([]),
        custom_metadata: Map([]),
      }
    }
    let out_text = bucket.get_text("out.txt") catch { _ => None }
    let q = @bindings.queue(env, "QUEUE")
    q.send(Json::object(Map([("event", Json::string("done"))]))) catch {
      _ => ()
    }
    let db = @bindings.d1(env, "DB")
    let stmt = db
      .prepare("SELECT id, name FROM items WHERE id = ?")
      .bind_one(Json::number(1.0))
    let rows = stmt.all() catch {
      _ => {
        results: [],
        success: false,
        meta: { changes: 0, last_row_id: 0L, duration: 0.0 },
      }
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
    let out : Map[String, Json] = Map([])
    out.set("greeting", Json::string(greeting_text))
    out.set("seeded", Json::string(match seeded { Some(v) => v; None => "" }))
    out.set("last", Json::string(match last { Some(v) => v; None => "" }))
    out.set("r2", Json::string(match out_text { Some(v) => v; None => "" }))
    out.set("queue_count", Json::number(1.0))
    out.set("row_count", Json::number(rows.results.length().to_double()))
    out.set(
      "row_name",
      match rows.results.length() {
        0 => Json::string("")
        _ =>
          match rows.results[0] {
            Object(row) =>
              match row.get("name") {
                Some(String(s)) => Json::string(s)
                _ => Json::string("")
              }
            _ => Json::string("")
          }
      },
    )
    out.set("payload_name", Json::string(payload_name))
    @http.Response::json(Json::object(out), status=201)
  }
  let req = test_json_request(
    "https://example.com/run",
    Json::object(Map([("name", Json::string("bob"))])),
  )
  let resp = test_env.dispatch_request(handler, req)
  assert_eq(resp.status, 201)
  assert_eq(resp.header("content-type"), Some("application/json; charset=utf-8"))
  let body = @runtime.parse_json(resp.body_text()) catch { _ => Json::null() }
  match body {
    Object(obj) => {
      assert_eq(obj.get("greeting"), Some(Json::string("hello")))
      assert_eq(obj.get("seeded"), Some(Json::string("initial")))
      assert_eq(obj.get("last"), Some(Json::string("hello")))
      assert_eq(obj.get("r2"), Some(Json::string("saved")))
      assert_eq(obj.get("queue_count"), Some(Json::number(1.0)))
      assert_eq(obj.get("row_count"), Some(Json::number(1.0)))
      assert_eq(obj.get("row_name"), Some(Json::string("alice")))
      assert_eq(obj.get("payload_name"), Some(Json::string("bob")))
    }
    _ => assert_true(false)
  }
  assert_eq(test_env.kv_get("KV", "last"), Some("hello"))
  assert_eq(test_env.kv_get("KV", "seed"), Some("initial"))
  assert_eq(test_env.kv_get("KV", "missing"), None)
  match test_env.r2_get("R2", "out.txt") {
    Some(bytes) => assert_eq(@runtime.decode_utf8_lossy(bytes), "saved")
    None => assert_true(false)
  }
  match test_env.r2_get("R2", "seed.txt") {
    Some(bytes) => assert_eq(@runtime.decode_utf8_lossy(bytes), "seed-body")
    None => assert_true(false)
  }
  let sent = test_env.queue_messages("QUEUE")
  assert_eq(sent.length(), 1)
  match sent[0] {
    Object(msg) =>
      assert_eq(msg.get("event"), Some(Json::string("done")))
    _ => assert_true(false)
  }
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
  let router = @router.Router::new().get("/ping", async fn(_req, env, _ctx) {
    let route = env.var_opt("ROUTE") catch { _ => None }
    let route_text = match route {
      Some(v) => v
      None => ""
    }
    let upstream = @bindings.fetch(
      "https://example.com/upstream",
      http_method="POST",
      body=@runtime.encode_utf8("echo"),
    ) catch {
      _ => { status: 0, headers: [], body: b"" }
    }
    let out : Map[String, Json] = Map([])
    out.set("route", Json::string(route_text))
    out.set("upstream_status", Json::number(upstream.status.to_double()))
    out.set("upstream_body", Json::string(upstream.text()))
    @http.Response::json(Json::object(out))
  })
  let handler = async fn(
    req : @http.Request,
    env : @runtime.Env,
    ctx : @runtime.ExecutionContext,
  ) {
    router.handle(req, env, ctx)
  }
  let req = test_request("https://example.com/ping?x=1")
  let resp = test_env.dispatch_request(handler, req)
  assert_eq(resp.status, 200)
  let body = @runtime.parse_json(resp.body_text()) catch { _ => Json::null() }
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
test "TestEnv KV parity: sorted list + prefix + limit + cursor pagination" {
  let env = TestEnv::new().with_kv("KV")
  env.kv_put("KV", "c", "three")
  env.kv_put("KV", "a", "one")
  env.kv_put("KV", "b", "two")
  env.kv_put("KV", "x", "ex")

  let got_a : Ref[String?] = { val: None }
  let got_missing : Ref[String?] = { val: Some("sentinel") }
  let full : Ref[@bindings.KvListResult] = {
    val: { keys: [], list_complete: true, cursor: None }
  }
  let paged : Ref[@bindings.KvListResult] = {
    val: { keys: [], list_complete: true, cursor: None }
  }
  let paged2 : Ref[@bindings.KvListResult] = {
    val: { keys: [], list_complete: true, cursor: None }
  }
  let prefixed : Ref[@bindings.KvListResult] = {
    val: { keys: [], list_complete: true, cursor: None }
  }

  env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    got_a.val = ns.get("a") catch { _ => None }
    got_missing.val = ns.get("nope") catch { _ => Some("err") }
    ns.put("d", "four") catch { _ => () }
    ns.delete("x") catch { _ => () }
    full.val = ns.list() catch { _ => { keys: [], list_complete: true, cursor: None } }
    paged.val = ns.list(limit=2) catch { _ => { keys: [], list_complete: true, cursor: None } }
    let c = match paged.val.cursor {
      Some(cur) => cur
      None => ""
    }
    paged2.val = ns.list(limit=2, cursor=c) catch {
      _ => { keys: [], list_complete: true, cursor: None }
    }
    prefixed.val = ns.list(prefix="b") catch {
      _ => { keys: [], list_complete: true, cursor: None }
    }
  })

  assert_eq(got_a.val, Some("one"))
  assert_eq(got_missing.val, None)
  assert_eq(env.kv_get("KV", "d"), Some("four"))
  assert_eq(env.kv_get("KV", "x"), None)

  // keys after put("d") + delete("x"): a, b, c, d -> sorted
  assert_eq(full.val.keys.length(), 4)
  assert_eq(full.val.keys[0].name, "a")
  assert_eq(full.val.keys[1].name, "b")
  assert_eq(full.val.keys[2].name, "c")
  assert_eq(full.val.keys[3].name, "d")
  assert_eq(full.val.list_complete, true)

  // paged: [a, b], list_complete false, cursor "b"
  assert_eq(paged.val.keys.length(), 2)
  assert_eq(paged.val.keys[0].name, "a")
  assert_eq(paged.val.keys[1].name, "b")
  assert_eq(paged.val.list_complete, false)
  assert_eq(paged.val.cursor, Some("b"))

  // paged2 (cursor "b"): [c, d], complete
  assert_eq(paged2.val.keys.length(), 2)
  assert_eq(paged2.val.keys[0].name, "c")
  assert_eq(paged2.val.keys[1].name, "d")
  assert_eq(paged2.val.list_complete, true)

  // prefixed "b": [b]
  assert_eq(prefixed.val.keys.length(), 1)
  assert_eq(prefixed.val.keys[0].name, "b")
}

///|
test "TestEnv KV malformed JSON raises on all targets" {
  let env = TestEnv::new().with_kv("KV")
  env.kv_put("KV", "bad", "{not json")
  let err : Ref[Bool] = { val: false }
  env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    let _ = ns.get_json("bad") catch {
      @runtime.HostError(_) => {
        err.val = true
        None
      }
    }
  })
  assert_eq(err.val, true)
}

///|
test "TestEnv unconfigured bindings raise on all targets" {
  let env = TestEnv::new()
  let kv_err : Ref[Bool] = { val: false }
  let r2_err : Ref[Bool] = { val: false }
  let d1_err : Ref[Bool] = { val: false }
  let queue_err : Ref[Bool] = { val: false }
  env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "NOPE_KV")
    let _ = ns.get("k") catch {
      @runtime.HostError(_) => {
        kv_err.val = true
        None
      }
    }
    let bucket = @bindings.r2(env, "NOPE_R2")
    let _ = bucket.head("k") catch {
      @runtime.HostError(_) => {
        r2_err.val = true
        None
      }
    }
    let db = @bindings.d1(env, "NOPE_D1")
    let _ = db.prepare("SELECT 1").all() catch {
      @runtime.HostError(_) => {
        d1_err.val = true
        { results: [], success: false, meta: { changes: 0, last_row_id: 0L, duration: 0.0 } }
      }
    }
    let q = @bindings.queue(env, "NOPE_Q")
    let _ = q.send(Json::null()) catch {
      @runtime.HostError(_) => {
        queue_err.val = true
        ()
      }
    }
  })
  assert_eq(kv_err.val, true)
  assert_eq(r2_err.val, true)
  assert_eq(d1_err.val, true)
  assert_eq(queue_err.val, true)
}

///|
test "TestEnv R2 parity: sorted list + prefix + range + conditional reads" {
  let env = TestEnv::new().with_r2("R2")
  env.r2_put("R2", "c.txt", @runtime.encode_utf8("CC"))
  env.r2_put("R2", "a.txt", @runtime.encode_utf8("AAAAA"))
  env.r2_put("R2", "b.txt", @runtime.encode_utf8("BBB"))

  let got : Ref[String?] = { val: None }
  let head_etag : Ref[String?] = { val: None }
  let matched : Ref[Bool] = { val: false }
  let not_matched : Ref[Bool] = { val: false }
  let ranged : Ref[String] = { val: "" }
  let listed : Ref[@bindings.R2ListResult] = {
    val: { objects: [], truncated: false, cursor: None, delimited_prefixes: [] }
  }
  let paged : Ref[@bindings.R2ListResult] = {
    val: { objects: [], truncated: false, cursor: None, delimited_prefixes: [] }
  }

  env.run(async fn(env, ctx) {
    let _ = ctx
    let bucket = @bindings.r2(env, "R2")
    let a_obj = bucket.get("a.txt") catch { _ => None }
    match a_obj {
      Some(obj) => got.val = Some(obj.text())
      None => ()
    }
    let a_head = bucket.head("a.txt") catch { _ => None }
    match a_head {
      Some(h) => head_etag.val = Some(h.etag)
      None => ()
    }
    let a_match = bucket.get("a.txt", only_if_etag="etag-5") catch { _ => None }
    match a_match {
      Some(_) => matched.val = true
      None => ()
    }
    let a_nomatch = bucket.get("a.txt", only_if_etag="etag-999") catch { _ => None }
    match a_nomatch {
      Some(obj) =>
        if !obj.precondition_failed {
          not_matched.val = true
        }
      None => ()
    }
    let a_range = bucket.get("a.txt", range_offset=1, range_length=3) catch { _ => None }
    match a_range {
      Some(obj) => ranged.val = obj.text()
      None => ()
    }
    let _ = bucket.put_text("d.txt", "DDDD", content_type="text/plain") catch {
      _ => { key: "", size: 0, etag: "", http_metadata: Map([]), custom_metadata: Map([]) }
    }
    bucket.delete("c.txt") catch { _ => () }
    listed.val = bucket.list() catch {
      _ => { objects: [], truncated: false, cursor: None, delimited_prefixes: [] }
    }
    paged.val = bucket.list(limit=2) catch {
      _ => { objects: [], truncated: false, cursor: None, delimited_prefixes: [] }
    }
  })

  assert_eq(got.val, Some("AAAAA"))
  assert_eq(head_etag.val, Some("etag-5"))
  assert_eq(matched.val, true)
  assert_eq(not_matched.val, false)
  assert_eq(ranged.val, "AAA")

  // keys after put("d.txt") + delete("c.txt"): a.txt, b.txt, d.txt
  assert_eq(listed.val.objects.length(), 3)
  assert_eq(listed.val.objects[0].key, "a.txt")
  assert_eq(listed.val.objects[1].key, "b.txt")
  assert_eq(listed.val.objects[2].key, "d.txt")
  assert_eq(listed.val.truncated, false)

  // paged: [a.txt, b.txt], truncated true, cursor "b.txt"
  assert_eq(paged.val.objects.length(), 2)
  assert_eq(paged.val.objects[0].key, "a.txt")
  assert_eq(paged.val.objects[1].key, "b.txt")
  assert_eq(paged.val.truncated, true)
  assert_eq(paged.val.cursor, Some("b.txt"))
}

///|
test "TestEnv D1 query + first(col) present and missing column" {
  let env = TestEnv::new().with_d1_mock("DB", fn(sql, params) {
    let _ = (sql, params)
    [
      Json::object(
        Map([("id", Json::number(7.0)), ("name", Json::string("alice"))]),
      ),
    ]
  })
  let first_id : Ref[Json?] = { val: None }
  let first_name : Ref[Json?] = { val: None }
  let first_missing : Ref[Bool] = { val: false }
  let rows_count : Ref[Int32] = { val: 0 }
  env.run(async fn(env, ctx) {
    let _ = ctx
    let db = @bindings.d1(env, "DB")
    let stmt = db.prepare("SELECT id, name FROM t")
    first_id.val = stmt.first(column="id") catch { _ => None }
    first_name.val = stmt.first(column="name") catch { _ => None }
    let missing = stmt.first(column="nope") catch { _ => Some(Json::string("err")) }
    first_missing.val = match missing {
      None => true
      _ => false
    }
    let all = stmt.all() catch {
      _ => { results: [], success: false, meta: { changes: 0, last_row_id: 0L, duration: 0.0 } }
    }
    rows_count.val = all.results.length()
  })
  assert_eq(first_id.val, Some(Json::number(7.0)))
  assert_eq(first_name.val, Some(Json::string("alice")))
  assert_eq(first_missing.val, true)
  assert_eq(rows_count.val, 1)
}

///|
test "TestEnv queue send + outbound fetch mock (body echo)" {
  let env = TestEnv::new()
    .with_queue("Q")
    .with_fetch_mock(fn(url, _method, _headers, body) {
      if url.contains("echo") {
        (200, [("content-type", "text/plain")], body)
      } else {
        (404, [], b"")
      }
    })
  let upstream : Ref[String] = { val: "" }
  env.run(async fn(env, ctx) {
    let _ = ctx
    let q = @bindings.queue(env, "Q")
    q.send(Json::object(Map([("event", Json::string("done"))]))) catch {
      _ => ()
    }
    let resp = @bindings.fetch(
      "https://x/echo",
      http_method="POST",
      body=@runtime.encode_utf8("hello"),
    ) catch {
      _ => { status: 0, headers: [], body: b"" }
    }
    upstream.val = resp.text()
  })
  let sent = env.queue_messages("Q")
  assert_eq(sent.length(), 1)
  match sent[0] {
    Object(msg) => assert_eq(msg.get("event"), Some(Json::string("done")))
    _ => assert_true(false)
  }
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
  let env = TestEnv::new()
    .with_sql_rows(
      "SELECT 1",
      [Json::object(Map([("one", Json::number(1.0))]))],
    )
  let rows = env.sql_exec("do-1", "SELECT 1", []) catch { _ => [] }
  assert_eq(rows.length(), 1)
  let raised : Ref[Bool] = { val: false }
  let _ = env.sql_exec("do-1", "SELECT nope", []) catch {
    @runtime.HostError(_) => {
      raised.val = true
      []
    }
  }
  assert_eq(raised.val, true)
}

///|
async test "TestEnv cache match/put/delete via binding (all targets)" {
  let env = TestEnv::new().with_cache()
  let body : Ref[String] = { val: "" }
  let deleted : Ref[Bool] = { val: false }
  let gone : Ref[Bool] = { val: false }
  env.run_async(async fn(_env, _ctx) {
    let cache = @bindings.cache_open("test")
    cache.put_url(
      "https://x/1",
      status=200,
      headers=[("content-type", "text/plain")],
      body=@runtime.encode_utf8("hello"),
    ) catch {
      _ => ()
    }
    let m1 = cache.match_url("https://x/1") catch { _ => None }
    match m1 {
      Some(resp) => body.val = resp.text()
      None => ()
    }
    deleted.val = cache.delete_url("https://x/1") catch { _ => false }
    let m2 = cache.match_url("https://x/1") catch { _ => None }
    match m2 {
      Some(_) => gone.val = true
      None => ()
    }
  }) catch {
    _ => ()
  }
  assert_eq(body.val, "hello")
  assert_eq(deleted.val, true)
  assert_eq(gone.val, false)
}

///|
async test "TestEnv cache persists across two runs (all targets)" {
  let env = TestEnv::new().with_cache()
  env.run_async(async fn(_env, _ctx) {
    let cache = @bindings.cache_open("test")
    cache.put_url(
      "https://x/persisted",
      status=201,
      headers=[("content-type", "text/plain")],
      body=@runtime.encode_utf8("cached-body"),
    ) catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
  let body : Ref[String] = { val: "" }
  env.run_async(async fn(_env, _ctx) {
    let cache = @bindings.cache_open("test")
    let m = cache.match_url("https://x/persisted") catch { _ => None }
    match m {
      Some(resp) => body.val = resp.text()
      None => ()
    }
  }) catch {
    _ => ()
  }
  assert_eq(body.val, "cached-body")
}

///|
async test "TestEnv run_async awaits work" {
  let env = TestEnv::new().with_kv("KV")
  env.kv_put("KV", "k", "v")
  let got : Ref[String?] = { val: None }
  env.run_async(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    got.val = ns.get("k") catch { _ => None }
  }) catch {
    _ => ()
  }
  assert_eq(got.val, Some("v"))
}

///|
async test "TestEnv run_async drains nested wait_until (all targets)" {
  let env = TestEnv::new().with_kv("KV")
  env.kv_put("KV", "k", "v")
  let outer : Ref[Bool] = { val: false }
  let inner : Ref[Bool] = { val: false }
  env.run_async(async fn(env, ctx) {
    let ns = @bindings.kv(env, "KV")
    let _ = ns.get("k") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      let _ = ns.get("k") catch { _ => None }
      ctx.wait_until(async fn() noraise {
        let _ = ns.get("k") catch { _ => None }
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
  let env = TestEnv::new().with_kv("KV")
  let mutated : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  env.run_async(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    ns.put("k", "v") catch { _ => () }
    mutated.val = true
    raise @runtime.HostError("boom")
  }) catch {
    _ => raised.val = true
  }
  assert_eq(raised.val, true)
  assert_eq(mutated.val, true)
  assert_eq(env.kv_get("KV", "k"), Some("v"))
}

///|
#cfg(target="js")
test "TestEnv globals clean after normal and throwing runs (js)" {
  let env = TestEnv::new().with_kv("KV")
  env.kv_put("KV", "k", "v")
  env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    let _ = ns.get("k") catch { _ => None }
  })
  assert_eq(js_globals_clean(), true)
  let raised : Ref[Bool] = { val: false }
  let _ = env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    let _ = ns.get("k") catch { _ => None }
    raise @runtime.HostError("boom")
  }) catch {
    _ => raised.val = true
  }
  assert_eq(raised.val, true)
  assert_eq(js_globals_clean(), true)
}

///|
#cfg(target="js")
async test "TestEnv run_async globals clean after throwing run (js)" {
  let env = TestEnv::new().with_kv("KV")
  let raised : Ref[Bool] = { val: false }
  env.run_async(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    let _ = ns.get("k") catch { _ => None }
    raise @runtime.HostError("boom")
  }) catch {
    _ => raised.val = true
  }
  assert_eq(raised.val, true)
  assert_eq(js_globals_clean(), true)
}

///|
#cfg(target="js")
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
      assert_eq(obj.get("allRejected"), Some(Json::string("nope")))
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

///|
test "TestEnv kv.list and r2.list limit=0 do not panic (all targets)" {
  let env = TestEnv::new().with_kv("KV").with_r2("R2")
  env.kv_put("KV", "a", "1")
  env.r2_put("R2", "a.txt", @runtime.encode_utf8("A"))
  let kv_listed : Ref[Bool] = { val: false }
  let r2_listed : Ref[Bool] = { val: false }
  env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    let _ = ns.list(limit=0) catch {
      _ => { keys: [], list_complete: true, cursor: None }
    }
    kv_listed.val = true
    let bucket = @bindings.r2(env, "R2")
    let _ = bucket.list(limit=0) catch {
      _ => { objects: [], truncated: false, cursor: None, delimited_prefixes: [] }
    }
    r2_listed.val = true
  })
  assert_eq(kv_listed.val, true)
  assert_eq(r2_listed.val, true)
}

///|
test "TestEnv DO storage via do_context binding (all targets)" {
  let test_env = TestEnv::new().with_do_storage("do-1")
  test_env.do_storage_put("do-1", "seed", Json::string("s"))
  let got : Ref[Json?] = { val: None }
  let deleted : Ref[Bool] = { val: false }
  let alarm : Ref[Int64?] = { val: None }
  test_env.run(async fn(env, ctx) {
    let _ = ctx
    let do_ctx = test_env.do_context(env, "do-1")
    let storage = do_ctx.storage
    got.val = storage.get("seed") catch { _ => None }
    storage.put("k", Json::string("v")) catch { _ => () }
    deleted.val = storage.delete("seed") catch { _ => false }
    storage.set_alarm(123L) catch { _ => () }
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
    .with_sql_rows(
      "SELECT 1",
      [Json::object(Map([("one", Json::number(1.0))]))],
    )
  let rows_count : Ref[Int32] = { val: 0 }
  let raised : Ref[Bool] = { val: false }
  test_env.run(async fn(env, ctx) {
    let _ = ctx
    let do_ctx = test_env.do_context(env, "do-1")
    let sql = do_ctx.storage.sql
    let res = sql.exec("SELECT 1") catch {
      _ => { rows: [], column_names: [], rows_read: 0, rows_written: 0 }
    }
    rows_count.val = res.rows.length()
    let _ = sql.exec("SELECT nope") catch {
      @runtime.HostError(_) => {
        raised.val = true
        { rows: [], column_names: [], rows_read: 0, rows_written: 0 }
      }
    }
  })
  assert_eq(rows_count.val, 1)
  assert_eq(raised.val, true)
}

///|
test "TestEnv DO block_concurrency_while via do_context (all targets)" {
  let test_env = TestEnv::new().with_do_storage("do-1")
  let result : Ref[Int32] = { val: 0 }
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
    do_ctx.storage.delete_alarm() catch { _ => () }
  })
  assert_eq(test_env.do_alarm_get("do-1"), None)
}

///|
#cfg(any(target="wasm", target="wasm-gc"))
test "TestEnv run preserves external mock host (wasm)" {
  let env = TestEnv::new().with_kv("KV")
  let external_handler = fn(op, meta, body) -> Result[@runtime.HostResponse, String] {
    let _ = (op, meta)
    Ok({ meta: "{\"ext\":true}", body, })
  }
  @runtime.set_mock_host(Some(external_handler))
  env.run(async fn(env, ctx) {
    let _ = ctx
    let ns = @bindings.kv(env, "KV")
    let _ = ns.get("k") catch { _ => None }
  })
  let seen : Ref[String] = { val: "" }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = @runtime.host_call("probe.op", Json::object(Map([]))) catch {
      _ => { meta: "ERR", body: b"" }
    }
    seen.val = resp.meta
  })
  assert_eq(seen.val, "{\"ext\":true}")
  @runtime.set_mock_host(None)
}
