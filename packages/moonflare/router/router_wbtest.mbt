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

///|
test "decode_path_segment follows RFC 3986 without turning + into space" {
  assert_eq(decode_path_segment("alice", decode_slash=true), "alice")
  assert_eq(decode_path_segment("a+b", decode_slash=true), "a+b")
  assert_eq(decode_path_segment("a%20b+c", decode_slash=true), "a b+c")
  assert_eq(decode_path_segment("a%2Bb", decode_slash=true), "a+b")
  assert_eq(
    decode_path_segment("feat%2Flogin", decode_slash=true),
    "feat/login",
  )
  assert_eq(
    decode_path_segment("feat%2flogin", decode_slash=true),
    "feat/login",
  )
  assert_eq(
    decode_path_segment("feat%2Flogin", decode_slash=false),
    "feat%2Flogin",
  )
  assert_eq(
    decode_path_segment("feat%2flogin", decode_slash=false),
    "feat%2flogin",
  )
  assert_eq(decode_path_segment("caf%C3%A9", decode_slash=true), "café")
  assert_eq(decode_path_segment("%F0%9F%98%80", decode_slash=true), "😀")
  assert_eq(decode_path_segment("100%25", decode_slash=true), "100%")
  assert_eq(decode_path_segment("%252F", decode_slash=true), "%2F")
  assert_eq(decode_path_segment("%252F", decode_slash=false), "%2F")
  assert_eq(decode_path_segment("bad%", decode_slash=true), "bad%")
  assert_eq(decode_path_segment("bad%2", decode_slash=true), "bad%2")
  assert_eq(decode_path_segment("bad%ZZ", decode_slash=true), "bad%ZZ")
  assert_eq(decode_path_segment("bad%2G", decode_slash=true), "bad%2G")
  assert_eq(decode_path_segment("%FF", decode_slash=true).length() > 0, true)
}

///|
test "route_beats_mount and mismatch_beats_mount compare static prefix depth" {
  // Parent static deeper than mount wins.
  assert_true(route_beats_mount(3, 30, false, 2))
  assert_true(route_beats_mount(2, 20, false, 1))
  // Same static prefix: exact static route beats mount; wildcard route loses.
  assert_true(route_beats_mount(2, 20, false, 2))
  assert_false(route_beats_mount(2, 20, true, 2))
  // Concrete mount beats parent param routes with shorter leading static prefix
  // even when the param route has a higher raw score.
  assert_false(route_beats_mount(1, 13, false, 2)) // /api/:x vs mount("/api/v1")
  assert_false(route_beats_mount(1, 22, false, 2)) // /api/:x/:y/:z/:w vs mount("/api/v1")
  assert_false(route_beats_mount(1, 23, false, 2)) // /api/:x/status vs mount("/api/v1")
  assert_false(route_beats_mount(0, 12, false, 1)) // /:a/:b/:c/:d vs mount("/api")
  assert_false(route_beats_mount(0, 0, true, 1)) // /*rest vs mount("/api")
  // Same leading static prefix with param route: /api/:x beats mount("/api").
  assert_true(route_beats_mount(1, 13, false, 1))

  // Mismatch (405) beats mount when deeper static prefix or exact same static path.
  assert_true(mismatch_beats_mount(4, 40, 0)) // POST /api/v1/auth/login vs mount("/")
  assert_true(mismatch_beats_mount(4, 40, 2)) // POST /api/v1/auth/login vs mount("/api/v1")
  assert_true(mismatch_beats_mount(3, 33, 2)) // POST /api/v1/users/:id vs mount("/api/v1")
  assert_true(mismatch_beats_mount(1, 10, 1)) // POST /items vs mount("/items")
  // Param mismatch at same or shorter leading static prefix does NOT block mount.
  assert_false(mismatch_beats_mount(1, 13, 1)) // POST /api/:id vs mount("/api")
  assert_false(mismatch_beats_mount(0, 3, 1)) // POST /:a vs mount("/api")
  assert_false(mismatch_beats_mount(0, 3, 0)) // POST /:a vs mount("/")
}

///|
async test "Router on_error and default 500 run inside outer middleware without recursion" {
  let cors = @http.Cors::new(origins=["https://app.example.com"])
  let env = @workers.Env::new()
  let ctx = @workers.ExecutionContext::new(1)
  let origin_headers = @http.Headers::new()
  origin_headers.set("origin", "https://app.example.com")

  let app = Router::new()
    .use_cors(cors)
    .use_middleware(async fn(req, env, ctx, next) {
      let resp = next(req, env, ctx)
      resp.with_header("x-request-id", "req-42")
    })
    .use_at("/mw-boom/*", (_req, _env, _ctx, _next) => {
      raise @workers.CfError::from_message("mw exploded")
    })
    .get("/boom", (_req, _env, _ctx) => {
      raise @workers.CfError::from_message("route exploded")
    })
    .get("/mw-boom/x", fn(_req, _env, _ctx) { @http.Response::text("ok") })
    .on_error(fn(_req, _env, _ctx, err) {
      @http.Response::text("err:\{err}", status=500)
    })

  let r_route = app.handle(
    @http.Request::new(
      @http.Method::Get,
      @http.Url::parse("https://api.example.com/boom"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_route.status, 500)
  assert_eq(r_route.body_text(), "err:route exploded")
  assert_eq(r_route.header("x-request-id"), Some("req-42"))
  assert_eq(
    r_route.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let r_mw = app.handle(
    @http.Request::new(
      @http.Method::Get,
      @http.Url::parse("https://api.example.com/mw-boom/x"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_mw.status, 500)
  assert_eq(r_mw.body_text(), "err:mw exploded")
  assert_eq(r_mw.header("x-request-id"), Some("req-42"))
  assert_eq(
    r_mw.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  // Default 500 (no on_error registered) also gets outer middleware & CORS headers.
  let app_default = Router::new()
    .use_cors(cors)
    .use_middleware(async fn(req, env, ctx, next) {
      let resp = next(req, env, ctx)
      resp.with_header("x-request-id", "req-99")
    })
    .get("/boom", (_req, _env, _ctx) => {
      raise @workers.CfError::from_message("secret detail")
    })
  let r_def = app_default.handle(
    @http.Request::new(
      @http.Method::Get,
      @http.Url::parse("https://api.example.com/boom"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_def.status, 500)
  assert_eq(r_def.body_text(), "Internal Server Error")
  assert_eq(r_def.header("x-request-id"), Some("req-99"))
  assert_eq(
    r_def.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  // If on_error itself raises, it must not loop / double-invoke on_error.
  let on_error_calls : Ref[Int32] = Ref(0)
  let app_bad_err = Router::new()
    .get("/boom", (_req, _env, _ctx) => {
      raise @workers.CfError::from_message("first")
    })
    .on_error((_req, _env, _ctx, _err) => {
      on_error_calls.val = on_error_calls.val + 1
      raise @workers.CfError::from_message("second")
    })
  let r_bad = app_bad_err.handle(
    make_request(@http.Method::Get, "/boom"),
    env,
    ctx,
  )
  assert_eq(on_error_calls.val, 1)
  assert_eq(r_bad.status, 500)
  assert_eq(r_bad.body_text(), "Internal Server Error")
}

///|
async test "Router strips body and cancels streams on HEAD for all response paths" {
  let env = @workers.Env::new()
  let ctx = @workers.ExecutionContext::new(1)
  let cors = @http.Cors::new(origins=["https://app.example.com"])
  let origin_headers = @http.Headers::new()
  origin_headers.set("origin", "https://app.example.com")
  let err_stream_cancelled : Ref[Bool] = Ref(false)

  let app = Router::new()
    .use_cors(cors)
    .head("/accidental-body", fn(_req, _env, _ctx) {
      @http.Response::text("oops", status=200, headers={ "x-head": "1" })
    })
    .get("/http-err", fn(_req, _env, _ctx) raise {
      raise @http.HttpError::new(403, message="forbidden body", headers={
        "x-err": "http",
      })
    })
    .post("/post-only", fn(_req, _env, _ctx) { @http.Response::text("created") })
    .get("/boom", (_req, _env, _ctx) => {
      raise @workers.CfError::from_message("boom")
    })
    .not_found(fn(_req, _env, _ctx) {
      @http.Response::json({ "error": "nope" }, status=404)
    })
    .on_error((_req, _env, _ctx, _err) => {
      let s = make_cancellable_stream(fn() { err_stream_cancelled.val = true })
      @http.Response::from_stream_js(s, status=500, headers={
        "content-type": "application/json",
        "x-on-error": "1",
      })
    })

  let r_explicit = app.handle(
    @http.Request::new(
      @http.Method::Head,
      @http.Url::parse("https://api.example.com/accidental-body"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_explicit.status, 200)
  assert_eq(r_explicit.body_text(), "")
  assert_eq(r_explicit.header("x-head"), Some("1"))

  let r_http_err = app.handle(
    @http.Request::new(
      @http.Method::Head,
      @http.Url::parse("https://api.example.com/http-err"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_http_err.status, 403)
  assert_eq(r_http_err.body_text(), "")
  assert_eq(r_http_err.header("x-err"), Some("http"))
  assert_eq(
    r_http_err.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )

  let r_405 = app.handle(
    @http.Request::new(
      @http.Method::Head,
      @http.Url::parse("https://api.example.com/post-only"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_405.status, 405)
  assert_eq(r_405.body_text(), "")
  assert_eq(r_405.header("allow"), Some("POST"))

  let r_nf = app.handle(
    @http.Request::new(
      @http.Method::Head,
      @http.Url::parse("https://api.example.com/missing"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_nf.status, 404)
  assert_eq(r_nf.body_text(), "")
  assert_eq(
    r_nf.header("content-type"),
    Some("application/json; charset=utf-8"),
  )

  let r_err = app.handle(
    @http.Request::new(
      @http.Method::Head,
      @http.Url::parse("https://api.example.com/boom"),
      headers=origin_headers,
    ),
    env,
    ctx,
  )
  assert_eq(r_err.status, 500)
  assert_eq(r_err.body_text(), "")
  assert_eq(r_err.header("x-on-error"), Some("1"))
  assert_eq(r_err.header("content-type"), Some("application/json"))
  assert_eq(
    r_err.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )
  assert_eq(err_stream_cancelled.val, true)
  assert_eq(r_err.is_buffered(), true)
}
