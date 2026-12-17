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
  let other_etag : Ref[String?] = { val: None }
  let matched : Ref[Bool] = { val: false }
  let nomatch_precondition_failed : Ref[Bool] = { val: false }
  let nomatch_empty_body : Ref[Bool] = { val: false }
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
    // Equal-length different content must produce a different content-hash ETag.
    let same_len_head = bucket.put_text("same_len.txt", "ZZZZZ") catch {
      _ => { key: "", size: 0, etag: "", http_metadata: Map([]), custom_metadata: Map([]) }
    }
    other_etag.val = Some(same_len_head.etag)
    bucket.delete("same_len.txt") catch { _ => () }
    let etag_for_a = match head_etag.val {
      Some(e) => e
      None => ""
    }
    let a_match = bucket.get("a.txt", only_if_etag=etag_for_a) catch { _ => None }
    match a_match {
      Some(obj) =>
        if !obj.precondition_failed && obj.text() == "AAAAA" {
          matched.val = true
        }
      None => ()
    }
    let a_nomatch = bucket.get("a.txt", only_if_etag="etag-999") catch { _ => None }
    match a_nomatch {
      Some(obj) => {
        nomatch_precondition_failed.val = obj.precondition_failed
        nomatch_empty_body.val = obj.body.length() == 0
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
  assert_eq(head_etag.val, Some("etag-5-d3c13aa8"))
  assert_true(other_etag.val != head_etag.val)
  assert_eq(matched.val, true)
  assert_eq(nomatch_precondition_failed.val, true)
  assert_eq(nomatch_empty_body.val, true)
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
      assert_eq(obj.get("caught"), Some(Json::string("caught-err")))
      assert_eq(obj.get("finallyRan"), Some(Json::boolean(true)))
      assert_eq(obj.get("finallyVal"), Some(Json::number(7.0)))
      assert_eq(obj.get("allRejected"), Some(Json::string("nope")))
      assert_eq(obj.get("nestedRejected"), Some(Json::string("nested-rej")))
      match obj.get("setValues") {
        Some(Array(arr)) => {
          assert_eq(arr.length(), 2)
          assert_eq(arr[0], Json::number(4.0))
          assert_eq(arr[1], Json::number(5.0))
        }
        _ => assert_true(false)
      }
      assert_eq(obj.get("adoptedThenable"), Some(Json::number(99.0)))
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
    let _ = env.var_opt("_") catch { _ => None }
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
test "TestEnv DO sync KV and transaction_sync commit + rollback (both targets)" {
  let test_env = TestEnv::new().with_do_storage("do-sync")
  let committed_val : Ref[Json?] = { val: None }
  let rolled_back_val : Ref[Json?] = { val: Some(Json::string("stale")) }
  let listed_count : Ref[Int32] = { val: 0 }
  let caught_err : Ref[Bool] = { val: false }
  test_env.run(async fn(env, _ctx) {
    let _ = env.var_opt("_") catch { _ => None }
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
#cfg(target="wasm-gc")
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

///|
#cfg(target="wasm-gc")
test "TestEnv cache match/put/delete and persistence via run (wasm)" {
  let env = TestEnv::new().with_cache()
  env.run(async fn(_env, _ctx) {
    let cache = @bindings.cache_open("sync-cache")
    cache.put_url(
      "https://x/sync",
      status=201,
      headers=[("content-type", "text/plain")],
      body=@runtime.encode_utf8("sync-cached"),
    ) catch {
      _ => ()
    }
  })
  let body : Ref[String] = { val: "" }
  let deleted : Ref[Bool] = { val: false }
  let after_delete : Ref[Bool] = { val: false }
  env.run(async fn(_env, _ctx) {
    let cache = @bindings.cache_open("sync-cache")
    match (cache.match_url("https://x/sync") catch { _ => None }) {
      Some(resp) => body.val = resp.text()
      None => ()
    }
    deleted.val = cache.delete_url("https://x/sync") catch { _ => false }
    match (cache.match_url("https://x/sync") catch { _ => None }) {
      Some(_) => after_delete.val = true
      None => ()
    }
  })
  assert_eq(body.val, "sync-cached")
  assert_eq(deleted.val, true)
  assert_eq(after_delete.val, false)
}

///|
#cfg(target="wasm-gc")
async fn wb_suspend_wasm(
  f : ((Unit) -> Unit, (Error) -> Unit) -> Unit,
) -> Unit raise Error = "%async.suspend"

///|
#cfg(target="wasm-gc")
test "TestEnv run detects suspended wait_until and isolates stale continuations on Wasm/WasmGC" {
  let env = TestEnv::new().with_kv("KV")
  let saved_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let stale_ctx : Ref[@runtime.ExecutionContext?] = { val: None }
  let post_resume_host_err : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  let _ = env.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    stale_ctx.val = Some(ctx)
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume.val = Some(ok) }) catch {
        _ => ()
      }
      let _ = e.var_opt("AFTER_EXIT") catch {
        @runtime.HostError(msg) => {
          if msg.contains("No platform host transport installed") {
            post_resume_host_err.val = true
          }
          None
        }
      }
    })
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("wait_until"))
      raised.val = true
    }
    _ => ()
  }
  assert_eq(raised.val, true)
  match saved_resume.val {
    Some(resume_fn) => resume_fn(())
    None => assert_true(false)
  }
  assert_eq(post_resume_host_err.val, true)

  // Now open Scope 2 and verify stale ctx from Scope 1 cannot pollute Scope 2's
  // pending_wait_until or pass_through_on_exception tracking.
  let env2 = TestEnv::new().with_kv("KV")
  let saved_resume2 : Ref[((Unit) -> Unit)?] = { val: None }
  let _ = env.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume2.val = Some(ok) }) catch {
        _ => ()
      }
    })
  }) catch {
    _ => ()
  }
  let stale_body_ran : Ref[Bool] = { val: false }
  env2.run(async fn(e2, ctx2) {
    // Invoking Scope 1's cancelled continuation while Scope 2 is active must
    // be rejected as stale and leave Scope 2 cleanly passing.
    match saved_resume2.val {
      Some(resume_fn) => resume_fn(())
      None => assert_true(false)
    }
    // A suspended stale wait_until on old_ctx called BEFORE live Scope 2 ops
    // must return early at ctx.wait_until_start without running its body or
    // breaking subsequent Scope 2 operations.
    match stale_ctx.val {
      Some(old_ctx) => {
        old_ctx.pass_through_on_exception()
        old_ctx.wait_until(async fn() noraise {
          stale_body_ran.val = true
          wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
        })
        old_ctx.wait_until(async fn() noraise {
          stale_body_ran.val = true
          let ns_stale = @bindings.kv(e2, "KV")
          ns_stale.put("leaked", "bad") catch { _ => () }
        })
      }
      None => assert_true(false)
    }
    // Scope 2's own ctx and KV operations still work normally AFTER stale calls.
    ctx2.pass_through_on_exception()
    let ns = @bindings.kv(e2, "KV")
    ns.put("ok", "scope2") catch { _ => () }
  })
  assert_eq(stale_body_ran.val, false)
  assert_eq(env2.kv_get("KV", "leaked"), None)
  assert_eq(env2.kv_get("KV", "ok"), Some("scope2"))

  // Verify a stale suspending wait_until BEFORE a legitimate suspended Scope 2
  // wait_until still causes Scope 2 to detect the live unresolved task.
  let env3 = TestEnv::new().with_kv("KV")
  let live_susp_detected : Ref[Bool] = { val: false }
  let _ = env3.run(async fn(e3, ctx3) {
    let _ = e3.var_opt("_") catch { _ => None }
    match stale_ctx.val {
      Some(old_ctx) =>
        old_ctx.wait_until(async fn() noraise {
          wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
        })
      None => assert_true(false)
    }
    ctx3.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") { live_susp_detected.val = true }
    _ => ()
  }
  assert_eq(live_susp_detected.val, true)
}

///|
#cfg(target="wasm-gc")
test "TestEnv tracks and cancels suspended do_ctx.wait_until on Wasm/WasmGC" {
  // 1. Synchronous do_ctx.wait_until completes cleanly and mutates DO storage.
  let env_ok = TestEnv::new().with_do_storage("do-ok")
  env_ok.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let do_ctx = env_ok.do_context(e, "do-ok")
    do_ctx.wait_until(async fn() noraise {
      do_ctx.storage.put("bg", Json::string("done")) catch { _ => () }
    })
  })
  assert_eq(env_ok.do_storage_get("do-ok", "bg"), Some(Json::string("done")))

  // 2. Suspended do_ctx.wait_until raises HostError and cancels bg_id on teardown.
  let env_susp = TestEnv::new().with_do_storage("do-susp")
  let saved_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let post_resume_err : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  let _ = env_susp.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let do_ctx = env_susp.do_context(e, "do-susp")
    do_ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume.val = Some(ok) }) catch {
        _ => ()
      }
      let _ = do_ctx.storage.get("after") catch {
        @runtime.HostError(msg) => {
          if msg.contains("No platform host transport installed") {
            post_resume_err.val = true
          }
          None
        }
      }
    })
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("wait_until"))
      raised.val = true
    }
    _ => ()
  }
  assert_eq(raised.val, true)
  match saved_resume.val {
    Some(resume_fn) => resume_fn(())
    None => assert_true(false)
  }
  assert_eq(post_resume_err.val, true)

  // 3. Stale Scope 1 do_ctx retained into Scope 2 must NOT run wait_until work.
  let stale_do : Ref[@bindings.DurableObjectContext?] = { val: None }
  let env_s1 = TestEnv::new().with_do_storage("do-iso")
  env_s1.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    stale_do.val = Some(env_s1.do_context(e, "do-iso"))
  })
  let env_s2 = TestEnv::new().with_do_storage("do-iso")
  let stale_do_ran : Ref[Bool] = { val: false }
  env_s2.run(async fn(e2, _ctx2) {
    let _ = e2.var_opt("_") catch { _ => None }
    match stale_do.val {
      Some(old_do) =>
        old_do.wait_until(async fn() noraise {
          stale_do_ran.val = true
          old_do.storage.put("leaked", Json::string("bad")) catch { _ => () }
        })
      None => assert_true(false)
    }
  })
  assert_eq(stale_do_ran.val, false)
  assert_eq(env_s2.do_storage_get("do-iso", "leaked"), None)

  // 4. Reused DO bg_id after reset_runtime_for_test: reset immediately before
  //    Scope 1 as well so Scope 1 and Scope 2 BOTH allocate bg_id = 0x40000000,
  //    proving per-task monotonic tokens prevent Scope 1's resumed continuation
  //    from clearing Scope 2's pending DO task.
  @runtime.reset_runtime_for_test()
  let saved_do_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let env_d1 = TestEnv::new().with_do_storage("do-reuse")
  let _ = env_d1.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let d1 = @bindings.DurableObjectContext::from_id("TestDO", "do-reuse")
    d1.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_do_resume.val = Some(ok) }) catch {
        _ => ()
      }
    })
  }) catch {
    _ => ()
  }
  @runtime.reset_runtime_for_test()
  let env_d2 = TestEnv::new().with_do_storage("do-reuse")
  let d2_still_pending : Ref[Bool] = { val: false }
  let _ = env_d2.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let d2 = @bindings.DurableObjectContext::from_id("TestDO", "do-reuse")
    d2.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
    // Resume Scope 1's continuation which sends ctx.wait_until_end with Scope 1's token.
    match saved_do_resume.val {
      Some(resume_fn) => resume_fn(())
      None => assert_true(false)
    }
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") { d2_still_pending.val = true }
    _ => ()
  }
  assert_eq(d2_still_pending.val, true)
}

///|
#cfg(target="wasm-gc")
test "TestEnv wait_until tracking remains accurate after reset_runtime_for_test on Wasm/WasmGC" {
  // Scope 1: suspend a wait_until task so its bg_id (e.g. 0x40000000) is recorded
  // as cancelled when Scope 1 exits.
  let env1 = TestEnv::new().with_kv("KV")
  let raised1 : Ref[Bool] = { val: false }
  let _ = env1.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") { raised1.val = true }
    _ => ()
  }
  assert_eq(raised1.val, true)

  // Reset runtime counters so the next wait_until reuses bg_id = 0x40000000.
  @runtime.reset_runtime_for_test()

  // Scope 2: a fresh suspended wait_until reusing bg_id = 0x40000000 MUST still
  // be tracked and fail with unresolved wait_until.
  let env2 = TestEnv::new().with_kv("KV")
  let raised2 : Ref[Bool] = { val: false }
  let _ = env2.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") { raised2.val = true }
    _ => ()
  }
  assert_eq(raised2.val, true)

  // Reset again and verify a fresh non-suspending wait_until + do_ctx.wait_until
  // both complete cleanly.
  @runtime.reset_runtime_for_test()
  let env3 = TestEnv::new().with_kv("KV").with_do_storage("do-reset")
  env3.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      let ns = @bindings.kv(e, "KV")
      ns.put("after_reset", "ok") catch { _ => () }
    })
    let do_ctx = env3.do_context(e, "do-reset")
    do_ctx.wait_until(async fn() noraise {
      do_ctx.storage.put("k", Json::string("ok")) catch { _ => () }
    })
  })
  assert_eq(env3.kv_get("KV", "after_reset"), Some("ok"))
  assert_eq(env3.do_storage_get("do-reset", "k"), Some(Json::string("ok")))
}

///|
#cfg(target="wasm-gc")
async test "TestEnv run_async detects suspended wait_until and isolates stale continuations on Wasm" {
  let env = TestEnv::new()
  let saved_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let post_resume_host_err : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  env.run_async(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume.val = Some(ok) }) catch {
        _ => ()
      }
      let _ = e.var_opt("AFTER_EXIT") catch {
        @runtime.HostError(msg) => {
          if msg.contains("No platform host transport installed") {
            post_resume_host_err.val = true
          }
          None
        }
      }
    })
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("wait_until"))
      raised.val = true
    }
    _ => ()
  }
  assert_eq(raised.val, true)
  match saved_resume.val {
    Some(resume_fn) => resume_fn(())
    None => assert_true(false)
  }
  assert_eq(post_resume_host_err.val, true)
}

///|
test "TestEnv unconfigured DO storage, alarm, and SQL ops raise HostError (all targets)" {
  let test_env = TestEnv::new().with_sql_rows(
    "SELECT 1",
    [Json::object(Map([("one", Json::number(1.0))]))],
  )
  let errs : Ref[Int32] = { val: 0 }
  test_env.run(async fn(env, _ctx) {
    let do_ctx = test_env.do_context(env, "unconfigured-do")
    let storage = do_ctx.storage
    let _ = storage.get("k") catch { @runtime.HostError(_) => { errs.val += 1; None } }
    storage.put("k", Json::string("v")) catch { @runtime.HostError(_) => errs.val += 1 }
    let _ = storage.delete("k") catch { @runtime.HostError(_) => { errs.val += 1; false } }
    let _ = storage.list() catch { @runtime.HostError(_) => { errs.val += 1; [] } }
    storage.set_alarm(123L) catch { @runtime.HostError(_) => errs.val += 1 }
    let _ = storage.get_alarm() catch { @runtime.HostError(_) => { errs.val += 1; None } }
    storage.delete_alarm() catch { @runtime.HostError(_) => errs.val += 1 }
    let _ = storage.sql.exec("SELECT 1") catch {
      @runtime.HostError(_) => {
        errs.val += 1
        { rows: [], column_names: [], rows_read: 0, rows_written: 0 }
      }
    }
    let _ = storage.sql.database_size() catch { @runtime.HostError(_) => { errs.val += 1; 0L } }
  })
  assert_eq(errs.val, 9)
  assert_eq(test_env.do_alarm_get("unconfigured-do"), None)
}

///|
async test "TestEnv unconfigured DO put in run_async does not poison env (all targets)" {
  let test_env = TestEnv::new().with_kv("KV")
  let put_err : Ref[Bool] = { val: false }
  test_env.run_async(async fn(env, _ctx) {
    let ns = @bindings.kv(env, "KV")
    ns.put("before", "saved") catch { _ => () }
    let do_ctx = test_env.do_context(env, "missing-do")
    do_ctx.storage.put("x", Json::string("y")) catch {
      @runtime.HostError(_) => put_err.val = true
    }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(put_err.val, true)
  assert_eq(test_env.kv_get("KV", "before"), Some("saved"))
  // Subsequent run_async must not block or fail.
  let after_read : Ref[String?] = { val: None }
  test_env.run_async(async fn(env, _ctx) {
    let ns = @bindings.kv(env, "KV")
    after_read.val = ns.get("before") catch { _ => None }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(after_read.val, Some("saved"))
}

///|
test "TestEnv negative limit rejected and limit=0 cursor parity (all targets)" {
  let test_env = TestEnv::new()
    .with_kv("KV")
    .with_r2("R2")
    .with_do_storage("do-1")
  test_env.kv_put("KV", "a", "1")
  test_env.kv_put("KV", "b", "2")
  test_env.r2_put("R2", "a.txt", @runtime.encode_utf8("A"))
  test_env.r2_put("R2", "b.txt", @runtime.encode_utf8("B"))
  test_env.do_storage_put("do-1", "a", Json::number(1.0))

  let kv_neg_err : Ref[Bool] = { val: false }
  let r2_neg_err : Ref[Bool] = { val: false }
  let do_neg_err : Ref[Bool] = { val: false }
  let kv_zero_cursor : Ref[String?] = { val: Some("sentinel") }
  let r2_zero_cursor : Ref[String?] = { val: Some("sentinel") }
  let kv_zero_complete : Ref[Bool] = { val: true }
  let r2_zero_truncated : Ref[Bool] = { val: false }

  test_env.run(async fn(env, _ctx) {
    let ns = @bindings.kv(env, "KV")
    let _ = ns.list(limit=-1) catch {
      @runtime.HostError(_) => {
        kv_neg_err.val = true
        { keys: [], list_complete: true, cursor: None }
      }
    }
    let kv0 = ns.list(limit=0, cursor="a") catch {
      _ => { keys: [], list_complete: true, cursor: Some("err") }
    }
    kv_zero_cursor.val = kv0.cursor
    kv_zero_complete.val = kv0.list_complete

    let bucket = @bindings.r2(env, "R2")
    let _ = bucket.list(limit=-1) catch {
      @runtime.HostError(_) => {
        r2_neg_err.val = true
        { objects: [], truncated: false, cursor: None, delimited_prefixes: [] }
      }
    }
    let r20 = bucket.list(limit=0, cursor="a.txt") catch {
      _ => { objects: [], truncated: false, cursor: Some("err"), delimited_prefixes: [] }
    }
    r2_zero_cursor.val = r20.cursor
    r2_zero_truncated.val = r20.truncated

    let do_ctx = test_env.do_context(env, "do-1")
    let _ = do_ctx.storage.list(limit=-1) catch {
      @runtime.HostError(_) => {
        do_neg_err.val = true
        []
      }
    }
  })

  assert_eq(kv_neg_err.val, true)
  assert_eq(r2_neg_err.val, true)
  assert_eq(do_neg_err.val, true)
  assert_eq(kv_zero_cursor.val, None)
  assert_eq(kv_zero_complete.val, false)
  assert_eq(r2_zero_cursor.val, None)
  assert_eq(r2_zero_truncated.val, true)
}

///|
test "TestEnv D1 first on null row returns None (all targets)" {
  let env = TestEnv::new().with_d1_mock("DB", fn(_sql, _params) { [Json::null()] })
  let got_no_col : Ref[Json?] = { val: Some(Json::string("sentinel")) }
  let got_with_col : Ref[Json?] = { val: Some(Json::string("sentinel")) }
  env.run(async fn(env, _ctx) {
    let db = @bindings.d1(env, "DB")
    let stmt = db.prepare("SELECT NULL")
    got_no_col.val = stmt.first() catch { _ => Some(Json::string("err")) }
    got_with_col.val = stmt.first(column="a") catch { _ => Some(Json::string("err")) }
  })
  assert_eq(got_no_col.val, None)
  assert_eq(got_with_col.val, None)
}

///|
test "TestEnv fetch normalizes method and strips GET/HEAD body (all targets)" {
  let seen_methods : Array[String] = []
  let seen_bodies : Array[Int32] = []
  let env = TestEnv::new().with_fetch_mock(fn(_url, http_method, _headers, body) {
    seen_methods.push(http_method)
    seen_bodies.push(body.length())
    (200, [], b"ok")
  })
  env.run(async fn(_env, _ctx) {
    let _ = @bindings.fetch(
      "https://example.com/a",
      http_method="get",
      body=@runtime.encode_utf8("ignored"),
    ) catch {
      _ => { status: 0, headers: [], body: b"" }
    }
    let _ = @bindings.fetch(
      "https://example.com/b",
      http_method="head",
      body=@runtime.encode_utf8("ignored"),
    ) catch {
      _ => { status: 0, headers: [], body: b"" }
    }
    let _ = @bindings.fetch(
      "https://example.com/c",
      http_method="post",
      body=@runtime.encode_utf8("kept"),
    ) catch {
      _ => { status: 0, headers: [], body: b"" }
    }
  })
  assert_eq(seen_methods, ["GET", "HEAD", "POST"])
  assert_eq(seen_bodies, [0, 0, 4])
}

///|
test "TestEnv R2 httpMetadata preserved across runs (all targets)" {
  let env = TestEnv::new().with_r2("R2")
  env.run(async fn(env, _ctx) {
    let bucket = @bindings.r2(env, "R2")
    let _ = bucket.put_text("data.csv", "a,b", content_type="text/csv") catch {
      _ => { key: "", size: 0, etag: "", http_metadata: Map([]), custom_metadata: Map([]) }
    }
    let _ = bucket.put_text("raw.bin", "xyz") catch {
      _ => { key: "", size: 0, etag: "", http_metadata: Map([]), custom_metadata: Map([]) }
    }
  })
  let csv_ct : Ref[String?] = { val: None }
  let raw_ct : Ref[String?] = { val: None }
  env.run(async fn(env, _ctx) {
    let bucket = @bindings.r2(env, "R2")
    match (bucket.head("data.csv") catch { _ => None }) {
      Some(h) => csv_ct.val = h.http_metadata.get("contentType")
      None => ()
    }
    match (bucket.head("raw.bin") catch { _ => None }) {
      Some(h) => raw_ct.val = h.http_metadata.get("contentType")
      None => ()
    }
  })
  assert_eq(csv_ct.val, Some("text/csv"))
  assert_eq(raw_ct.val, Some("application/octet-stream"))
}

///|
async test "TestEnv nested run_async rejected without deadlock (all targets)" {
  let env1 = TestEnv::new().with_kv("KV")
  let env2 = TestEnv::new().with_kv("KV")
  let nested_err : Ref[Bool] = { val: false }
  env1.run_async(async fn(env, _ctx) {
    let ns = @bindings.kv(env, "KV")
    ns.put("outer", "ok") catch { _ => () }
    env2.run_async(async fn(e2, _c2) {
      let _ = e2.var_opt("_") catch { _ => None }
    }) catch {
      @runtime.HostError(_) => nested_err.val = true
      _ => ()
    }
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(nested_err.val, true)
  assert_eq(env1.kv_get("KV", "outer"), Some("ok"))
}

///|
test "TestEnv run_async inside sync run rejected immediately (all targets)" {
  let env1 = TestEnv::new().with_kv("KV")
  let env2 = TestEnv::new().with_kv("KV")
  let nested_err : Ref[Bool] = { val: false }
  env1.run(async fn(_env, _ctx) {
    env2.run_async(async fn(e2, _c2) {
      let _ = e2.var_opt("_") catch { _ => None }
    }) catch {
      @runtime.HostError(_) => nested_err.val = true
      _ => ()
    }
  })
  assert_eq(nested_err.val, true)
}

///|
test "TestEnv R2 empty contentType and negative range length parity (all targets)" {
  let env = TestEnv::new().with_r2("R2")
  let same_run_ct : Ref[String?] = { val: None }
  let next_run_ct : Ref[String?] = { val: None }
  let sliced : Ref[String] = { val: "" }
  env.run(async fn(e, _ctx) {
    let bucket = @bindings.r2(e, "R2")
    let _ = bucket.put_text("empty-ct.bin", "abcdef", content_type="") catch {
      _ => { key: "", size: 0, etag: "", http_metadata: Map([]), custom_metadata: Map([]) }
    }
    match (bucket.head("empty-ct.bin") catch { _ => None }) {
      Some(h) => same_run_ct.val = h.http_metadata.get("contentType")
      None => ()
    }
    match (bucket.get("empty-ct.bin", range_offset=2, range_length=-1) catch { _ => None }) {
      Some(obj) => sliced.val = obj.text()
      None => ()
    }
  })
  env.run(async fn(e, _ctx) {
    let bucket = @bindings.r2(e, "R2")
    match (bucket.head("empty-ct.bin") catch { _ => None }) {
      Some(h) => next_run_ct.val = h.http_metadata.get("contentType")
      None => ()
    }
  })
  assert_eq(same_run_ct.val, Some(""))
  assert_eq(next_run_ct.val, Some(""))
  assert_eq(sliced.val, "cdef")
}

///|
test "TestEnv DO SQL column_names empty for non-object array rows (all targets)" {
  let env = TestEnv::new()
    .with_do_storage("do-arr")
    .with_sql_rows("SELECT ARR", [Json::array([Json::number(1.0), Json::number(2.0)])])
  let cols : Ref[Array[String]] = { val: ["sentinel"] }
  env.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let do_ctx = env.do_context(e, "do-arr")
    let res = do_ctx.storage.sql.exec("SELECT ARR") catch {
      _ => { rows: [], column_names: ["err"], rows_read: 0, rows_written: 0 }
    }
    cols.val = res.column_names
  })
  assert_eq(cols.val, [])
}

///|
async test "TestEnv nested run_async inside ctx.wait_until rejected without deadlock (all targets)" {
  let env1 = TestEnv::new().with_kv("KV")
  let env2 = TestEnv::new().with_kv("KV")
  let nested_err : Ref[Bool] = { val: false }
  env1.run_async(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      env2.run_async(async fn(e2, _c2) {
        let _ = e2.var_opt("_") catch { _ => None }
      }) catch {
        @runtime.HostError(_) => nested_err.val = true
        _ => ()
      }
    })
  }) catch {
    _ => assert_true(false)
  }
  assert_eq(nested_err.val, true)
}

///|
test "TestEnv R2 range with Int32::max_value length clamps without overflow (all targets)" {
  let env = TestEnv::new().with_r2("R2")
  env.r2_put("R2", "six.bin", @runtime.encode_utf8("abcdef"))
  let got : Ref[Bytes] = { val: b"" }
  env.run(async fn(e, _ctx) {
    let bucket = @bindings.r2(e, "R2")
    match (bucket.get("six.bin", range_offset=2, range_length=2147483647) catch { _ => None }) {
      Some(obj) => got.val = obj.body
      None => ()
    }
  })
  assert_eq(got.val.length(), 4)
  assert_eq(@runtime.decode_utf8_lossy(got.val), "cdef")
}
