///|
fn install_test_host() -> Unit {
  ()
}

///|
fn make_request(http_method : @http.Method, path : String) -> @http.Request {
  @http.Request::new(
    http_method,
    @http.Url::parse("https://example.com" + path),
  )
}

///|
fn response_text(resp : @http.Response) -> String {
  resp.body_text()
}

///|
test "Router static route and default not found" {
  install_test_host()
  let router = Router::new().get("/plaintext", fn(_req, _env, _ctx) {
    @http.Response::text("plain")
  })
  let status : Ref[Int32] = { val: 0, }
  let body : Ref[String] = { val: "", }
  let missing_status : Ref[Int32] = { val: 0, }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/plaintext"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    status.val = resp.status
    body.val = response_text(resp)
    let missing = router.handle(
      make_request(@http.Method::Get, "/missing"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
    .get("/users/:id", fn(req, _env, _ctx) {
      let id = req.param("id").unwrap_or("none")
      @http.Response::text("user:" + id)
    })
    .get("/api/v1/users/:user_id/posts/:post_id", fn(req, _env, _ctx) {
      let uid = req.param("user_id").unwrap_or("")
      let pid = req.param("post_id").unwrap_or("")
      @http.Response::text(uid + "/" + pid)
    })
    .get("/files/*path", fn(req, _env, _ctx) {
      let p = req.param("path").unwrap_or("")
      @http.Response::text("file:" + p)
    })
  let user_body : Ref[String] = { val: "", }
  let post_body : Ref[String] = { val: "", }
  let wildcard_body : Ref[String] = { val: "", }
  let root_wildcard : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let r1 = router.handle(
      make_request(@http.Method::Get, "/users/alice"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    user_body.val = response_text(r1)
    let r2 = router.handle(
      make_request(@http.Method::Get, "/api/v1/users/7/posts/99"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    post_body.val = response_text(r2)
    let r3 = router.handle(
      make_request(@http.Method::Get, "/files/a/b/c.txt"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    wildcard_body.val = response_text(r3)
    let r4 = router.handle(
      make_request(@http.Method::Get, "/files"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
    .post("/items", fn(_req, _env, _ctx) {
      @http.Response::text("created", status=201)
    })
    .put("/items", fn(_req, _env, _ctx) { @http.Response::text("replaced") })
    .patch("/items", fn(_req, _env, _ctx) { @http.Response::text("patched") })
    .delete("/items", fn(_req, _env, _ctx) { @http.Response::text("deleted") })
    .options("/items", fn(_req, _env, _ctx) {
      @http.Response::text("", status=204)
    })
    .all("/any", fn(_req, _env, _ctx) { @http.Response::text("any") })
  let post_status : Ref[Int32] = { val: 0, }
  let get_status : Ref[Int32] = { val: 0, }
  let allow : Ref[String?] = { val: None, }
  let any_body : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let p = router.handle(
      make_request(@http.Method::Post, "/items"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    post_status.val = p.status
    let g = router.handle(
      make_request(@http.Method::Get, "/items"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    get_status.val = g.status
    allow.val = g.header("allow")
    let a = router.handle(
      make_request(@http.Method::Other("CUSTOM"), "/any"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    any_body.val = response_text(a)
  })
  assert_eq(post_status.val, 201)
  assert_eq(get_status.val, 405)
  let allow_val = allow.val.unwrap_or("")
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
      log.push("mw1-before")
      let resp = next(req, env, ctx)
      log.push("mw1-after")
      resp.with_header("x-mw1", "yes")
    })
    .use_middleware(async fn(req, env, ctx, next) {
      log.push("mw2-before")
      let resp = next(req, env, ctx)
      log.push("mw2-after")
      resp.with_header("x-mw2", "yes")
    })
    .get("/chain", fn(_req, _env, _ctx) {
      log.push("handler")
      @http.Response::text("ok")
    })
  let status : Ref[Int32] = { val: 0, }
  let h1 : Ref[String?] = { val: None, }
  let h2 : Ref[String?] = { val: None, }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/chain"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
    .use_middleware(fn(_req, _env, _ctx, _next) {
      @http.Response::text("blocked", status=401)
    })
    .get("/secret", fn(_req, _env, _ctx) { @http.Response::text("secret") })
  let status : Ref[Int32] = { val: 0, }
  let body : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/secret"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
    .get("/boom", (_req, _env, _ctx) => {
      raise @workers.CfError::from_message("boom")
    })
    .not_found(fn(_req, _env, _ctx) {
      @http.Response::text("custom not found", status=418)
    })
    .on_error(fn(_req, _env, _ctx, err) {
      @http.Response::text("handled: \{err}", status=503)
    })
  let nf_status : Ref[Int32] = { val: 0, }
  let nf_body : Ref[String] = { val: "", }
  let err_status : Ref[Int32] = { val: 0, }
  let err_body : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let nf = router.handle(
      make_request(@http.Method::Get, "/nope"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    nf_status.val = nf.status
    nf_body.val = response_text(nf)
    let err = router.handle(
      make_request(@http.Method::Get, "/boom"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
  let router = Router::new().get("/boom", (_req, _env, _ctx) => {
    raise @workers.CfError::from_message("kaboom")
  })
  let status : Ref[Int32] = { val: 0, }
  let body : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let resp = router.handle(
      make_request(@http.Method::Get, "/boom"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    status.val = resp.status
    body.val = response_text(resp)
  })
  assert_eq(status.val, 500)
  assert_eq(body.val, "Internal Server Error")
  assert_false(body.val.contains("kaboom"))
}

///|
test "Router prefers static route over param and param over wildcard" {
  install_test_host()
  let router = Router::new()
    .get("/users/:id", fn(_req, _env, _ctx) { @http.Response::text("param") })
    .get("/users/me", fn(_req, _env, _ctx) { @http.Response::text("static") })
    .get("/users/*rest", fn(_req, _env, _ctx) { @http.Response::text("wild") })
  let static_body : Ref[String] = { val: "", }
  let param_body : Ref[String] = { val: "", }
  let wild_body : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let a = router.handle(
      make_request(@http.Method::Get, "/users/me"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    static_body.val = response_text(a)
    let b = router.handle(
      make_request(@http.Method::Get, "/users/42"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    param_body.val = response_text(b)
    let c = router.handle(
      make_request(@http.Method::Get, "/users/42/extra"),
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
    .get("/items", fn(_req, _env, _ctx) { @http.Response::text("items") })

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
  @workers.run_async(async fn() noraise {
    let p = router.handle(
      preflight_req,
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
    )
    preflight_status.val = p.status
    preflight_origin.val = p.header("access-control-allow-origin")

    let g = router.handle(
      get_req,
      @workers.Env::new(),
      @workers.ExecutionContext::new(0),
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
      raise @workers.CfError::from_message("custom failure")
    })
    .on_error(fn(_req, env, _ctx, err) {
      @http.Response::text("\{env.greeting} error: \{err}", status=502)
    })
  let env : TestAppEnv = { greeting: "Hello", }
  let ok_body : Ref[String] = { val: "", }
  let err_status : Ref[Int32] = { val: 0, }
  let err_body : Ref[String] = { val: "", }
  @workers.run_async(async fn() noraise {
    let ok = router.handle_context(
      Context::new(
        make_request(@http.Method::Get, "/greet/moon"),
        env,
        @workers.ExecutionContext::new(0),
      ),
    )
    ok_body.val = response_text(ok)
    let bad = router.handle(
      make_request(@http.Method::Get, "/fail"),
      env,
      @workers.ExecutionContext::new(0),
    )
    err_status.val = bad.status
    err_body.val = response_text(bad)
  })
  assert_eq(ok_body.val, "Hello, moon!")
  assert_eq(err_status.val, 502)
  assert_eq(err_body.val, "Hello error: custom failure")
}

///|
extern "js" fn make_cancellable_stream(
  on_cancel : () -> Unit,
) -> @cf_sys.JsValue =
  #| (onCancel) => new ReadableStream({
  #|   pull(controller) { controller.enqueue(new TextEncoder().encode("chunk-1")); },
  #|   cancel() { onCancel(); }
  #| })

///|
async test "Router explicit HEAD, auto HEAD fallback on GET (buffered and streaming), and 405 Allow" {
  let get_called_for_explicit_head : Ref[Bool] = Ref(false)
  let explicit_head_called : Ref[Bool] = Ref(false)
  let stream_cancel_called : Ref[Bool] = Ref(false)
  let app = Router::new()
    .head("/*", fn(_req, _env, _ctx) {
      @http.Response::text("", status=200, headers={ "x-match": "wild-head" })
    })
    .head("/exact", fn(_req, _env, _ctx) {
      explicit_head_called.val = true
      @http.Response::new(b"", status=200, headers={
        "x-match": "explicit-head",
        "x-count": "7",
      })
    })
    .get("/exact", fn(_req, _env, _ctx) {
      get_called_for_explicit_head.val = true
      @http.Response::text("should not run")
    })
    .get("/doc", fn(_req, _env, _ctx) {
      let h = @http.Headers::new()
      h.set("x-doc", "yes")
      h.append("set-cookie", "a=1")
      h.append("set-cookie", "b=2")
      @http.Response::text("hello world", status=200, headers=h)
    })
    .get("/stream", fn(_req, _env, _ctx) {
      let raw_stream = make_cancellable_stream(fn() {
        stream_cancel_called.val = true
      })
      @http.Response::from_stream_js(raw_stream, status=206, headers={
        "content-type": "text/plain",
        "x-stream": "true",
      })
    })
    .get("/users/me", fn(_req, _env, _ctx) {
      @http.Response::text("me-body", headers={ "x-match": "static-get" })
    })
    .get("/only-get-post", fn(_req, _env, _ctx) { @http.Response::text("ok") })
    .post("/only-get-post", fn(_req, _env, _ctx) {
      @http.Response::text("created", status=201)
    })
    .post("/post-only", fn(_req, _env, _ctx) {
      @http.Response::text("created", status=201)
    })

  let env = @workers.Env::new()
  let ctx = @workers.ExecutionContext::new(1)
  let explicit = app.handle(
    make_request(@http.Method::Head, "/exact"),
    env,
    ctx,
  )
  let auto_buf = app.handle(make_request(@http.Method::Head, "/doc"), env, ctx)
  let auto_stream = app.handle(
    make_request(@http.Method::Head, "/stream"),
    env,
    ctx,
  )
  let static_wins = app.handle(
    make_request(@http.Method::Head, "/users/me"),
    env,
    ctx,
  )
  let m405_get = app.handle(
    make_request(@http.Method::Delete, "/only-get-post"),
    env,
    ctx,
  )
  let app_no_wild_head = Router::new()
    .get("/items", fn(_req, _env, _ctx) { @http.Response::text("ok") })
    .post("/items", fn(_req, _env, _ctx) {
      @http.Response::text("created", status=201)
    })
    .post("/post-only", fn(_req, _env, _ctx) {
      @http.Response::text("created", status=201)
    })
  let m405_auto_head = app_no_wild_head.handle(
    make_request(@http.Method::Delete, "/items"),
    env,
    ctx,
  )
  let m405_post = app_no_wild_head.handle(
    make_request(@http.Method::Delete, "/post-only"),
    env,
    ctx,
  )

  assert_eq(explicit_head_called.val, true)
  assert_eq(get_called_for_explicit_head.val, false)
  assert_eq(explicit.status, 200)
  assert_eq(explicit.header("x-match"), Some("explicit-head"))
  assert_eq(explicit.header("x-count"), Some("7"))
  assert_eq(explicit.body_text(), "")

  assert_eq(auto_buf.status, 200)
  assert_eq(auto_buf.body_text(), "")
  assert_eq(auto_buf.header("x-doc"), Some("yes"))
  assert_eq(auto_buf.header("content-type"), Some("text/plain; charset=utf-8"))
  assert_eq(auto_buf.headers_all("set-cookie"), ["a=1", "b=2"])

  assert_eq(auto_stream.status, 206)
  assert_eq(auto_stream.header("x-stream"), Some("true"))
  assert_eq(auto_stream.header("content-type"), Some("text/plain"))
  assert_eq(auto_stream.is_buffered(), true)
  assert_eq(auto_stream.body_bytes().length(), 0)
  assert_true(auto_stream.body() is None)
  assert_eq(stream_cancel_called.val, true)

  assert_eq(static_wins.status, 200)
  assert_eq(static_wins.header("x-match"), Some("static-get"))
  assert_eq(static_wins.body_text(), "")

  assert_eq(m405_get.status, 405)
  assert_eq(m405_get.header("allow"), Some("HEAD, GET, POST"))

  assert_eq(m405_auto_head.status, 405)
  assert_eq(m405_auto_head.header("allow"), Some("GET, POST, HEAD"))

  assert_eq(m405_post.status, 405)
  assert_eq(m405_post.header("allow"), Some("POST"))
}
