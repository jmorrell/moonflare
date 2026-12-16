///|
test "Method parse and to_string" {
  assert_eq(Method::parse("get"), Method::Get)
  assert_eq(Method::parse("POST"), Method::Post)
  assert_eq(Method::parse("put"), Method::Put)
  assert_eq(Method::parse("Patch"), Method::Patch)
  assert_eq(Method::parse("DELETE"), Method::Delete)
  assert_eq(Method::parse("head"), Method::Head)
  assert_eq(Method::parse("options"), Method::Options)
  assert_eq(Method::parse("trace"), Method::Other("TRACE"))
  assert_eq(Method::Get.to_string(), "GET")
  assert_eq(Method::Post.to_string(), "POST")
  assert_eq(Method::Put.to_string(), "PUT")
  assert_eq(Method::Patch.to_string(), "PATCH")
  assert_eq(Method::Delete.to_string(), "DELETE")
  assert_eq(Method::Head.to_string(), "HEAD")
  assert_eq(Method::Options.to_string(), "OPTIONS")
  assert_eq(Method::Other("CUSTOM").to_string(), "CUSTOM")
}

///|
test "Headers case-insensitive get/set/append/delete" {
  let headers = Headers::new()
  headers.set("Content-Type", "text/plain")
  assert_true(headers.has("content-type"))
  assert_true(headers.has("CONTENT-TYPE"))
  assert_false(headers.has("x-missing"))
  assert_eq(headers.get("CONTENT-TYPE"), Some("text/plain"))
  assert_eq(headers.get("Content-Type"), Some("text/plain"))
  headers.append("X-Tag", "a")
  headers.append("x-tag", "b")
  assert_eq(headers.get("X-TAG"), Some("a"))
  let all : Array[String] = ["a", "b"]
  assert_eq(headers.get_all("X-Tag"), all)
  headers.set("x-tag", "c")
  let replaced : Array[String] = ["c"]
  assert_eq(headers.get_all("X-TAG"), replaced)
  let entries = headers.entries()
  assert_eq(entries.length(), 2)
  headers.delete("CONTENT-TYPE")
  assert_false(headers.has("content-type"))
  assert_eq(headers.get("content-type"), None)
  let json = headers.to_json()
  let roundtrip = Headers::from_json(json)
  assert_eq(roundtrip.get("x-tag"), Some("c"))
}

///|
test "Headers JSON roundtrip" {
  let headers = Headers::new()
  headers.set("content-type", "application/json")
  headers.append("set-cookie", "a=1")
  headers.append("set-cookie", "b=2")
  let restored = Headers::from_json(headers.to_json())
  let cookies : Array[String] = ["a=1", "b=2"]
  assert_eq(restored.get_all("SET-COOKIE"), cookies)
  assert_eq(restored.get("Content-Type"), Some("application/json"))
}

///|
test "Url parsing, query decoding, and query_int" {
  let url = Url::parse(
    "https://example.com/api/v1/users?name=John%20Doe&tag=a%2Fb&n=42&bad=xx&plus=a+b&empty=&flag",
  )
  assert_eq(url.scheme, "https")
  assert_eq(url.host, "example.com")
  assert_eq(url.pathname, "/api/v1/users")
  assert_true(url.search.has_prefix("?name="))
  assert_eq(url.query_get("name"), Some("John Doe"))
  assert_eq(url.query_get("tag"), Some("a/b"))
  assert_eq(url.query_get("plus"), Some("a b"))
  assert_eq(url.query_get("empty"), Some(""))
  assert_eq(url.query_get("flag"), Some(""))
  assert_eq(url.query_get("missing"), None)
  assert_eq(url.query_int("n", 7), 42)
  assert_eq(url.query_int("bad", 7), 7)
  assert_eq(url.query_int("missing", 9), 9)
}

///|
test "Url parsing edge cases" {
  let root = Url::parse("https://example.com?x=1")
  assert_eq(root.host, "example.com")
  assert_eq(root.pathname, "/")
  assert_eq(root.query_get("x"), Some("1"))
  let no_query = Url::parse("http://localhost:8080/health")
  assert_eq(no_query.scheme, "http")
  assert_eq(no_query.host, "localhost:8080")
  assert_eq(no_query.pathname, "/health")
  assert_eq(no_query.search, "")
  let relative = Url::parse("/only/path?a=b")
  assert_eq(relative.scheme, "")
  assert_eq(relative.host, "")
  assert_eq(relative.pathname, "/only/path")
  assert_eq(relative.query_get("a"), Some("b"))
}

///|
test "Request::from_event parses meta and body" {
  let meta = "{\"method\":\"POST\",\"url\":\"https://api.example.com/users/42?verbose=true&limit=10\",\"headers\":[[\"Content-Type\",\"application/json\"],[\"X-Token\",\"abc\"]]}"
  let body = @runtime.encode_utf8("{\"hello\":\"world\"}")
  let payload : @runtime.EventPayload = { meta, body, }
  let req = Request::from_event(payload)
  assert_eq(req.http_method, Method::Post)
  assert_eq(req.url.host, "api.example.com")
  assert_eq(req.url.pathname, "/users/42")
  assert_eq(req.header("content-type"), Some("application/json"))
  assert_eq(req.header("X-TOKEN"), Some("abc"))
  assert_eq(req.query("verbose"), Some("true"))
  assert_eq(req.query("limit"), Some("10"))
  let text_out : Ref[String] = { val: "", }
  let bytes_len : Ref[Int32] = { val: 0, }
  let json_ok : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    text_out.val = req.text() catch { _ => "" }
    let b = req.bytes() catch { _ => b"" }
    bytes_len.val = b.length()
    let parsed = req.json() catch { _ => @json.Json::null() }
    match parsed {
      @json.Json::Object(obj) =>
        json_ok.val = obj.get("hello") == Some(@json.Json::string("world"))
      _ => json_ok.val = false
    }
  })
  assert_eq(text_out.val, "{\"hello\":\"world\"}")
  assert_eq(bytes_len.val, body.length())
  assert_eq(req.param("id"), None)
  req.set_params(Map([("id", "42")]))
  assert_eq(req.param("id"), Some("42"))
  assert_true(json_ok.val)
}

///|
test "Request::from_event rejects non-object metadata" {
  let bad : @runtime.EventPayload = { meta: "[]", body: b"", }
  let failed = try {
    let _ = Request::from_event(bad)
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "Response constructors and wire serialization" {
  let text = Response::text("hello")
  assert_eq(text.status, 200)
  assert_eq(text.header("content-type"), Some("text/plain; charset=utf-8"))
  assert_eq(text.body_text(), "hello")
  let created = Response::text("created", status=201)
  assert_eq(created.status, 201)
  let html = Response::html("<h1>hi</h1>")
  assert_eq(html.header("content-type"), Some("text/html; charset=utf-8"))
  let json_value = Response::json(
    @json.Json::object(Map([("ok", @json.Json::boolean(true))])),
  )
  assert_eq(
    json_value.header("content-type"),
    Some("application/json; charset=utf-8"),
  )
  assert_eq(json_value.body_text(), "{\"ok\":true}")
  let json_str = Response::json_str("{\"a\":1}", status=202)
  assert_eq(json_str.status, 202)
  assert_eq(
    json_str.header("content-type"),
    Some("application/json; charset=utf-8"),
  )
  assert_eq(json_str.body_text(), "{\"a\":1}")
  let bin = Response::bytes(b"\x01\x02", content_type="image/png")
  assert_eq(bin.header("content-type"), Some("image/png"))
  assert_eq(bin.body_bytes().length(), 2)
  let default_bin = Response::bytes(b"x")
  assert_eq(
    default_bin.header("content-type"),
    Some("application/octet-stream"),
  )
  let redirect = Response::redirect("/next")
  assert_eq(redirect.status, 302)
  assert_eq(redirect.header("location"), Some("/next"))
  let nf = Response::not_found()
  assert_eq(nf.status, 404)
  assert_eq(nf.body_text(), "Not Found")
  let custom_nf = Response::not_found(msg="gone")
  assert_eq(custom_nf.body_text(), "gone")
  let err = Response::error("oops", status=503)
  assert_eq(err.status, 503)
  assert_eq(err.body_text(), "oops")
  let with_header = text.with_header("x-id", "7")
  assert_eq(with_header.header("X-ID"), Some("7"))
  assert_eq(text.header("x-id"), None)
  let event_result = with_header.to_event_result()
  assert_eq(@runtime.decode_utf8_lossy(event_result.body), "hello")
  let meta = @runtime.parse_json(event_result.meta)
  match meta {
    @json.Json::Object(obj) => {
      assert_eq(obj.get("status"), Some(@json.Json::number(200.0)))
      match obj.get("headers") {
        Some(headers_json) => {
          let restored = Headers::from_json(headers_json)
          assert_eq(restored.get("x-id"), Some("7"))
          assert_eq(
            restored.get("content-type"),
            Some("text/plain; charset=utf-8"),
          )
        }
        None => assert_true(false)
      }
    }
    _ => assert_true(false)
  }
}
