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
