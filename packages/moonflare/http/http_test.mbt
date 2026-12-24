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
  let url = match @http.Url::try_parse("https://example.com/items?page=3&q=hi%20there") {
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
  let res = @http.Response::json({ "ok": true }, status=201)
    .with_cookie(@http.SetCookie::new("sid", "abc", http_only=true, secure=true))
  assert_eq(res.status, 201)
  assert_eq(res.body_text(), "{\"ok\":true}")
  assert_true(res.header("set-cookie") is Some(_))
}
