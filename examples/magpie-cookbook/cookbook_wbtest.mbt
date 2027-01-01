///|
test "reader_html auto-escapes untrusted text, blocks javascript URLs, and allows raw sanitized HTML" {
  let article : ReaderArticle = {
    slug: "intro-moonflare",
    title: "Writing <script>alert(1)</script> Workers",
    site_name: "Magpie & Friends",
    source_url: "javascript:alert('xss')",
    byline: Some("Ada <Lovelace>"),
    excerpt: "Safe \"quoted\" & escaped",
    word_count: 450,
    starred: true,
    tags: ["moonbit", "<edge>"],
    highlights: [
      { id: "h1", quote: "a < b && c > d", note: Some("Check <b>this</b>"), },
      { id: "h2", quote: "Second quote", note: None, },
    ],
    sanitized_body_html: "<p>Trusted <em>reader</em> prose.</p>",
  }
  let resp = render_article_reader(article)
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
}

///|
test "magpie router health route and CORS preflight run in TestEnv" {
  let env = @testing.TestEnv::new()
  let req = @testing.test_request("https://magpie.app/health")
  let resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    req,
  )
  assert_eq(resp.status(), 200)
  assert_true(resp.body_text().contains("\"ok\":true"))

  let preflight = @testing.test_request(
    "https://magpie.app/api/v1/me",
    http_method="OPTIONS",
    headers=[
      ("origin", "https://magpie.app"),
      ("access-control-request-method", "GET"),
    ],
  )
  let preflight_resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    preflight,
  )
  assert_eq(preflight_resp.status(), 204)
  assert_eq(
    preflight_resp.header("access-control-allow-origin"),
    Some("https://magpie.app"),
  )
}

///|
test "magpie router rejects unauthenticated /api/v1/me requests with 401" {
  let env = @testing.TestEnv::new()
  let req = @testing.test_request("https://magpie.app/api/v1/me")
  let resp = env.dispatch_request(
    async fn(r, raw_env, ctx) { fetch(r, AppEnv::from(raw_env), ctx) },
    req,
  )
  assert_eq(resp.status(), 401)
  assert_eq(resp.header("cache-control"), Some("private, no-store"))
}

///|
test "inspect_raw_cf_headers uses native Headers::for_each and Unknown enum fallback" {
  let h = @cf.Headers::new(
    init=@cf.headers_init_to_js([
      ("x-magpie-version", "2"),
      ("accept", "text/html"),
    ]),
  )
  let (names, label) = inspect_raw_cf_headers(
    h,
    @cf.QueueContentType::Unknown("cbor"),
  )
  assert_true(names.contains("x-magpie-version"))
  assert_true(names.contains("accept"))
  assert_eq(label, "unknown:cbor")
}
