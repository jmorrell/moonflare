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
  @runtime.run_async(async fn() noraise {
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
    let env : TestEnv = { greeting: "hello" }
    let ctx = @runtime.ExecutionContext::new(1)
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
extenum @http.TypedBox += {
  RouterTestStr(String)
  RouterTestInt(Int)
}

///|
fn make_str_key(name : String) -> @http.TypedKey[String] {
  @http.TypedKey::new(
    name~,
    box=v => RouterTestStr(v),
    unbox=b => {
      match b {
        RouterTestStr(v) => Some(v)
        _ => None
      }
    },
  )
}

///|
fn make_int_key(name : String) -> @http.TypedKey[Int] {
  @http.TypedKey::new(
    name~,
    box=v => RouterTestInt(v),
    unbox=b => {
      match b {
        RouterTestInt(v) => Some(v)
        _ => None
      }
    },
  )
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
fn unwrap_resp(r : Ref[@http.Response?], label : String) -> @http.Response raise {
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
  @runtime.run_async(async fn() noraise {
    let app : @router.Router[@runtime.Env] = @router.Router::new()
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
      .delete("/items", fn(_req, _env, _ctx) {
        @http.Response::text("deleted")
      })
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(1)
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
  let parent_saw_sub_local : Ref[Int?] = Ref(None)
  let r_root : Ref[@http.Response?] = Ref(None)
  let r_exact : Ref[@http.Response?] = Ref(None)
  let r_nested : Ref[@http.Response?] = Ref(None)
  let r_boundary : Ref[@http.Response?] = Ref(None)
  let r_405 : Ref[@http.Response?] = Ref(None)
  let r_sub_nf : Ref[@http.Response?] = Ref(None)
  @runtime.run_async(async fn() noraise {
    let api : @router.Router[@runtime.Env] = @router.Router::new()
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

    let root : @router.Router[@runtime.Env] = @router.Router::new()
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

    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(1)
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
      root.handle(
        req_with(@http.Method::Get, "https://example.com/"),
        env,
        ctx,
      ),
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
  @runtime.run_async(async fn() noraise {
    let v1 : @router.Router[@runtime.Env] = @router.Router::new()
    let _ = v1
      .get("/ping", fn(req, _env, _ctx) {
        @http.Response::text("v1:" + req.url.pathname)
      })
      .get("/fail", fn(_req, _env, _ctx) raise {
        raise CustomBoom("from-v1")
      })

    let v2 : @router.Router[@runtime.Env] = @router.Router::new()
    let _ = v2
      .get("/fail", fn(_req, _env, _ctx) raise {
        raise CustomBoom("from-v2")
      })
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

    let api : @router.Router[@runtime.Env] = @router.Router::new()
    let _ = api
      .get("/info", fn(_req, _env, _ctx) { @http.Response::text("api-info") })
      .mount("/v1", v1)
      .mount("/v2", v2)

    let root_sub : @router.Router[@runtime.Env] = @router.Router::new()
    let _ = root_sub.get("/docs", fn(req, _env, _ctx) {
      @http.Response::text("docs:" + req.url.pathname)
    })

    let root : @router.Router[@runtime.Env] = @router.Router::new()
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

    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(1)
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
    let fallback_only : @router.Router[@runtime.Env] = @router.Router::new()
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
test "router.new() infers @runtime.Env without type annotations" {
  let out : Ref[@http.Response?] = Ref(None)
  @runtime.run_async(async fn() noraise {
    let api = @router.new().get("/health", fn(_req, _env, _ctx) {
      @http.Response::text("ok")
    })
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(1)
    out.val = Some(
      api.handle(req_with(@http.Method::Get, "https://example.com/health"), env, ctx),
    )
  })
  let resp = unwrap_resp(out, "health")
  assert_eq(resp.status, 200)
  assert_eq(resp.body_text(), "ok")
}
