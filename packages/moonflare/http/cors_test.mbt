///|
test "Cors permissive applies wildcard origin" {
  let headers = @http.Headers::new()
  headers.set("origin", "https://app.example.com")
  let req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://api.example.com/items"),
    headers~,
  )
  let resp = @http.Response::text("ok").with_cors(req, @http.Cors::permissive())
  assert_eq(resp.header("access-control-allow-origin"), Some("*"))
  assert_eq(resp.header("access-control-allow-credentials"), None)
  assert_eq(resp.header("vary"), None)
}

///|
test "Cors explicit allowlist sets Vary Origin and rejects unknown origins" {
  let cors = @http.Cors::new(
    origins=["https://app.example.com"],
    exposed_headers=["X-Request-Id"],
    credentials=true,
  )
  let h_ok = @http.Headers::new()
  h_ok.set("origin", "https://app.example.com")
  let req_ok = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://api.example.com/me"),
    headers=h_ok,
  )
  let resp_ok = @http.Response::text("ok")
    .with_header("vary", "Accept-Encoding")
    .with_cors(req_ok, cors)
  assert_eq(
    resp_ok.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )
  assert_eq(resp_ok.header("access-control-allow-credentials"), Some("true"))
  assert_eq(
    resp_ok.header("access-control-expose-headers"),
    Some("X-Request-Id"),
  )
  assert_eq(resp_ok.header("vary"), Some("Accept-Encoding, Origin"))

  let h_bad = @http.Headers::new()
  h_bad.set("origin", "https://evil.example.com")
  let req_bad = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://api.example.com/me"),
    headers=h_bad,
  )
  let resp_bad = @http.Response::text("ok").with_cors(req_bad, cors)
  assert_eq(resp_bad.header("access-control-allow-origin"), None)
}

///|
test "Cors wildcard with credentials fails closed instead of reflecting arbitrary origins" {
  let cors_default = @http.Cors::new(credentials=true)
  let cors_explicit_star = @http.Cors::new(origins=["*"], credentials=true)
  let cors_mixed = @http.Cors::new(
    origins=["*", "https://trusted.example.com"],
    credentials=true,
  )
  let evil_headers = @http.Headers::new()
  evil_headers.set("origin", "https://evil.example.com")
  let evil_req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://api.example.com/me"),
    headers=evil_headers,
  )

  for cors in [cors_default, cors_explicit_star, cors_mixed] {
    let resp = @http.Response::text("ok").with_cors(evil_req, cors)
    assert_eq(resp.header("access-control-allow-origin"), None)
    assert_eq(resp.header("access-control-allow-credentials"), None)
  }

  let trusted_headers = @http.Headers::new()
  trusted_headers.set("origin", "https://trusted.example.com")
  let trusted_req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://api.example.com/me"),
    headers=trusted_headers,
  )
  let ok_resp = @http.Response::text("ok").with_cors(trusted_req, cors_mixed)
  assert_eq(
    ok_resp.header("access-control-allow-origin"),
    Some("https://trusted.example.com"),
  )
  assert_eq(ok_resp.header("access-control-allow-credentials"), Some("true"))
  assert_eq(ok_resp.header("vary"), Some("Origin"))
}

///|
test "Cors preflight handles OPTIONS with requested headers and max_age" {
  let cors = @http.Cors::new(
    origins=["https://app.example.com"],
    methods=["GET", "POST"],
    credentials=true,
    max_age=600,
  )
  let headers = @http.Headers::new()
  headers.set("origin", "https://app.example.com")
  headers.set("access-control-request-method", "POST")
  headers.set("access-control-request-headers", "Authorization, Content-Type")
  let req = @http.Request::new(
    @http.Method::Options,
    @http.Url::parse("https://api.example.com/items"),
    headers~,
  )
  match cors.preflight(req) {
    Some(resp) => {
      assert_eq(resp.status, 204)
      assert_eq(
        resp.header("access-control-allow-origin"),
        Some("https://app.example.com"),
      )
      assert_eq(resp.header("access-control-allow-methods"), Some("GET, POST"))
      assert_eq(
        resp.header("access-control-allow-headers"),
        Some("Authorization, Content-Type"),
      )
      assert_eq(resp.header("access-control-allow-credentials"), Some("true"))
      assert_eq(resp.header("access-control-max-age"), Some("600"))
      assert_eq(
        resp.header("vary"),
        Some("Origin, Access-Control-Request-Headers"),
      )
    }
    None => fail("expected preflight response")
  }
}
