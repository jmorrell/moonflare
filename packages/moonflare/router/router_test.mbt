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
  @runtime.run_async_for_test(async fn() noraise {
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
