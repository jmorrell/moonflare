///|
suberror CustomBoom {
  CustomBoom(String)
}

///|
struct TestEnv {
  greeting : String
}

///|
test "router generic Router[E], sync handlers, and on_error(Error)" {
  let r1_ref : Ref[@http.Response?] = Ref(None)
  let r2_ref : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let app : @router.Router[TestEnv] = @router.Router::new()
    let _ = app
      .get("/hi/:name", fn(req, env, _ctx) {
        let name = req.param("name").unwrap_or("world")
        @http.Response::text("\{env.greeting}, \{name}")
      })
      .get("/boom", fn(_req, _env, _ctx) raise { raise CustomBoom("kaboom") })
      .on_error(fn(_req, _env, _ctx, err) {
        match err {
          CustomBoom(msg) => @http.Response::text("caught: \{msg}", status=500)
          _ => @http.Response::error("unexpected", status=500)
        }
      })
    let env : TestEnv = { greeting: "hello", }
    let ctx = @workers.ExecutionContext::new(1)
    r1_ref.val = Some(
      app.handle(
        @http.Request::new(
          @http.Method::Get,
          @http.Url::parse("https://example.com/hi/moon"),
        ),
        env,
        ctx,
      ),
    )
    r2_ref.val = Some(
      app.handle(
        @http.Request::new(
          @http.Method::Get,
          @http.Url::parse("https://example.com/boom"),
        ),
        env,
        ctx,
      ),
    )
  })
  let r1 = match r1_ref.val {
    Some(r) => r
    None => fail("missing r1")
  }
  assert_eq(r1.status, 200)
  assert_eq(r1.body_text(), "hello, moon")
  let r2 = match r2_ref.val {
    Some(r) => r
    None => fail("missing r2")
  }
  assert_eq(r2.status, 500)
  assert_eq(r2.body_text(), "caught: kaboom")
}

///|
fn make_str_key(name : String) -> @http.TypedKey[String] {
  @http.TypedKey::new(name)
}

///|
fn make_int_key(name : String) -> @http.TypedKey[Int32] {
  @http.TypedKey::new(name)
}

///|
fn req_with(
  http_method : @http.Method,
  url : String,
  headers~ : @http.Headers = @http.Headers::new(),
) -> @http.Request {
  @http.Request::new(http_method, @http.Url::parse(url), headers~)
}

///|
fn unwrap_resp(
  r : Ref[@http.Response?],
  label : String,
) -> @http.Response raise {
  match r.val {
    Some(resp) => resp
    None => fail("missing " + label)
  }
}

///|
test "router pre-parsed segments, precedence, slashes, and 405 allow" {
  let r_static : Ref[@http.Response?] = Ref(None)
  let r_param : Ref[@http.Response?] = Ref(None)
  let r_wild : Ref[@http.Response?] = Ref(None)
  let r_bare : Ref[@http.Response?] = Ref(None)
  let r_405 : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let app : @router.Router[@workers.Env] = @router.Router::new()
    let _ = app
      .get("/users/*rest", fn(req, _env, _ctx) {
        @http.Response::text("wild:" + req.param("rest").unwrap_or(""))
      })
      .get("/users/:id", fn(req, _env, _ctx) {
        @http.Response::text("param:" + req.param("id").unwrap_or(""))
      })
      .get("/users/me", fn(_req, _env, _ctx) {
        @http.Response::text("static:me")
      })
      .get("/raw/*", fn(req, _env, _ctx) {
        @http.Response::text("bare:" + req.param("wildcard").unwrap_or(""))
      })
      .post("/items", fn(_req, _env, _ctx) {
        @http.Response::text("created", status=201)
      })
      .post("/items", fn(_req, _env, _ctx) {
        @http.Response::text("created2", status=201)
      })
      .delete("/items", fn(_req, _env, _ctx) { @http.Response::text("deleted") })
    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    r_static.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com//users//me/"),
        env,
        ctx,
      ),
    )
    r_param.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/users/42/"),
        env,
        ctx,
      ),
    )
    r_wild.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/users/42/profile"),
        env,
        ctx,
      ),
    )
    r_bare.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/raw/a/b"),
        env,
        ctx,
      ),
    )
    r_405.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/items"),
        env,
        ctx,
      ),
    )
  })
  assert_eq(unwrap_resp(r_static, "static").body_text(), "static:me")
  assert_eq(unwrap_resp(r_param, "param").body_text(), "param:42")
  assert_eq(unwrap_resp(r_wild, "wild").body_text(), "wild:42/profile")
  assert_eq(unwrap_resp(r_bare, "bare").body_text(), "bare:a/b")
  let resp_405 = unwrap_resp(r_405, "405")
  assert_eq(resp_405.status, 405)
  assert_eq(resp_405.header("allow"), Some("POST, DELETE"))
}

///|
test "router mount prefix matching, boundary safety, query, and locals" {
  let user_key = make_str_key("user")
  let status_code_key = make_int_key("sub_code")
  let log : Array[String] = []
  let parent_path_after : Ref[String] = Ref("")
  let first_parent_path : Ref[String] = Ref("")
  let parent_saw_sub_local : Ref[Int32?] = Ref(None)
  let r_root : Ref[@http.Response?] = Ref(None)
  let r_exact : Ref[@http.Response?] = Ref(None)
  let r_nested : Ref[@http.Response?] = Ref(None)
  let r_boundary : Ref[@http.Response?] = Ref(None)
  let r_405 : Ref[@http.Response?] = Ref(None)
  let r_sub_nf : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let api : @router.Router[@workers.Env] = @router.Router::new()
    let _ = api
      .use_middleware(async fn(req, env, ctx, next) {
        log.push("sub-before")
        let resp = next(req, env, ctx)
        log.push("sub-after")
        resp.with_header("x-sub-mw", "1")
      })
      .get("/", fn(req, _env, _ctx) {
        let user = req.get_local(user_key).unwrap_or("anon")
        @http.Response::text("api-root:" + req.url.pathname + ":" + user)
      })
      .get("/users/:id", fn(req, _env, _ctx) {
        log.push("handler")
        req.set_local(status_code_key, 202)
        let id = req.param("id").unwrap_or("")
        let q = req.query("tab").unwrap_or("none")
        let h = req.header("x-trace").unwrap_or("")
        let u = req.get_local(user_key).unwrap_or("anon")
        @http.Response::text(
          "path=\{req.url.pathname}|id=\{id}|tab=\{q}|trace=\{h}|user=\{u}",
        )
      })
      .post("/items", fn(_req, _env, _ctx) {
        @http.Response::text("created", status=201)
      })
      .not_found(fn(req, _env, _ctx) {
        @http.Response::text("sub-404:" + req.url.pathname, status=404)
      })

    let root : @router.Router[@workers.Env] = @router.Router::new()
    let _ = root
      .use_middleware(async fn(req, env, ctx, next) {
        log.push("root-before")
        req.set_local(user_key, "alice")
        let resp = next(req, env, ctx)
        log.push("root-after")
        parent_path_after.val = req.url.pathname
        if req.get_local(status_code_key) is Some(code) {
          parent_saw_sub_local.val = Some(code)
        }
        resp.with_header("x-root-mw", "1")
      })
      .get("/", fn(_req, _env, _ctx) { @http.Response::text("root") })
      .get("/apiv2", fn(_req, _env, _ctx) { @http.Response::text("apiv2") })
      .mount("/api/", api)

    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    let headers = @http.Headers::new()
    headers.set("x-trace", "t-99")

    let nested_resp = root.handle(
      req_with(
        @http.Method::Get,
        "https://example.com/api/users/42?tab=posts",
        headers~,
      ),
      env,
      ctx,
    )
    r_nested.val = Some(nested_resp)
    first_parent_path.val = parent_path_after.val
    r_exact.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api"),
        env,
        ctx,
      ),
    )
    r_boundary.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/apiv2"),
        env,
        ctx,
      ),
    )
    r_root.val = Some(
      root.handle(req_with(@http.Method::Get, "https://example.com/"), env, ctx),
    )
    r_405.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/items"),
        env,
        ctx,
      ),
    )
    r_sub_nf.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/missing"),
        env,
        ctx,
      ),
    )
  })

  let nested = unwrap_resp(r_nested, "nested")
  assert_eq(nested.status, 200)
  assert_eq(
    nested.body_text(),
    "path=/users/42|id=42|tab=posts|trace=t-99|user=alice",
  )
  assert_eq(nested.header("x-root-mw"), Some("1"))
  assert_eq(nested.header("x-sub-mw"), Some("1"))

  let exact = unwrap_resp(r_exact, "exact")
  assert_eq(exact.status, 200)
  assert_eq(exact.body_text(), "api-root:/:alice")

  let boundary = unwrap_resp(r_boundary, "boundary")
  assert_eq(boundary.status, 200)
  assert_eq(boundary.body_text(), "apiv2")
  assert_eq(boundary.header("x-sub-mw"), None)

  assert_eq(unwrap_resp(r_root, "root").body_text(), "root")

  let resp_405 = unwrap_resp(r_405, "405")
  assert_eq(resp_405.status, 405)
  assert_eq(resp_405.header("allow"), Some("POST"))
  assert_eq(resp_405.header("x-sub-mw"), Some("1"))

  let sub_nf = unwrap_resp(r_sub_nf, "sub_nf")
  assert_eq(sub_nf.status, 404)
  assert_eq(sub_nf.body_text(), "sub-404:/missing")

  // First request ran root-before -> sub-before -> handler -> sub-after -> root-after
  assert_eq(log[0], "root-before")
  assert_eq(log[1], "sub-before")
  assert_eq(log[2], "handler")
  assert_eq(log[3], "sub-after")
  assert_eq(log[4], "root-after")
  // Parent sees sub-router locals and its own unstripped pathname after next()
  assert_eq(parent_saw_sub_local.val, Some(202))
  assert_eq(first_parent_path.val, "/api/users/42")
  assert_eq(parent_path_after.val, "/api/missing")
}

///|
test "router mount precedence and nested error propagation" {
  let r_health : Ref[@http.Response?] = Ref(None)
  let r_v1_ok : Ref[@http.Response?] = Ref(None)
  let r_v1_err_parent : Ref[@http.Response?] = Ref(None)
  let r_v2_err_local : Ref[@http.Response?] = Ref(None)
  let r_api_fallback : Ref[@http.Response?] = Ref(None)
  let r_root_mount : Ref[@http.Response?] = Ref(None)
  let r_catchall_vs_mount : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let v1 : @router.Router[@workers.Env] = @router.Router::new()
    let _ = v1
      .get("/ping", fn(req, _env, _ctx) {
        @http.Response::text("v1:" + req.url.pathname)
      })
      .get("/fail", fn(_req, _env, _ctx) raise { raise CustomBoom("from-v1") })

    let v2 : @router.Router[@workers.Env] = @router.Router::new()
    let _ = v2
      .get("/fail", fn(_req, _env, _ctx) raise { raise CustomBoom("from-v2") })
      .on_error(fn(req, _env, _ctx, err) {
        match err {
          CustomBoom(msg) =>
            @http.Response::text(
              "v2-caught:\{msg}:\{req.url.pathname}",
              status=502,
            )
          _ => @http.Response::error("other", status=500)
        }
      })

    let api : @router.Router[@workers.Env] = @router.Router::new()
    let _ = api
      .get("/info", fn(_req, _env, _ctx) { @http.Response::text("api-info") })
      .mount("/v1", v1)
      .mount("/v2", v2)

    let root_sub : @router.Router[@workers.Env] = @router.Router::new()
    let _ = root_sub.get("/docs", fn(req, _env, _ctx) {
      @http.Response::text("docs:" + req.url.pathname)
    })

    let root : @router.Router[@workers.Env] = @router.Router::new()
    let _ = root
      .get("/api/health", fn(_req, _env, _ctx) {
        @http.Response::text("parent-health")
      })
      .get("/*rest", fn(req, _env, _ctx) {
        @http.Response::text("catchall:" + req.param("rest").unwrap_or(""))
      })
      .mount("/api", api)
      .mount("", root_sub)
      .on_error(fn(req, _env, _ctx, err) {
        match err {
          CustomBoom(msg) =>
            @http.Response::text(
              "root-caught:\{msg}:\{req.url.pathname}",
              status=500,
            )
          _ => @http.Response::error("other", status=500)
        }
      })

    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    r_health.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/health"),
        env,
        ctx,
      ),
    )
    r_v1_ok.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/ping"),
        env,
        ctx,
      ),
    )
    r_v1_err_parent.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/fail"),
        env,
        ctx,
      ),
    )
    r_v2_err_local.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/v2/fail"),
        env,
        ctx,
      ),
    )
    r_api_fallback.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/info"),
        env,
        ctx,
      ),
    )
    r_catchall_vs_mount.val = Some(
      root.handle(
        req_with(@http.Method::Get, "https://example.com/api/v10"),
        env,
        ctx,
      ),
    )
    let fallback_only : @router.Router[@workers.Env] = @router.Router::new()
    let _ = fallback_only.mount("", root_sub)
    r_root_mount.val = Some(
      fallback_only.handle(
        req_with(@http.Method::Get, "https://example.com/docs"),
        env,
        ctx,
      ),
    )
  })

  assert_eq(unwrap_resp(r_health, "health").body_text(), "parent-health")
  assert_eq(unwrap_resp(r_v1_ok, "v1_ok").body_text(), "v1:/ping")
  let err_parent = unwrap_resp(r_v1_err_parent, "v1_err_parent")
  assert_eq(err_parent.status, 500)
  assert_eq(err_parent.body_text(), "root-caught:from-v1:/api/v1/fail")
  let err_local = unwrap_resp(r_v2_err_local, "v2_err_local")
  assert_eq(err_local.status, 502)
  assert_eq(err_local.body_text(), "v2-caught:from-v2:/fail")
  assert_eq(unwrap_resp(r_api_fallback, "api_fallback").body_text(), "api-info")
  // /api/v10 does NOT match /api/v1 mount; it falls into api (score 10 > /*rest score 1) -> 404.
  assert_eq(unwrap_resp(r_catchall_vs_mount, "v10").status, 404)
  assert_eq(unwrap_resp(r_root_mount, "root_mount").body_text(), "docs:/docs")
}

///|
test "router.new() infers @workers.Env without type annotations" {
  let out : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let api = @router.new().get("/health", fn(_req, _env, _ctx) {
      @http.Response::text("ok")
    })
    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    out.val = Some(
      api.handle(
        req_with(@http.Method::Get, "https://example.com/health"),
        env,
        ctx,
      ),
    )
  })
  let resp = unwrap_resp(out, "health")
  assert_eq(resp.status, 200)
  assert_eq(resp.body_text(), "ok")
}

///|
test "router HttpError converts inside middleware boundary without hitting on_error" {
  let on_error_calls : Ref[Int32] = Ref(0)
  let r_handler : Ref[@http.Response?] = Ref(None)
  let r_mw : Ref[@http.Response?] = Ref(None)
  let r_nf : Ref[@http.Response?] = Ref(None)
  let r_sub : Ref[@http.Response?] = Ref(None)
  let r_json : Ref[@http.Response?] = Ref(None)
  let r_500 : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let cors = @http.Cors::new(origins=["https://app.example.com"])
    let sub = @router.new()
      .use_middleware(async fn(req, env, ctx, next) {
        let resp = next(req, env, ctx)
        resp.with_header("x-sub-outer", "1")
      })
      .get("/denied", fn(_req, _env, _ctx) raise {
        raise @http.HttpError::new(403, message="sub forbidden", headers={
          "x-reason": "role",
        })
      })
      .on_error(fn(_req, _env, _ctx, _err) {
        on_error_calls.val = on_error_calls.val + 1
        @http.Response::error("sub on_error should not run", status=500)
      })

    let app = @router.new()
      .use_cors(cors)
      .use_middleware(async fn(req, env, ctx, next) {
        let resp = next(req, env, ctx)
        resp.with_header("x-outer-mw", "ran")
      })
      .use_at("/protected/*", fn(_req, _env, _ctx, _next) raise {
        raise @http.HttpError::new(401, headers={ "www-authenticate": "Bearer" })
      })
      .get("/missing-item", fn(_req, _env, _ctx) raise {
        raise @http.HttpError::new(404, message="item not found")
      })
      .get("/json-err", fn(_req, _env, _ctx) raise {
        raise @http.HttpError::from_response(
          @http.Response::json({ "code": "conflict" }, status=409),
        )
      })
      .get("/server-err", fn(_req, _env, _ctx) raise {
        raise @http.HttpError::new(503, message="maintenance")
      })
      .get("/protected/data", fn(_req, _env, _ctx) {
        @http.Response::text("secret")
      })
      .mount("/sub", sub)
      .not_found(fn(_req, _env, _ctx) raise {
        raise @http.HttpError::new(410, message="gone")
      })
      .on_error(fn(_req, _env, _ctx, _err) {
        on_error_calls.val = on_error_calls.val + 1
        @http.Response::error("on_error should not run", status=500)
      })

    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    let origin_headers = @http.Headers::new()
    origin_headers.set("origin", "https://app.example.com")

    r_handler.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/missing-item",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_mw.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/protected/data",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_nf.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/nowhere",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_sub.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/sub/denied",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_json.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/json-err",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_500.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/server-err",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
  })

  assert_eq(on_error_calls.val, 0)

  let h = unwrap_resp(r_handler, "handler")
  assert_eq(h.status, 404)
  assert_eq(h.body_text(), "item not found")
  assert_eq(h.header("x-outer-mw"), Some("ran"))
  assert_eq(
    h.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let m = unwrap_resp(r_mw, "mw")
  assert_eq(m.status, 401)
  assert_eq(m.body_text(), "Unauthorized")
  assert_eq(m.header("www-authenticate"), Some("Bearer"))
  assert_eq(m.header("x-outer-mw"), Some("ran"))
  assert_eq(
    m.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let nf = unwrap_resp(r_nf, "nf")
  assert_eq(nf.status, 410)
  assert_eq(nf.body_text(), "gone")
  assert_eq(
    nf.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let s = unwrap_resp(r_sub, "sub")
  assert_eq(s.status, 403)
  assert_eq(s.body_text(), "sub forbidden")
  assert_eq(s.header("x-reason"), Some("role"))
  assert_eq(s.header("x-sub-outer"), Some("1"))
  assert_eq(s.header("x-outer-mw"), Some("ran"))
  assert_eq(
    s.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let j = unwrap_resp(r_json, "json")
  assert_eq(j.status, 409)
  assert_eq(j.header("content-type"), Some("application/json; charset=utf-8"))
  assert_eq(j.body_text(), "{\"code\":\"conflict\"}")
  assert_eq(
    j.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let e503 = unwrap_resp(r_500, "503")
  assert_eq(e503.status, 503)
  assert_eq(e503.body_text(), "maintenance")
  assert_eq(
    e503.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )
}

///|
test "router use_at pattern matching, ordering, and params" {
  let seen_mw_params : Ref[String] = Ref("")
  let seen_route_params : Ref[String] = Ref("")
  let trace_for_api : Array[String] = []
  let r_api_root : Ref[@http.Response?] = Ref(None)
  let r_api_slash : Ref[@http.Response?] = Ref(None)
  let r_api_nested : Ref[@http.Response?] = Ref(None)
  let r_apiv2 : Ref[@http.Response?] = Ref(None)
  let r_other : Ref[@http.Response?] = Ref(None)
  let r_health : Ref[@http.Response?] = Ref(None)
  let r_health_sub : Ref[@http.Response?] = Ref(None)
  let r_user_param : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let app = @router.new()
      .use_middleware(async fn(req, env, ctx, next) {
        if req.url.pathname == "/api/a/b" {
          trace_for_api.push("global-1")
        }
        let resp = next(req, env, ctx)
        resp.with_header("x-global-1", "1")
      })
      .use_at("/api/*", async fn(req, env, ctx, next) {
        if req.url.pathname == "/api/a/b" {
          trace_for_api.push("api-mw")
        }
        let resp = next(req, env, ctx)
        resp.with_header("x-api", "1")
      })
      .use_middleware(async fn(req, env, ctx, next) {
        if req.url.pathname == "/api/a/b" {
          trace_for_api.push("global-2")
        }
        let resp = next(req, env, ctx)
        resp.with_header("x-global-2", "1")
      })
      .use_at("/health", async fn(req, env, ctx, next) {
        let resp = next(req, env, ctx)
        resp.with_header("x-health", "1")
      })
      .use_at("/users/:id/*", async fn(req, env, ctx, next) {
        let id = req.param("id").unwrap_or("")
        let rest = req.param("wildcard").unwrap_or("")
        seen_mw_params.val = "\{id}:\{rest}"
        let resp = next(req, env, ctx)
        resp.with_header("x-user-mw", id)
      })
      .get("/api", fn(_req, _env, _ctx) { @http.Response::text("api-root") })
      .get("/api/a/b", fn(_req, _env, _ctx) {
        trace_for_api.push("handler")
        @http.Response::text("api-nested")
      })
      .get("/apiv2", fn(_req, _env, _ctx) { @http.Response::text("apiv2") })
      .get("/other", fn(_req, _env, _ctx) { @http.Response::text("other") })
      .get("/health", fn(_req, _env, _ctx) { @http.Response::text("ok") })
      .get("/health/live", fn(_req, _env, _ctx) { @http.Response::text("live") })
      .get("/users/:uid/posts/:pid", fn(req, _env, _ctx) {
        let uid = req.param("uid").unwrap_or("")
        let pid = req.param("pid").unwrap_or("")
        seen_route_params.val = "\{uid}:\{pid}"
        @http.Response::text("post")
      })

    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    r_api_root.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/api"),
        env,
        ctx,
      ),
    )
    r_api_slash.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/api/"),
        env,
        ctx,
      ),
    )
    r_api_nested.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/api/a/b"),
        env,
        ctx,
      ),
    )
    r_apiv2.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/apiv2"),
        env,
        ctx,
      ),
    )
    r_other.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/other"),
        env,
        ctx,
      ),
    )
    r_health.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/health"),
        env,
        ctx,
      ),
    )
    r_health_sub.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/health/live"),
        env,
        ctx,
      ),
    )
    r_user_param.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/users/42/posts/99"),
        env,
        ctx,
      ),
    )
  })

  assert_eq(unwrap_resp(r_api_root, "api_root").header("x-api"), Some("1"))
  assert_eq(unwrap_resp(r_api_slash, "api_slash").header("x-api"), Some("1"))
  let nested = unwrap_resp(r_api_nested, "api_nested")
  assert_eq(nested.header("x-api"), Some("1"))
  assert_eq(nested.header("x-global-1"), Some("1"))
  assert_eq(nested.header("x-global-2"), Some("1"))
  assert_eq(trace_for_api, ["global-1", "api-mw", "global-2", "handler"])

  assert_eq(unwrap_resp(r_apiv2, "apiv2").header("x-api"), None)
  assert_eq(unwrap_resp(r_other, "other").header("x-api"), None)
  assert_eq(unwrap_resp(r_health, "health").header("x-health"), Some("1"))
  assert_eq(unwrap_resp(r_health_sub, "health_sub").header("x-health"), None)

  let user_resp = unwrap_resp(r_user_param, "user_param")
  assert_eq(user_resp.status, 200)
  assert_eq(user_resp.header("x-user-mw"), Some("42"))
  assert_eq(seen_mw_params.val, "42:posts/99")
  assert_eq(seen_route_params.val, "42:99")
}

///|
test "router static route beats wildcard in both registration orders" {
  let r_wild_first_exact : Ref[@http.Response?] = Ref(None)
  let r_wild_first_slash : Ref[@http.Response?] = Ref(None)
  let r_wild_first_nested : Ref[@http.Response?] = Ref(None)
  let r_wild_first_deep : Ref[@http.Response?] = Ref(None)
  let r_wild_first_root : Ref[@http.Response?] = Ref(None)
  let r_static_first_exact : Ref[@http.Response?] = Ref(None)
  let r_static_first_slash : Ref[@http.Response?] = Ref(None)
  let r_static_first_nested : Ref[@http.Response?] = Ref(None)
  let r_static_first_deep : Ref[@http.Response?] = Ref(None)
  let r_static_first_root : Ref[@http.Response?] = Ref(None)
  let r_wild_only_exact : Ref[@http.Response?] = Ref(None)
  let r_wild_only_nested : Ref[@http.Response?] = Ref(None)
  let r_head_auto : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)

    let wild_first = @router.new()
      .get("/*key", fn(req, _env, _ctx) {
        @http.Response::text("root-wild:" + req.param("key").unwrap_or(""))
      })
      .get("/", fn(_req, _env, _ctx) { @http.Response::text("root-static") })
      .get("/a/b/*key", fn(req, _env, _ctx) {
        @http.Response::text("wild:" + req.param("key").unwrap_or(""))
      })
      .get("/a/:x/c", fn(req, _env, _ctx) {
        @http.Response::text("param:" + req.param("x").unwrap_or(""))
      })
      .get("/a/b/c", fn(_req, _env, _ctx) { @http.Response::text("static-c") })
      .get("/a/b", fn(_req, _env, _ctx) { @http.Response::text("static-ab") })

    r_wild_first_exact.val = Some(
      wild_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b"),
        env,
        ctx,
      ),
    )
    r_wild_first_slash.val = Some(
      wild_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/"),
        env,
        ctx,
      ),
    )
    r_wild_first_nested.val = Some(
      wild_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/foo/bar"),
        env,
        ctx,
      ),
    )
    r_wild_first_deep.val = Some(
      wild_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/c"),
        env,
        ctx,
      ),
    )
    r_wild_first_root.val = Some(
      wild_first.handle(
        req_with(@http.Method::Get, "https://example.com/"),
        env,
        ctx,
      ),
    )

    let static_first = @router.new()
      .get("/", fn(_req, _env, _ctx) { @http.Response::text("root-static") })
      .get("/*key", fn(req, _env, _ctx) {
        @http.Response::text("root-wild:" + req.param("key").unwrap_or(""))
      })
      .get("/a/b", fn(_req, _env, _ctx) { @http.Response::text("static-ab") })
      .get("/a/b/c", fn(_req, _env, _ctx) { @http.Response::text("static-c") })
      .get("/a/:x/c", fn(req, _env, _ctx) {
        @http.Response::text("param:" + req.param("x").unwrap_or(""))
      })
      .get("/a/b/*key", fn(req, _env, _ctx) {
        @http.Response::text("wild:" + req.param("key").unwrap_or(""))
      })

    r_static_first_exact.val = Some(
      static_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b"),
        env,
        ctx,
      ),
    )
    r_static_first_slash.val = Some(
      static_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/"),
        env,
        ctx,
      ),
    )
    r_static_first_nested.val = Some(
      static_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/foo/bar"),
        env,
        ctx,
      ),
    )
    r_static_first_deep.val = Some(
      static_first.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/c"),
        env,
        ctx,
      ),
    )
    r_static_first_root.val = Some(
      static_first.handle(
        req_with(@http.Method::Get, "https://example.com/"),
        env,
        ctx,
      ),
    )

    let wild_only = @router.new().get("/a/b/*key", fn(req, _env, _ctx) {
      @http.Response::text("wild:" + req.param("key").unwrap_or(""))
    })
    r_wild_only_exact.val = Some(
      wild_only.handle(
        req_with(@http.Method::Get, "https://example.com/a/b"),
        env,
        ctx,
      ),
    )
    r_wild_only_nested.val = Some(
      wild_only.handle(
        req_with(@http.Method::Get, "https://example.com/a/b/foo/bar"),
        env,
        ctx,
      ),
    )

    let head_router = @router.new()
      .head("/a/b/*key", fn(_req, _env, _ctx) {
        @http.Response::text("", headers={ "x-match": "head-wild" })
      })
      .get("/a/b", fn(_req, _env, _ctx) {
        @http.Response::text("body", headers={ "x-match": "get-static" })
      })
    r_head_auto.val = Some(
      head_router.handle(
        req_with(@http.Method::Head, "https://example.com/a/b"),
        env,
        ctx,
      ),
    )
  })

  assert_eq(
    unwrap_resp(r_wild_first_exact, "wild_first_exact").body_text(),
    "static-ab",
  )
  assert_eq(
    unwrap_resp(r_wild_first_slash, "wild_first_slash").body_text(),
    "static-ab",
  )
  assert_eq(
    unwrap_resp(r_wild_first_nested, "wild_first_nested").body_text(),
    "wild:foo/bar",
  )
  assert_eq(
    unwrap_resp(r_wild_first_deep, "wild_first_deep").body_text(),
    "static-c",
  )
  assert_eq(
    unwrap_resp(r_wild_first_root, "wild_first_root").body_text(),
    "root-static",
  )

  assert_eq(
    unwrap_resp(r_static_first_exact, "static_first_exact").body_text(),
    "static-ab",
  )
  assert_eq(
    unwrap_resp(r_static_first_slash, "static_first_slash").body_text(),
    "static-ab",
  )
  assert_eq(
    unwrap_resp(r_static_first_nested, "static_first_nested").body_text(),
    "wild:foo/bar",
  )
  assert_eq(
    unwrap_resp(r_static_first_deep, "static_first_deep").body_text(),
    "static-c",
  )
  assert_eq(
    unwrap_resp(r_static_first_root, "static_first_root").body_text(),
    "root-static",
  )

  assert_eq(
    unwrap_resp(r_wild_only_exact, "wild_only_exact").body_text(),
    "wild:",
  )
  assert_eq(
    unwrap_resp(r_wild_only_nested, "wild_only_nested").body_text(),
    "wild:foo/bar",
  )

  let head_resp = unwrap_resp(r_head_auto, "head_auto")
  assert_eq(head_resp.status, 200)
  assert_eq(head_resp.header("x-match"), Some("get-static"))
  assert_eq(head_resp.body_text(), "")
}

///|
test "router sub-router not_found fallthrough and parent error/CORS wrapping" {
  let r_sub_fallthrough : Ref[@http.Response?] = Ref(None)
  let r_deep_fallthrough : Ref[@http.Response?] = Ref(None)
  let r_sub_custom_nf : Ref[@http.Response?] = Ref(None)
  let r_sub_auth_401 : Ref[@http.Response?] = Ref(None)
  let r_sub_spa_200 : Ref[@http.Response?] = Ref(None)
  let r_sub_err_cors : Ref[@http.Response?] = Ref(None)
  let r_no_nf_header : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let cors = @http.Cors::new(origins=["https://app.example.com"])
    let origin_headers = @http.Headers::new()
    origin_headers.set("origin", "https://app.example.com")

    let v1 = @router.new()
      .get("/ping", fn(_req, _env, _ctx) { @http.Response::text("pong") })
      .get("/fail", fn(_req, _env, _ctx) raise { raise CustomBoom("v1-boom") })

    let api = @router.new()
      .use_middleware(async fn(req, env, ctx, next) {
        let resp = next(req, env, ctx)
        resp.with_header("x-api-mw", "1")
      })
      .mount("/v1", v1)

    let custom_sub = @router.new().not_found(fn(req, _env, _ctx) {
      @http.Response::text("sub-custom:\{req.url.pathname}", status=404)
    })

    let authed_sub = @router.new().use_middleware(fn(_req, _env, _ctx, _next) {
      @http.Response::text("unauthorized", status=401)
    })

    let spa_sub = @router.new().use_middleware(async fn(req, env, ctx, next) {
      let resp = next(req, env, ctx)
      if resp.status == 404 {
        @http.Response::text("spa-index")
      } else {
        resp
      }
    })

    let root = @router.new()
      .use_cors(cors)
      .use_middleware(async fn(req, env, ctx, next) {
        let resp = next(req, env, ctx)
        resp.with_header("x-root-mw", "1")
      })
      .mount("/api", api)
      .mount("/custom", custom_sub)
      .mount("/authed", authed_sub)
      .mount("/spa", spa_sub)
      .not_found(fn(req, _env, _ctx) {
        @http.Response::json({ "error": "parent", "path": req.url.pathname }, status=404)
      })
      .on_error(fn(req, _env, _ctx, err) {
        @http.Response::json(
          { "error": "\{err}", "path": req.url.pathname },
          status=500,
        )
      })

    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    r_sub_fallthrough.val = Some(
      root.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/api/unknown",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_deep_fallthrough.val = Some(
      root.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/api/v1/unknown",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_sub_custom_nf.val = Some(
      root.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/custom/unknown",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_sub_auth_401.val = Some(
      root.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/authed/unknown",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_sub_spa_200.val = Some(
      root.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/spa/deep/page",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )
    r_sub_err_cors.val = Some(
      root.handle(
        req_with(
          @http.Method::Get,
          "https://api.example.com/api/v1/fail",
          headers=origin_headers,
        ),
        env,
        ctx,
      ),
    )

    // When neither parent nor sub defines not_found, sub middleware headers are preserved.
    let no_nf_root = @router.new().mount("/api", api)
    r_no_nf_header.val = Some(
      no_nf_root.handle(
        req_with(@http.Method::Get, "https://api.example.com/api/unknown"),
        env,
        ctx,
      ),
    )
  })

  let sub_ft = unwrap_resp(r_sub_fallthrough, "sub_fallthrough")
  assert_eq(sub_ft.status, 404)
  assert_eq(sub_ft.header("content-type"), Some("application/json; charset=utf-8"))
  assert_eq(sub_ft.body_text(), "{\"error\":\"parent\",\"path\":\"/api/unknown\"}")
  assert_eq(sub_ft.header("x-root-mw"), Some("1"))
  assert_eq(
    sub_ft.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let deep_ft = unwrap_resp(r_deep_fallthrough, "deep_fallthrough")
  assert_eq(deep_ft.status, 404)
  assert_eq(
    deep_ft.body_text(),
    "{\"error\":\"parent\",\"path\":\"/api/v1/unknown\"}",
  )

  let custom_nf = unwrap_resp(r_sub_custom_nf, "sub_custom_nf")
  assert_eq(custom_nf.status, 404)
  assert_eq(custom_nf.body_text(), "sub-custom:/unknown")

  let auth_401 = unwrap_resp(r_sub_auth_401, "sub_auth_401")
  assert_eq(auth_401.status, 401)
  assert_eq(auth_401.body_text(), "unauthorized")

  let spa_200 = unwrap_resp(r_sub_spa_200, "sub_spa_200")
  assert_eq(spa_200.status, 200)
  assert_eq(spa_200.body_text(), "spa-index")

  let sub_err = unwrap_resp(r_sub_err_cors, "sub_err_cors")
  assert_eq(sub_err.status, 500)
  assert_eq(sub_err.header("x-root-mw"), Some("1"))
  assert_eq(
    sub_err.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let no_nf = unwrap_resp(r_no_nf_header, "no_nf_header")
  assert_eq(no_nf.status, 404)
  assert_eq(no_nf.header("x-api-mw"), Some("1"))
}

///|
test "router percent-decodes :param values (preserving +) and safely decodes *wildcard" {
  let r_space_plus : Ref[@http.Response?] = Ref(None)
  let r_slash : Ref[@http.Response?] = Ref(None)
  let r_utf8 : Ref[@http.Response?] = Ref(None)
  let r_bad_pct : Ref[@http.Response?] = Ref(None)
  let r_wild : Ref[@http.Response?] = Ref(None)
  let r_wild_slash : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let app = @router.new()
      .get("/items/:id", fn(req, _env, _ctx) {
        @http.Response::text(req.param("id").unwrap_or(""))
      })
      .get("/files/*path", fn(req, _env, _ctx) {
        @http.Response::text(req.param("path").unwrap_or(""))
      })
    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    r_space_plus.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/items/hello%20world+v1"),
        env,
        ctx,
      ),
    )
    r_slash.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/items/feat%2Flogin"),
        env,
        ctx,
      ),
    )
    r_utf8.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/items/caf%C3%A9"),
        env,
        ctx,
      ),
    )
    r_bad_pct.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/items/100%ZZ"),
        env,
        ctx,
      ),
    )
    r_wild.val = Some(
      app.handle(
        req_with(
          @http.Method::Get,
          "https://example.com/files/docs/my%20file+1/caf%C3%A9.txt",
        ),
        env,
        ctx,
      ),
    )
    r_wild_slash.val = Some(
      app.handle(
        req_with(@http.Method::Get, "https://example.com/files/a/..%2Fsecret"),
        env,
        ctx,
      ),
    )
  })
  assert_eq(unwrap_resp(r_space_plus, "space_plus").body_text(), "hello world+v1")
  assert_eq(unwrap_resp(r_slash, "slash").body_text(), "feat/login")
  assert_eq(unwrap_resp(r_utf8, "utf8").body_text(), "café")
  assert_eq(unwrap_resp(r_bad_pct, "bad_pct").body_text(), "100%ZZ")
  assert_eq(unwrap_resp(r_wild, "wild").body_text(), "docs/my file+1/café.txt")
  assert_eq(unwrap_resp(r_wild_slash, "wild_slash").body_text(), "a/..%2Fsecret")
}

///|
test "router 405 beats shorter mounted auth sub-router and mount beats parent param routes" {
  let r_login_get : Ref[@http.Response?] = Ref(None)
  let r_users_del : Ref[@http.Response?] = Ref(None)
  let r_authed_ok : Ref[@http.Response?] = Ref(None)
  let r_param_vs_mount_1 : Ref[@http.Response?] = Ref(None)
  let r_param_vs_mount_deep : Ref[@http.Response?] = Ref(None)
  let r_param_vs_mount_mid : Ref[@http.Response?] = Ref(None)
  let r_static_beats_mount : Ref[@http.Response?] = Ref(None)
  let r_static_exact_beats_mount : Ref[@http.Response?] = Ref(None)
  let r_wild_loses_to_mount : Ref[@http.Response?] = Ref(None)
  let r_post_param_allows_mount : Ref[@http.Response?] = Ref(None)
  @workers.run_async(async fn() noraise {
    let authed = @router.new()
      .use_middleware(fn(_req, _env, _ctx, _next) {
        @http.Response::text("unauthorized", status=401)
      })
      .get("/secret", fn(_req, _env, _ctx) { @http.Response::text("secret") })

    let v1 = @router.new()
      .get("/", fn(_req, _env, _ctx) { @http.Response::text("v1-root") })
      .get("/a/b/c", fn(_req, _env, _ctx) { @http.Response::text("v1-abc") })
      .get("/status", fn(_req, _env, _ctx) { @http.Response::text("v1-status") })
      .get("/items", fn(_req, _env, _ctx) { @http.Response::text("v1-items") })

    let auth_app = @router.new()
      .post("/api/v1/auth/login", fn(_req, _env, _ctx) {
        @http.Response::text("logged-in")
      })
      .get("/api/v1/users/:id", fn(_req, _env, _ctx) {
        @http.Response::text("user")
      })
      .mount("/", authed)

    let prec_app = @router.new()
      .get("/api/:x", fn(req, _env, _ctx) {
        @http.Response::text("param1:" + req.param("x").unwrap_or(""))
      })
      .get("/api/:x/:y/:z/:w", fn(_req, _env, _ctx) {
        @http.Response::text("param4")
      })
      .get("/api/:x/status", fn(_req, _env, _ctx) {
        @http.Response::text("param-status")
      })
      .get("/api/v1/health", fn(_req, _env, _ctx) {
        @http.Response::text("parent-v1-health")
      })
      .get("/api/v1/exact", fn(_req, _env, _ctx) {
        @http.Response::text("parent-exact")
      })
      .get("/api/v1/*rest", fn(_req, _env, _ctx) {
        @http.Response::text("parent-wild")
      })
      .post("/api/:id", fn(_req, _env, _ctx) { @http.Response::text("created") })
      .mount("/api/v1", v1)
      .mount("/api/v1/exact", @router.new().get("/", fn(_req, _env, _ctx) {
        @http.Response::text("mount-exact")
      }))

    let api_only = @router.new().get("/health", fn(_req, _env, _ctx) {
      @http.Response::text("api-health")
    })
    let param_mismatch_app = @router.new()
      .post("/api/:id", fn(_req, _env, _ctx) { @http.Response::text("created") })
      .mount("/api", api_only)

    let env = @workers.Env::new()
    let ctx = @workers.ExecutionContext::new(1)
    r_login_get.val = Some(
      auth_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/auth/login"),
        env,
        ctx,
      ),
    )
    r_users_del.val = Some(
      auth_app.handle(
        req_with(@http.Method::Delete, "https://example.com/api/v1/users/42"),
        env,
        ctx,
      ),
    )
    r_authed_ok.val = Some(
      auth_app.handle(
        req_with(@http.Method::Get, "https://example.com/secret"),
        env,
        ctx,
      ),
    )
    r_param_vs_mount_1.val = Some(
      prec_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1"),
        env,
        ctx,
      ),
    )
    r_param_vs_mount_deep.val = Some(
      prec_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/a/b/c"),
        env,
        ctx,
      ),
    )
    r_param_vs_mount_mid.val = Some(
      prec_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/status"),
        env,
        ctx,
      ),
    )
    r_static_beats_mount.val = Some(
      prec_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/health"),
        env,
        ctx,
      ),
    )
    r_static_exact_beats_mount.val = Some(
      prec_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/exact"),
        env,
        ctx,
      ),
    )
    r_wild_loses_to_mount.val = Some(
      prec_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/v1/items"),
        env,
        ctx,
      ),
    )
    r_post_param_allows_mount.val = Some(
      param_mismatch_app.handle(
        req_with(@http.Method::Get, "https://example.com/api/health"),
        env,
        ctx,
      ),
    )
  })

  let login_get = unwrap_resp(r_login_get, "login_get")
  assert_eq(login_get.status, 405)
  assert_eq(login_get.header("allow"), Some("POST"))

  let users_del = unwrap_resp(r_users_del, "users_del")
  assert_eq(users_del.status, 405)
  assert_eq(users_del.header("allow"), Some("GET, HEAD"))

  assert_eq(unwrap_resp(r_authed_ok, "authed_ok").status, 401)
  assert_eq(unwrap_resp(r_param_vs_mount_1, "param_vs_mount_1").body_text(), "v1-root")
  assert_eq(
    unwrap_resp(r_param_vs_mount_deep, "param_vs_mount_deep").body_text(),
    "v1-abc",
  )
  assert_eq(
    unwrap_resp(r_param_vs_mount_mid, "param_vs_mount_mid").body_text(),
    "v1-status",
  )
  assert_eq(
    unwrap_resp(r_static_beats_mount, "static_beats_mount").body_text(),
    "parent-v1-health",
  )
  assert_eq(
    unwrap_resp(r_static_exact_beats_mount, "static_exact_beats_mount").body_text(),
    "parent-exact",
  )
  assert_eq(
    unwrap_resp(r_wild_loses_to_mount, "wild_loses_to_mount").body_text(),
    "v1-items",
  )
  assert_eq(
    unwrap_resp(r_post_param_allows_mount, "post_param_allows_mount").body_text(),
    "api-health",
  )
}
