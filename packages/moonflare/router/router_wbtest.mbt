///|
fn install_test_host() -> Unit {
  ()
}

///|
async fn test_async_touch() -> Unit noraise {
  let _ = @runtime.Env::new().var_opt("__noop") catch { _ => None }
}

///|
fn make_request(http_method : @http.Method, path : String) -> @http.Request {
  @http.Request::new(http_method, @http.Url::parse("https://example.com" + path))
}

///|
fn response_text(resp : @http.Response) -> String {
  resp.body_text()
}

///|
test "Router static route and default not found" {
  install_test_host()
  let router = Router::new().get("/plaintext", async fn(_req, _env, _ctx) {
    test_async_touch()
    @http.Response::text("plain")
  })
  let status : Ref[Int32] = { val: 0, }
  let body : Ref[String] = { val: "", }
  let missing_status : Ref[Int32] = { val: 0, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/plaintext"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
    body.val = response_text(resp)
    let missing = router.handle(
      make_request(@http.Method::Get, "/missing"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    missing_status.val = missing.status
  })
  assert_eq(status.val, 200)
  assert_eq(body.val, "plain")
  assert_eq(missing_status.val, 404)
}

///|
test "Router named params and wildcard tail" {
  install_test_host()
  let router = Router::new()
    .get("/users/:id", async fn(req, _env, _ctx) {
      test_async_touch()
      let id = match req.param("id") {
        Some(v) => v
        None => "none"
      }
      @http.Response::text("user:" + id)
    })
    .get("/api/v1/users/:user_id/posts/:post_id", async fn(req, _env, _ctx) {
      test_async_touch()
      let uid = match req.param("user_id") {
        Some(v) => v
        None => ""
      }
      let pid = match req.param("post_id") {
        Some(v) => v
        None => ""
      }
      @http.Response::text(uid + "/" + pid)
    })
    .get("/files/*path", async fn(req, _env, _ctx) {
      test_async_touch()
      let p = match req.param("path") {
        Some(v) => v
        None => ""
      }
      @http.Response::text("file:" + p)
    })
  let user_body : Ref[String] = { val: "", }
  let post_body : Ref[String] = { val: "", }
  let wildcard_body : Ref[String] = { val: "", }
  let root_wildcard : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let r1 = router.handle(
      make_request(@http.Method::Get, "/users/alice"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    user_body.val = response_text(r1)
    let r2 = router.handle(
      make_request(@http.Method::Get, "/api/v1/users/7/posts/99"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    post_body.val = response_text(r2)
    let r3 = router.handle(
      make_request(@http.Method::Get, "/files/a/b/c.txt"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    wildcard_body.val = response_text(r3)
    let r4 = router.handle(
      make_request(@http.Method::Get, "/files"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    root_wildcard.val = response_text(r4)
  })
  assert_eq(user_body.val, "user:alice")
  assert_eq(post_body.val, "7/99")
  assert_eq(wildcard_body.val, "file:a/b/c.txt")
  assert_eq(root_wildcard.val, "file:")
}

///|
test "Router method registration and 405 handling" {
  install_test_host()
  let router = Router::new()
    .post("/items", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("created", status=201)
    })
    .put("/items", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("replaced")
    })
    .patch("/items", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("patched")
    })
    .delete("/items", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("deleted")
    })
    .options("/items", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("", status=204)
    })
    .all("/any", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("any")
    })
  let post_status : Ref[Int32] = { val: 0, }
  let get_status : Ref[Int32] = { val: 0, }
  let allow : Ref[String?] = { val: None, }
  let any_body : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let p = router.handle(
      make_request(@http.Method::Post, "/items"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    post_status.val = p.status
    let g = router.handle(
      make_request(@http.Method::Get, "/items"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    get_status.val = g.status
    allow.val = g.header("allow")
    let a = router.handle(
      make_request(@http.Method::Other("CUSTOM"), "/any"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    any_body.val = response_text(a)
  })
  assert_eq(post_status.val, 201)
  assert_eq(get_status.val, 405)
  let allow_val = match allow.val {
    Some(v) => v
    None => ""
  }
  assert_true(allow_val.contains("POST"))
  assert_true(allow_val.contains("PUT"))
  assert_true(allow_val.contains("PATCH"))
  assert_true(allow_val.contains("DELETE"))
  assert_true(allow_val.contains("OPTIONS"))
  assert_eq(any_body.val, "any")
}

///|
test "Router middleware execution order and response mutation" {
  install_test_host()
  let log : Array[String] = []
  let router = Router::new()
    .use_middleware(async fn(req, env, ctx, next) {
      test_async_touch()
      log.push("mw1-before")
      let resp = next(req, env, ctx)
      log.push("mw1-after")
      resp.with_header("x-mw1", "yes")
    })
    .use_middleware(async fn(req, env, ctx, next) {
      test_async_touch()
      log.push("mw2-before")
      let resp = next(req, env, ctx)
      log.push("mw2-after")
      resp.with_header("x-mw2", "yes")
    })
    .get("/chain", async fn(_req, _env, _ctx) {
      test_async_touch()
      log.push("handler")
      @http.Response::text("ok")
    })
  let status : Ref[Int32] = { val: 0, }
  let h1 : Ref[String?] = { val: None, }
  let h2 : Ref[String?] = { val: None, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/chain"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
    h1.val = resp.header("x-mw1")
    h2.val = resp.header("x-mw2")
  })
  assert_eq(status.val, 200)
  assert_eq(h1.val, Some("yes"))
  assert_eq(h2.val, Some("yes"))
  let expected : Array[String] = [
    "mw1-before", "mw2-before", "handler", "mw2-after", "mw1-after",
  ]
  assert_eq(log, expected)
}

///|
test "Router middleware can short-circuit" {
  install_test_host()
  let router = Router::new()
    .use_middleware(async fn(_req, _env, _ctx, _next) {
      test_async_touch()
      @http.Response::text("blocked", status=401)
    })
    .get("/secret", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("secret")
    })
  let status : Ref[Int32] = { val: 0, }
  let body : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/secret"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
    body.val = response_text(resp)
  })
  assert_eq(status.val, 401)
  assert_eq(body.val, "blocked")
}

///|
test "Router custom not_found and on_error fallbacks" {
  install_test_host()
  let router = Router::new()
    .get("/boom", async fn(_req, _env, _ctx) {
      test_async_touch()
      raise @runtime.HostError("boom")
    })
    .not_found(async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("custom not found", status=418)
    })
    .on_error(async fn(_req, _env, _ctx, err) {
      test_async_touch()
      @http.Response::text("handled: \{err}", status=503)
    })
  let nf_status : Ref[Int32] = { val: 0, }
  let nf_body : Ref[String] = { val: "", }
  let err_status : Ref[Int32] = { val: 0, }
  let err_body : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let nf = router.handle(
      make_request(@http.Method::Get, "/nope"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    nf_status.val = nf.status
    nf_body.val = response_text(nf)
    let err = router.handle(
      make_request(@http.Method::Get, "/boom"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    err_status.val = err.status
    err_body.val = response_text(err)
  })
  assert_eq(nf_status.val, 418)
  assert_eq(nf_body.val, "custom not found")
  assert_eq(err_status.val, 503)
  assert_eq(err_body.val, "handled: boom")
}

///|
test "Router default error fallback returns 500" {
  install_test_host()
  let router = Router::new().get("/boom", async fn(_req, _env, _ctx) {
    test_async_touch()
    raise @runtime.HostError("kaboom")
  })
  let status : Ref[Int32] = { val: 0, }
  let body : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/boom"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    status.val = resp.status
    body.val = response_text(resp)
  })
  assert_eq(status.val, 500)
  assert_true(body.val.contains("Internal Server Error"))
}

///|
test "Router prefers static route over param and param over wildcard" {
  install_test_host()
  let router = Router::new()
    .get("/users/:id", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("param")
    })
    .get("/users/me", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("static")
    })
    .get("/users/*rest", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("wild")
    })
  let static_body : Ref[String] = { val: "", }
  let param_body : Ref[String] = { val: "", }
  let wild_body : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let a = router.handle(
      make_request(@http.Method::Get, "/users/me"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    static_body.val = response_text(a)
    let b = router.handle(
      make_request(@http.Method::Get, "/users/42"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    param_body.val = response_text(b)
    let c = router.handle(
      make_request(@http.Method::Get, "/users/42/extra"),
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    wild_body.val = response_text(c)
  })
  assert_eq(static_body.val, "static")
  assert_eq(param_body.val, "param")
  assert_eq(wild_body.val, "wild")
}

///|
test "Router use_cors handles preflight OPTIONS and adds CORS headers to responses" {
  install_test_host()
  let cors = @http.Cors::new(
    origins=["https://app.example.com"],
    methods=["GET", "POST"],
    credentials=true,
    max_age=300,
  )
  let router = Router::new()
    .use_cors(cors)
    .get("/items", async fn(_req, _env, _ctx) {
      test_async_touch()
      @http.Response::text("items")
    })

  let preflight_headers = @http.Headers::new()
  preflight_headers.set("origin", "https://app.example.com")
  preflight_headers.set("access-control-request-method", "POST")
  let preflight_req = @http.Request::new(
    @http.Method::Options,
    @http.Url::parse("https://api.example.com/items"),
    headers=preflight_headers,
  )

  let get_headers = @http.Headers::new()
  get_headers.set("origin", "https://app.example.com")
  let get_req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://api.example.com/items"),
    headers=get_headers,
  )

  let preflight_status : Ref[Int32] = { val: 0, }
  let preflight_origin : Ref[String?] = { val: None, }
  let get_status : Ref[Int32] = { val: 0, }
  let get_origin : Ref[String?] = { val: None, }
  @runtime.run_async_for_test(async fn() noraise {
    let p = router.handle(
      preflight_req,
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    preflight_status.val = p.status
    preflight_origin.val = p.header("access-control-allow-origin")

    let g = router.handle(
      get_req,
      @runtime.Env::new(),
      @runtime.ExecutionContext::new(0),
    )
    get_status.val = g.status
    get_origin.val = g.header("access-control-allow-origin")
  })
  assert_eq(preflight_status.val, 204)
  assert_eq(preflight_origin.val, Some("https://app.example.com"))
  assert_eq(get_status.val, 200)
  assert_eq(get_origin.val, Some("https://app.example.com"))
}

///|
priv struct TestAppEnv {
  greeting : String
}

///|
test "Router[E] supports custom typed env and Context[E]" {
  let router : Router[TestAppEnv] = Router::new()
  let _ = router
    .get("/greet/:who", fn(req, env, _ctx) {
      let who = req.param("who").unwrap_or("world")
      @http.Response::text("\{env.greeting}, \{who}!")
    })
    .get("/fail", (_req, _env, _ctx) => {
      raise @runtime.HostError("custom failure")
    })
    .on_error(fn(_req, env, _ctx, err) {
      @http.Response::text("\{env.greeting} error: \{err}", status=502)
    })
  let env : TestAppEnv = { greeting: "Hello" }
  let ok_body : Ref[String] = { val: "" }
  let err_status : Ref[Int] = { val: 0 }
  let err_body : Ref[String] = { val: "" }
  @runtime.run_async_for_test(async fn() noraise {
    let ok = router.handle_context(
      Context::new(
        make_request(@http.Method::Get, "/greet/moon"),
        env,
        @runtime.ExecutionContext::new(0),
      ),
    )
    ok_body.val = response_text(ok)
    let bad = router.handle(
      make_request(@http.Method::Get, "/fail"),
      env,
      @runtime.ExecutionContext::new(0),
    )
    err_status.val = bad.status
    err_body.val = response_text(bad)
  })
  assert_eq(ok_body.val, "Hello, moon!")
  assert_eq(err_status.val, 502)
  assert_eq(err_body.val, "Hello error: custom failure")
}
