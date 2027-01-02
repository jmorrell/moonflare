///|
test "http Method Show and parse" {
  assert_eq(@http.Method::parse("GET"), @http.Method::Get)
  assert_eq(@http.Method::parse("post"), @http.Method::Post)
  assert_eq(@http.Method::parse("PURGE"), @http.Method::Other("PURGE"))
  assert_eq("\{@http.Method::Get}", "GET")
  let other = @http.Method::Other("PURGE")
  assert_eq("\{other}", "PURGE")
}

///|
test "http Url::try_parse and query helpers" {
  assert_true(@http.Url::try_parse("not a url") is None)
  let url = match
    @http.Url::try_parse("https://example.com/items?page=3&q=hi%20there") {
    Some(u) => u
    None => fail("expected valid URL")
  }
  assert_eq(url.scheme, "https")
  assert_eq(url.host, "example.com")
  assert_eq(url.pathname, "/items")
  assert_eq(url.query_get("q"), Some("hi there"))
  assert_eq(url.query_int("page", 1), 3)
  assert_eq(url.query_int("missing", 9), 9)
}

///|
test "http Headers ToJson/FromJson roundtrip" {
  let h = @http.Headers::new()
  h.set("X-One", "1")
  h.append("Set-Cookie", "a=1")
  h.append("Set-Cookie", "b=2")
  let encoded = @json.ToJson::to_json(h)
  let decoded : @http.Headers = @json.from_json(encoded)
  assert_eq(decoded.get("x-one"), Some("1"))
  assert_eq(decoded.get_all("set-cookie"), ["a=1", "b=2"])
}

///|
test "http Response constructors and cookies" {
  let res = @http.Response::json({ "ok": true }, status=201).with_cookie(
    @http.SetCookie::new("sid", "abc", http_only=true, secure=true),
  )
  assert_eq(res.status, 201)
  assert_eq(res.body_text(), "{\"ok\":true}")
  assert_true(res.header("set-cookie") is Some(_))
}

///|
#derive(Eq, Debug)
struct AuthUser {
  id : Int32
  role : String
}

///|
test "http TypedKey and Request locals store distinct typed values" {
  let user_id_key : @http.TypedKey[Int32] = @http.TypedKey::new("user_id")
  let trace_key : @http.TypedKey[String] = @http.TypedKey::new("unnamed")
  let tenant_key : @http.TypedKey[String] = @http.TypedKey::new("tenant")
  let user_key : @http.TypedKey[AuthUser] = @http.TypedKey::new("auth_user")

  assert_eq(user_id_key.name(), "user_id")
  assert_eq(trace_key.name(), "unnamed")

  let req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://example.com/api/v1/items?limit=10"),
  )
  assert_eq(req.get_local(user_id_key), None)
  assert_eq(req.get_local(trace_key), None)

  req.set_local(user_id_key, 42)
  req.set_local(trace_key, "trace-1")
  req.set_local(tenant_key, "acme")
  req.set_local(user_key, { id: 7, role: "admin", })

  assert_eq(req.get_local(user_id_key), Some(42))
  assert_eq(req.get_local(trace_key), Some("trace-1"))
  assert_eq(req.get_local(tenant_key), Some("acme"))
  assert_eq(req.get_local(user_key), Some({ id: 7, role: "admin", }))

  // Overwriting and removing affect only the targeted key.
  req.set_local(user_id_key, 100)
  assert_eq(req.get_local(user_id_key), Some(100))
  req.remove_local(trace_key)
  assert_eq(req.get_local(trace_key), None)
  assert_eq(req.get_local(tenant_key), Some("acme"))
}

///|
test "http Request::with_pathname preserves metadata and shares locals" {
  let from_parent : @http.TypedKey[String] = @http.TypedKey::new("from_parent")
  let from_sub : @http.TypedKey[Int32] = @http.TypedKey::new("from_sub")
  let headers = @http.Headers::new()
  headers.set("x-req-id", "abc")
  let req = @http.Request::new(
    @http.Method::Post,
    @http.Url::parse("https://api.example.com/api/v1/users/42?expand=true"),
    headers~,
  )
  req.set_local(from_parent, "outer")

  let sub_req = req.with_pathname("/users/42")
  assert_eq(sub_req.http_method, @http.Method::Post)
  assert_eq(sub_req.url.scheme, "https")
  assert_eq(sub_req.url.host, "api.example.com")
  assert_eq(sub_req.url.pathname, "/users/42")
  assert_eq(sub_req.query("expand"), Some("true"))
  assert_eq(sub_req.header("x-req-id"), Some("abc"))
  assert_eq(sub_req.get_local(from_parent), Some("outer"))

  sub_req.set_local(from_sub, 77)
  assert_eq(req.url.pathname, "/api/v1/users/42")
  assert_eq(req.get_local(from_sub), Some(77))
}

///|
test "http ToHeaders works with Headers, Array pairs, and Map" {
  let h = @http.Headers::new()
  h.set("x-from", "headers")
  h.append("set-cookie", "a=1")
  h.append("set-cookie", "b=2")
  let r1 = @http.Response::text("one", headers=h)
  assert_eq(r1.header("x-from"), Some("headers"))
  assert_eq(r1.header("content-type"), Some("text/plain; charset=utf-8"))
  assert_eq(r1.headers_all("set-cookie"), ["a=1", "b=2"])

  let r2 = @http.Response::text("two", status=201, headers=[
    ("x-a", "1"),
    ("x-b", "2"),
  ])
  assert_eq(r2.status(), 201)
  assert_eq(r2.ok(), true)
  assert_eq(r2.header("x-a"), Some("1"))
  assert_eq(r2.header("x-b"), Some("2"))

  let r3 = @http.Response::json({ "ok": true }, headers={
    "x-map": "yes",
    "cache-control": "no-store",
  })
  assert_eq(r3.header("x-map"), Some("yes"))
  assert_eq(r3.header("cache-control"), Some("no-store"))
  assert_eq(r3.header("content-type"), Some("application/json; charset=utf-8"))

  // Explicit content-type header overrides default without duplicating.
  let r4 = @http.Response::text("a,b", headers=[("content-type", "text/csv")])
  assert_eq(r4.headers_all("content-type"), ["text/csv"])
}

///|
test "http Html <+ auto-escapes untrusted values and supports raw, loops, and nested Html" {
  let title = "<script>alert(\"xss\" & '1')</script>"
  let trusted_html = "<em>safe</em>"
  let items = ["one & two", "<b>three</b>"]
  let badge = @http.Html::new()
  badge <+ "<span>\{42} / \{100L} / \{1.5} / \{true}</span>"

  let doc = @http.Html::new()
  doc <+
    $|<!doctype html>
    $|<h1>\{title}</h1>
    $|<div>\{@http.Html::raw(trusted_html)}</div>
    $|<div>\{badge}</div>
    $|<ul>\{h => for item in items { h <+ "<li>\{item}</li>" }}</ul>
  assert_eq(
    doc.to_string(),
    "<!doctype html>\n<h1>&lt;script&gt;alert(&quot;xss&quot; &amp; &#39;1&#39;)&lt;/script&gt;</h1>\n<div><em>safe</em></div>\n<div><span>42 / 100 / 1.5 / true</span></div>\n<ul><li>one &amp; two</li><li>&lt;b&gt;three&lt;/b&gt;</li></ul>",
  )

  let resp1 = doc.to_response(status=201, headers=[("x-view", "ssr")])
  assert_eq(resp1.status(), 201)
  assert_eq(resp1.header("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(resp1.header("x-view"), Some("ssr"))
  assert_eq(resp1.body_text(), doc.to_string())

  let resp2 = @http.Response::html(doc, headers={ "x-doc": "1" })
  assert_eq(resp2.status(), 200)
  assert_eq(resp2.header("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(resp2.header("x-doc"), Some("1"))
  assert_eq(resp2.body_text(), doc.to_string())

  let resp3 = @http.Response::html_raw("<p>trusted</p>", status=202)
  assert_eq(resp3.status(), 202)
  assert_eq(resp3.header("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(resp3.body_text(), "<p>trusted</p>")
}

///|
test "http Html ToHtml for Option, Array, StringView and Html::safe_url" {
  let some_val : String? = Some("<b>yes</b>")
  let none_val : String? = None
  let list : Array[String] = ["a<", "b&"]
  let sv : StringView = "hello <view>"[6:]
  let doc = @http.Html::new()
  doc <+ "<p>\{some_val}\{none_val}</p><p>\{list}</p><p>\{sv}</p>"
  assert_eq(
    doc.to_string(),
    "<p>&lt;b&gt;yes&lt;/b&gt;</p><p>a&lt;b&amp;</p><p>&lt;view&gt;</p>",
  )

  // Safe URLs allowed
  assert_eq(
    @http.Html::safe_url("https://example.com/a?b=1#c"),
    "https://example.com/a?b=1#c",
  )
  assert_eq(@http.Html::safe_url("HTTP://example.com"), "HTTP://example.com")
  assert_eq(
    @http.Html::safe_url("mailto:user@example.com"),
    "mailto:user@example.com",
  )
  assert_eq(@http.Html::safe_url("/docs/intro"), "/docs/intro")
  assert_eq(@http.Html::safe_url("#section-2"), "#section-2")
  assert_eq(@http.Html::safe_url("?page=2"), "?page=2")
  assert_eq(@http.Html::safe_url("relative/path:1"), "relative/path:1")

  // Dangerous / malformed URLs blocked
  for
    bad in [
      "", "   ", "javascript:alert(1)", "  JaVaScRiPt:alert(1)", "java\tscript:alert(1)",
      "java\nscript:alert(1)", "vbscript:msgbox(1)", "data:text/html,<script>", "//evil.example/phish",
      "\\\\evil.example\\share",
    ] {
    assert_eq(@http.Html::safe_url(bad), "#")
  }
}

///|
test "http SameSite bare-enum shorthand, Request::query_int, and Response error/not_found headers" {
  let opt : String? = None
  assert_true(opt is None)
  let c1 = @http.SetCookie::new("s1", "v1", same_site=Strict)
  let c2 = @http.SetCookie::new("s2", "v2", same_site=Lax)
  let c3 = @http.SetCookie::new("s3", "v3", secure=true, same_site=None)
  assert_eq(c1.to_header_value(), "s1=v1; SameSite=Strict")
  assert_eq(c2.to_header_value(), "s2=v2; SameSite=Lax")
  assert_eq(c3.to_header_value(), "s3=v3; Secure; SameSite=None")

  let req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://example.com/?limit=42"),
  )
  assert_eq(req.query_int("limit", 10), 42)
  assert_eq(req.query_int("missing", 10), 10)

  let err = @http.Response::error("boom", status=503, headers={
    "retry-after": "30",
  })
  assert_eq(err.status(), 503)
  assert_eq(err.header("retry-after"), Some("30"))
  let nf = @http.Response::not_found(msg="gone", headers=[("x-nf", "1")])
  assert_eq(nf.status(), 404)
  assert_eq(nf.header("x-nf"), Some("1"))
}

///|
test "http HttpError constructors, default status phrases, headers, from_response, and Show" {
  let cases : Array[(Int32, String)] = [
    (400, "Bad Request"),
    (401, "Unauthorized"),
    (403, "Forbidden"),
    (404, "Not Found"),
    (405, "Method Not Allowed"),
    (409, "Conflict"),
    (422, "Unprocessable Entity"),
    (429, "Too Many Requests"),
    (500, "Internal Server Error"),
    (502, "Bad Gateway"),
    (503, "Service Unavailable"),
    (418, "HTTP 418"),
  ]
  for pair in cases {
    let err = @http.HttpError::new(pair.0)
    assert_eq(err.status(), pair.0)
    assert_eq(err.message(), pair.1)
    assert_eq("\{err}", "HttpError(\{pair.0}: \{pair.1})")
    let resp = err.to_response()
    assert_eq(resp.status(), pair.0)
    assert_eq(resp.body_text(), pair.1)
    assert_eq(resp.header("content-type"), Some("text/plain; charset=utf-8"))
  }

  // Custom message and headers (including repeated Set-Cookie) are preserved.
  let hdrs = @http.Headers::new()
  hdrs.set("www-authenticate", "Bearer realm=\"api\"")
  hdrs.append("set-cookie", "a=1")
  hdrs.append("set-cookie", "b=2")
  let auth_err = @http.HttpError::new(401, message="Token expired", headers=hdrs)
  assert_eq(auth_err.status(), 401)
  assert_eq(auth_err.message(), "Token expired")
  assert_eq("\{auth_err}", "HttpError(401: Token expired)")
  let auth_resp = auth_err.to_response()
  assert_eq(auth_resp.status(), 401)
  assert_eq(auth_resp.body_text(), "Token expired")
  assert_eq(
    auth_resp.header("www-authenticate"),
    Some("Bearer realm=\"api\""),
  )
  assert_eq(auth_resp.headers_all("set-cookie"), ["a=1", "b=2"])

  // Direct constructor with empty message falls back cleanly on to_response and Show.
  let raw_err = @http.HttpError::HttpError(
    status=404,
    message="",
    response=None,
  )
  assert_eq("\{raw_err}", "HttpError(404)")
  let raw_resp = raw_err.to_response()
  assert_eq(raw_resp.status(), 404)
  assert_eq(raw_resp.body_text(), "Not Found")

  // from_response preserves status, headers, and body verbatim.
  let json_resp = @http.Response::json({ "error": "invalid" }, status=422, headers={
    "x-code": "E_INVALID",
  })
  let wrapped = @http.HttpError::from_response(json_resp)
  assert_eq(wrapped.status(), 422)
  assert_eq(wrapped.message(), "")
  assert_eq("\{wrapped}", "HttpError(422)")
  let unwrapped = wrapped.to_response()
  assert_eq(unwrapped.status(), 422)
  assert_eq(unwrapped.header("content-type"), Some("application/json; charset=utf-8"))
  assert_eq(unwrapped.header("x-code"), Some("E_INVALID"))
  assert_eq(unwrapped.body_text(), "{\"error\":\"invalid\"}")
}
