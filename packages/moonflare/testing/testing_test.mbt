///|
test "testing black-box: TestEnv vars, fetch mock, DO storage, SQL, and dispatch_request" {
  let env = @testing.TestEnv::new()
    .with_var("GREETING", "hi")
    .with_do_storage("room-1")
    .with_sql_rows("SELECT count", [{ "total": 3 }])
    .with_fetch_mock(fn(url, http_method, _headers, body) {
      if http_method == "POST" && url.contains("/echo") {
        (200, [("content-type", "text/plain")], body)
      } else {
        (404, [], b"")
      }
    })
  env.do_storage_put("room-1", "seed", Json::string("init"))
  let resp = env.dispatch_request(
    async fn(req, raw_env, _ctx) {
      let greeting = raw_env.var_opt("GREETING").unwrap_or("none")
      let do_ctx = env.do_context(raw_env, "room-1")
      let seeded = do_ctx.storage.get("seed").unwrap_or(Json::null())
      do_ctx.storage.put("seen", Json::string(greeting))
      let sql_res = do_ctx.storage.sql.exec("SELECT count")
      let sql_raw = do_ctx.storage.sql.exec_raw("SELECT count")
      let upstream = @bindings.fetch(
        "https://api.example.com/echo",
        http_method="POST",
        body=req.bytes(),
      )
      @http.Response::json(
        {
          "greeting": greeting,
          "seeded": seeded,
          "rows": sql_res.rows.length(),
          "raw_first": sql_raw.one().unwrap_or([]),
          "echo": upstream.text(),
        },
        status=201,
      )
    },
    @testing.test_json_request("https://worker.example.com/test", { "ok": true }),
  )
  assert_eq(resp.status, 201)
  assert_eq(env.do_storage_get("room-1", "seen"), Some(Json::string("hi")))
  let parsed = @runtime.parse_json(resp.body_text())
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("greeting"), Some(Json::string("hi")))
      assert_eq(obj.get("seeded"), Some(Json::string("init")))
      assert_eq(obj.get("rows"), Some(Json::number(1.0)))
      assert_eq(obj.get("raw_first"), Some(Json::array([Json::number(3.0)])))
      assert_eq(obj.get("echo"), Some(Json::string("{\"ok\":true}")))
    }
    _ => fail("expected JSON object response")
  }
}

///|
test "testing black-box: test_request, DO storage helpers, and alarms" {
  let req = @testing.test_request(
    "https://example.com/items?limit=5",
    http_method="PUT",
    headers=[("x-token", "abc")],
    body=@runtime.encode_utf8("payload"),
  )
  assert_eq(req.http_method, @http.Method::Put)
  assert_eq(req.header("X-Token"), Some("abc"))
  assert_eq(req.query("limit"), Some("5"))

  let env = @testing.TestEnv::new().with_do_storage("do-a")
  env.do_storage_put("do-a", "k2", Json::number(2.0))
  env.do_storage_put("do-a", "k1", Json::number(1.0))
  assert_eq(env.do_storage_list("do-a").length(), 2)
  assert_eq(env.do_storage_delete("do-a", "k1"), true)
  assert_eq(env.do_storage_get("do-a", "k1"), None)
  env.do_alarm_set("do-a", 5000L)
  assert_eq(env.do_alarm_get("do-a"), Some(5000L))
  env.do_alarm_delete("do-a")
  assert_eq(env.do_alarm_get("do-a"), None)
  env.do_storage_delete_all("do-a")
  assert_eq(env.do_storage_list("do-a").length(), 0)
}
