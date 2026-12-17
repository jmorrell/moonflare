///|
extern "js" fn install_mock_cf_tracing() -> Unit =
  #| () => {
  #|   const log = { attrs: {}, names: [], statuses: [], exceptions: [] };
  #|   const span = {
  #|     setAttribute(k, v) { log.attrs[k] = v; return span; },
  #|     updateName(name) { log.names.push(name); return span; },
  #|     setStatus(s) { log.statuses.push(s); return span; },
  #|     recordException(e) { log.exceptions.push(e); return span; },
  #|   };
  #|   globalThis.__mf_router_trace_log = log;
  #|   globalThis.__mf_cf_workers = {
  #|     tracing: {
  #|       getActiveSpan() { return span; },
  #|     },
  #|   };
  #| }

///|
extern "js" fn clear_mock_cf_tracing() -> Unit =
  #| () => {
  #|   delete globalThis.__mf_router_trace_log;
  #|   delete globalThis.__mf_cf_workers;
  #| }

///|
extern "js" fn read_mock_cf_trace_log_json() -> String =
  #| () => JSON.stringify(globalThis.__mf_router_trace_log || {})

///|
test "Router sets http.route and updates root span name on matched route" {
  install_mock_cf_tracing()
  let router = Router::new().get("/boards/:board/notes/:id", async fn(
    req,
    _env,
    _ctx,
  ) {
    test_async_touch()
    let board = req.param("board").unwrap_or("")
    let id = req.param("id").unwrap_or("")
    @http.Response::text("\{board}:\{id}")
  })
  let status : Ref[Int32] = { val: 0, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/boards/work/notes/42"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
  })
  let raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(status.val, 200)
  let log = @json.parse(raw)
  match log {
    Object(m) => {
      match m.get("attrs") {
        Some(Object(attrs)) =>
          assert_eq(
            attrs.get("http.route"),
            Some(Json::string("/boards/:board/notes/:id")),
          )
        _ => fail("expected attrs object")
      }
      assert_eq(
        m.get("names"),
        Some(Json::array([Json::string("GET /boards/:board/notes/:id")])),
      )
      assert_eq(m.get("statuses"), Some(Json::array([])))
      assert_eq(m.get("exceptions"), Some(Json::array([])))
    }
    _ => fail("expected JSON object")
  }
}

///|
test "Router does not set http.route or rename span on 404 or 405" {
  install_mock_cf_tracing()
  let router = Router::new().get("/only-get", async fn(_req, _env, _ctx) {
    test_async_touch()
    @http.Response::text("ok")
  })
  let s404 : Ref[Int32] = { val: 0, }
  let s405 : Ref[Int32] = { val: 0, }
  @runtime.run_async_for_test(async fn() noraise {
    let r1 = router.handle(
      make_request(@http.Method::Get, "/does-not-exist/999"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    s404.val = r1.status
    let r2 = router.handle(
      make_request(@http.Method::Post, "/only-get"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    s405.val = r2.status
  })
  let raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(s404.val, 404)
  assert_eq(s405.val, 405)
  let log = @json.parse(raw)
  match log {
    Object(m) => {
      assert_eq(m.get("attrs"), Some(Json::object(Map([]))))
      assert_eq(m.get("names"), Some(Json::array([])))
      assert_eq(m.get("statuses"), Some(Json::array([])))
    }
    _ => fail("expected JSON object")
  }
}

///|
test "Router records exception and Error status on raised handler error" {
  install_mock_cf_tracing()
  let router = Router::new().post("/items/:id", async fn(_req, _env, _ctx) {
    test_async_touch()
    fail("db exploded")
  })
  let status : Ref[Int32] = { val: 0, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Post, "/items/7"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
  })
  let raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(status.val, 500)
  let log = @json.parse(raw)
  match log {
    Object(m) => {
      match m.get("attrs") {
        Some(Object(attrs)) =>
          assert_eq(attrs.get("http.route"), Some(Json::string("/items/:id")))
        _ => fail("expected attrs")
      }
      assert_eq(
        m.get("names"),
        Some(Json::array([Json::string("POST /items/:id")])),
      )
      match m.get("exceptions") {
        Some(Array(excs)) => assert_eq(excs.length(), 1)
        _ => fail("expected recorded exception")
      }
      match m.get("statuses") {
        Some(Array(sts)) => {
          assert_eq(sts.length(), 1)
          match sts[0] {
            Object(st) => assert_eq(st.get("code"), Some(Json::string("error")))
            _ => fail("expected status object")
          }
        }
        _ => fail("expected error status")
      }
    }
    _ => fail("expected JSON object")
  }
}

///|
test "Router sets Error status on direct 5xx response without raising" {
  install_mock_cf_tracing()
  let router = Router::new().get("/health", async fn(_req, _env, _ctx) {
    test_async_touch()
    @http.Response::text("down", status=503)
  })
  let status : Ref[Int32] = { val: 0, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/health"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
  })
  let raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(status.val, 503)
  let log = @json.parse(raw)
  match log {
    Object(m) => {
      assert_eq(
        m.get("names"),
        Some(Json::array([Json::string("GET /health")])),
      )
      match m.get("statuses") {
        Some(Array(sts)) => {
          assert_eq(sts.length(), 1)
          match sts[0] {
            Object(st) => assert_eq(st.get("code"), Some(Json::string("error")))
            _ => fail("expected status object")
          }
        }
        _ => fail("expected error status")
      }
      assert_eq(m.get("exceptions"), Some(Json::array([])))
    }
    _ => fail("expected JSON object")
  }
}
