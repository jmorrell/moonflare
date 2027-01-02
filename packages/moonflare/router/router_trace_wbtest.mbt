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
  let router = Router::new().get("/boards/:board/notes/:id", fn(
    req,
    _env,
    _ctx,
  ) {
    let board = req.param("board").unwrap_or("")
    let id = req.param("id").unwrap_or("")
    @http.Response::text("\{board}:\{id}")
  })
  let status : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/boards/work/notes/42"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
  let router = Router::new().get("/only-get", fn(_req, _env, _ctx) {
    @http.Response::text("ok")
  })
  let s404 : Ref[Int32] = { val: 0, }
  let s405 : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let r1 = router.handle(
      make_request(@http.Method::Get, "/does-not-exist/999"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    s404.val = r1.status
    let r2 = router.handle(
      make_request(@http.Method::Post, "/only-get"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
  let router = Router::new().post("/items/:id", (_req, _env, _ctx) => {
    fail("db exploded")
  })
  let status : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Post, "/items/7"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
  let router = Router::new().get("/health", fn(_req, _env, _ctx) {
    @http.Response::text("down", status=503)
  })
  let status : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/health"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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

///|
test "Router does not record exception for 4xx HttpError and marks 5xx HttpError as Error" {
  install_mock_cf_tracing()
  let router = Router::new()
    .get("/unauth", fn(_req, _env, _ctx) raise {
      raise @http.HttpError::new(401)
    })
    .get("/unavailable", fn(_req, _env, _ctx) raise {
      raise @http.HttpError::new(503)
    })
  let s401 : Ref[Int32] = { val: 0, }
  let s503 : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let r1 = router.handle(
      make_request(@http.Method::Get, "/unauth"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    s401.val = r1.status
    let r2 = router.handle(
      make_request(@http.Method::Get, "/unavailable"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    s503.val = r2.status
  })
  let raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(s401.val, 401)
  assert_eq(s503.val, 503)
  let log = @json.parse(raw)
  match log {
    Object(m) => {
      assert_eq(m.get("exceptions"), Some(Json::array([])))
      match m.get("statuses") {
        Some(Array(sts)) => {
          assert_eq(sts.length(), 1)
          match sts[0] {
            Object(st) => assert_eq(st.get("code"), Some(Json::string("error")))
            _ => fail("expected status object")
          }
        }
        _ => fail("expected single error status for 503")
      }
    }
    _ => fail("expected JSON object")
  }
}

///|
test "join_route_pattern normalizes mount prefixes and root patterns" {
  assert_eq(join_route_pattern("", "/"), "/")
  assert_eq(join_route_pattern("", "/users/:id"), "/users/:id")
  assert_eq(join_route_pattern("/", "/users/:id"), "/users/:id")
  assert_eq(join_route_pattern("/api", "/"), "/api")
  assert_eq(join_route_pattern("/api", ""), "/api")
  assert_eq(join_route_pattern("/api/", "/"), "/api")
  assert_eq(join_route_pattern("/api", "/users/:id"), "/api/users/:id")
  assert_eq(join_route_pattern("/api/", "/users/:id"), "/api/users/:id")
  assert_eq(join_route_pattern("/api", "users/:id"), "/api/users/:id")
  assert_eq(
    join_route_pattern("/api/v1", "/pricing/quotes"),
    "/api/v1/pricing/quotes",
  )
  assert_eq(join_route_pattern("api", "/items"), "/api/items")
}

///|
test "Router preserves mount prefixes in http.route and root span names" {
  let cases : Array[(@http.Method, String, Int32, String, String)] = [
    (@http.Method::Get, "/api", 200, "/api", "GET /api"),
    (@http.Method::Get, "/api/", 200, "/api", "GET /api"),
    (
      @http.Method::Get,
      "/api/users/42",
      200,
      "/api/users/:id",
      "GET /api/users/:id",
    ),
    (
      @http.Method::Get,
      "/api/rooms/lobby",
      200,
      "/api/rooms/:room_id",
      "GET /api/rooms/:room_id",
    ),
    (
      @http.Method::Post,
      "/api/v1/pricing/quotes",
      201,
      "/api/v1/pricing/quotes",
      "POST /api/v1/pricing/quotes",
    ),
    (
      @http.Method::Get,
      "/api/sub/items",
      200,
      "/api/sub/items",
      "GET /api/sub/items",
    ),
    (@http.Method::Get, "/docs", 200, "/docs", "GET /docs"),
    (@http.Method::Get, "/api/v1/boom", 500, "/api/v1/boom", "GET /api/v1/boom"),
  ]

  let v1 = Router::new()
    .post("/pricing/quotes", fn(_req, _env, _ctx) {
      @http.Response::text("quoted", status=201)
    })
    .get("/boom", (_req, _env, _ctx) => fail("mounted boom"))

  let empty_nested = Router::new().get("/sub/items", fn(_req, _env, _ctx) {
    @http.Response::text("nested-empty")
  })

  let api = Router::new()
    .get("/", fn(_req, _env, _ctx) { @http.Response::text("api-root") })
    .get("/users/:id", fn(req, _env, _ctx) {
      @http.Response::text(req.param("id").unwrap_or(""))
    })
    .get("/rooms/:room_id", fn(req, _env, _ctx) {
      @http.Response::text(req.param("room_id").unwrap_or(""))
    })
    .mount("/v1", v1)
    .mount("", empty_nested)

  let root_mount = Router::new().get("/docs", fn(_req, _env, _ctx) {
    @http.Response::text("docs")
  })

  let app = Router::new().mount("/api/", api).mount("", root_mount)

  for c in cases {
    let (http_method, path, expected_status, expected_route, expected_name) = c
    install_mock_cf_tracing()
    let status : Ref[Int32] = { val: 0, }
    @workers.run_async(async fn() noraise {
      let resp = app.handle(
        make_request(http_method, path),
        @workers.Env::new(),
        @workers.ExecutionContext::new(0),
      )
      status.val = resp.status
    })
    let raw = read_mock_cf_trace_log_json()
    clear_mock_cf_tracing()
    assert_eq(status.val, expected_status)
    let log = @json.parse(raw)
    match log {
      Object(m) => {
        match m.get("attrs") {
          Some(Object(attrs)) =>
            assert_eq(
              attrs.get("http.route"),
              Some(Json::string(expected_route)),
            )
          _ => fail("expected attrs object for \{path}")
        }
        assert_eq(
          m.get("names"),
          Some(Json::array([Json::string(expected_name)])),
        )
        if expected_status == 500 {
          match m.get("exceptions") {
            Some(Array(excs)) => assert_eq(excs.length(), 1)
            _ => fail("expected exception for \{path}")
          }
          match m.get("statuses") {
            Some(Array(sts)) => {
              assert_eq(sts.length(), 1)
              match sts[0] {
                Object(st) =>
                  assert_eq(st.get("code"), Some(Json::string("error")))
                _ => fail("expected error status object for \{path}")
              }
            }
            _ => fail("expected status array for \{path}")
          }
        }
      }
      _ => fail("expected JSON object for \{path}")
    }
  }

  // mount("/", sub) and nested mount("/api", mount("", sub.get("/", ...)))
  let slash_app = Router::new().mount(
    "/",
    Router::new().get("/root-slash", fn(_req, _env, _ctx) {
      @http.Response::text("slash")
    }),
  )
  install_mock_cf_tracing()
  let slash_status : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let resp = slash_app.handle(
      make_request(@http.Method::Get, "/root-slash"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    slash_status.val = resp.status
  })
  let slash_raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(slash_status.val, 200)
  match @json.parse(slash_raw) {
    Object(m) => {
      match m.get("attrs") {
        Some(Object(attrs)) =>
          assert_eq(attrs.get("http.route"), Some(Json::string("/root-slash")))
        _ => fail("expected attrs object for /root-slash")
      }
      assert_eq(
        m.get("names"),
        Some(Json::array([Json::string("GET /root-slash")])),
      )
    }
    _ => fail("expected JSON object for /root-slash")
  }

  // Nested empty mount with root route "/" preserves parent mount prefix.
  let nested_root_app = Router::new().mount(
    "/api",
    Router::new().mount(
      "",
      Router::new().get("/", fn(_req, _env, _ctx) {
        @http.Response::text("api-nested-root")
      }),
    ),
  )
  install_mock_cf_tracing()
  let nested_root_status : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let resp = nested_root_app.handle(
      make_request(@http.Method::Get, "/api"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    nested_root_status.val = resp.status
  })
  let nested_root_raw = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(nested_root_status.val, 200)
  match @json.parse(nested_root_raw) {
    Object(m) => {
      match m.get("attrs") {
        Some(Object(attrs)) =>
          assert_eq(attrs.get("http.route"), Some(Json::string("/api")))
        _ => fail("expected attrs object for nested root /api")
      }
      assert_eq(m.get("names"), Some(Json::array([Json::string("GET /api")])))
    }
    _ => fail("expected JSON object for nested root /api")
  }

  // Mounted 404 and 405 must not stamp http.route or rename span.
  install_mock_cf_tracing()
  let s404 : Ref[Int32] = { val: 0, }
  let s405 : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let r1 = app.handle(
      make_request(@http.Method::Get, "/api/v1/missing"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    s404.val = r1.status
    let r2 = app.handle(
      make_request(@http.Method::Get, "/api/v1/pricing/quotes"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    s405.val = r2.status
  })
  let raw_err = read_mock_cf_trace_log_json()
  clear_mock_cf_tracing()
  assert_eq(s404.val, 404)
  assert_eq(s405.val, 405)
  let err_log = @json.parse(raw_err)
  match err_log {
    Object(m) => {
      assert_eq(m.get("attrs"), Some(Json::object(Map([]))))
      assert_eq(m.get("names"), Some(Json::array([])))
    }
    _ => fail("expected JSON object")
  }
}
