///|
test "html_rendering auto-escapes untrusted text, blocks javascript URLs, and allows raw sanitized HTML" {
  let bookmark : BookmarkView = {
    slug: "intro-moonflare",
    title: "Writing <script>alert(1)</script> Workers",
    site_name: "Acme & Friends",
    source_url: "javascript:alert('xss')",
    author: Some("Ada <Lovelace>"),
    excerpt: "Safe \"quoted\" & escaped",
    word_count: 450,
    starred: true,
    tags: ["moonbit", "<edge>"],
    notes: [
      { id: "n1", quote: "a < b && c > d", comment: Some("Check <b>this</b>"), },
      { id: "n2", quote: "Second quote", comment: None, },
    ],
    sanitized_body_html: "<p>Trusted <em>reader</em> prose.</p>",
  }
  let resp = render_bookmark_page(bookmark)
  assert_eq(resp.status(), 200)
  assert_eq(resp.header("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(resp.header("cache-control"), Some("private, max-age=60"))
  let html = resp.body_text()
  assert_true(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
  assert_true(html.contains("href=\"#\""))
  assert_true(html.contains("By Ada &lt;Lovelace&gt;"))
  assert_true(html.contains("<li>#&lt;edge&gt;</li>"))
  assert_true(html.contains("<p>Trusted <em>reader</em> prose.</p>"))
  assert_true(
    html.contains("<blockquote>a &lt; b &amp;&amp; c &gt; d</blockquote>"),
  )

  let maint = render_static_maintenance_page()
  assert_eq(maint.status(), 503)
  assert_eq(maint.header("retry-after"), Some("120"))
}

///|
test "custom FromJson newtypes validate URLs, titles, and emails with field-level 400 errors" {
  let env = @testing.TestEnv::new()

  let valid_req = @testing.test_json_request(
    "https://app.example.com/validate-bookmark",
    {
      "url": "https://example.com/posts/1",
      "title": "  MoonBit on Workers  ",
      "starred": true,
      "tags": ["moonbit", "edge"],
      "notify_email": "ada@example.com",
    },
    http_method="POST",
  )
  let valid_resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    valid_req,
  )
  assert_eq(valid_resp.status(), 200)
  assert_true(
    valid_resp.body_text().contains("\"title\":\"MoonBit on Workers\""),
  )

  let bad_url_req = @testing.test_json_request(
    "https://app.example.com/validate-bookmark",
    {
      "url": "javascript:alert(1)",
      "title": "Bad URL",
      "starred": false,
      "tags": [],
    },
    http_method="POST",
  )
  let bad_url_resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    bad_url_req,
  )
  assert_eq(bad_url_resp.status(), 400)
  let bad_url_body = bad_url_resp.body_text()
  assert_true(bad_url_body.contains("\"error\":\"validation_failed\""))
  assert_true(bad_url_body.contains("/url"))
  assert_true(bad_url_body.contains("http:// or https://"))

  let bad_email_req = @testing.test_json_request(
    "https://app.example.com/validate-bookmark",
    {
      "url": "https://example.com/posts/2",
      "title": "Bad Email",
      "starred": false,
      "tags": [],
      "notify_email": "not-an-email",
    },
    http_method="POST",
  )
  let bad_email_resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    bad_email_req,
  )
  assert_eq(bad_email_resp.status(), 400)
  assert_true(bad_email_resp.body_text().contains("/notify_email"))
}

///|
test "SqlQuery <+ dynamic filters, empty write_in, and quote-interpolation guard" {
  let q = build_bookmark_search_query(
    status="inbox",
    query_text="workers",
    starred_only=true,
    limit=10,
  )
  q.validate()
  assert_true(q.sql().contains("AND status = ?"))
  assert_true(q.sql().contains("AND starred = ?"))
  assert_true(q.sql().contains("LIKE ?"))
  assert_eq(q.params().length(), 5)

  // Empty write_in emits SELECT NULL WHERE 0 (never invalid SQLite `IN ()`)
  let empty_ids : Array[String] = []
  let in_q = @cf.SqlQuery::new()
  in_q <+ "SELECT id FROM bookmarks WHERE id IN (\{q => q.write_in(empty_ids)})"
  in_q.validate()
  assert_true(in_q.sql().contains("IN (SELECT NULL WHERE 0)"))
  assert_eq(in_q.params().length(), 0)

  // Interpolating inside SQL single quotes is caught by SqlQuery::validate()
  let bad_q = @cf.SqlQuery::new()
  let term = "moonbit"
  // moonflare-lint-ignore sql-quote-interpolation -- intentionally testing runtime guard
  bad_q <+ "SELECT id FROM bookmarks WHERE title LIKE '%\{term}%'"
  let caught = try {
    bad_q.validate()
    false
  } catch {
    CfError(msg, ..) => msg.contains("single quotes")
  }
  assert_true(caught)
}

///|
test "router health route and CORS preflight run in TestEnv" {
  let env = @testing.TestEnv::new()
  let req = @testing.test_request("https://app.example.com/health")
  let resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    req,
  )
  assert_eq(resp.status(), 200)
  assert_true(resp.body_text().contains("\"ok\":true"))

  let preflight = @testing.test_request(
    "https://app.example.com/api/v1/me",
    http_method="OPTIONS",
    headers={
      "origin": "https://app.example.com",
      "access-control-request-method": "GET",
    },
  )
  let preflight_resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    preflight,
  )
  assert_eq(preflight_resp.status(), 204)
  assert_eq(
    preflight_resp.header("access-control-allow-origin"),
    Some("https://app.example.com"),
  )
}

///|
test "router rejects unauthenticated /api/v1/me requests with 401" {
  let env = @testing.TestEnv::new()
  let req = @testing.test_request("https://app.example.com/api/v1/me")
  let resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    req,
  )
  assert_eq(resp.status(), 401)
  assert_eq(resp.header("cache-control"), Some("private, no-store"))
}

///|
test "inspect_raw_cf_headers uses native Headers::for_each and Unknown enum fallback" {
  let h = @cf.Headers::from({ "x-app-version": "2", "accept": "text/html" })
  let (names, label) = inspect_raw_cf_headers(h, Unknown("cbor"))
  assert_true(names.contains("x-app-version"))
  assert_true(names.contains("accept"))
  assert_eq(label, "unknown:cbor")
}
