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
  assert_eq("\{Method::Get}", "GET")
  assert_eq("\{Method::Other("PURGE")}", "PURGE")
  assert_eq(Show::to_string(Method::Post), "POST")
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
  let json = ToJson::to_json(headers)
  let roundtrip : Headers = @json.from_json(json)
  assert_eq(roundtrip.get("x-tag"), Some("c"))
}

///|
test "Headers JSON roundtrip" {
  let headers = Headers::new()
  headers.set("content-type", "application/json")
  headers.append("set-cookie", "a=1")
  headers.append("set-cookie", "b=2")
  let restored : Headers = @json.from_json(ToJson::to_json(headers))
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
test "Url::try_parse validates valid and malformed URLs" {
  match Url::try_parse("https://example.com:8443/api/items?page=2#top") {
    Some(u) => {
      assert_eq(u.scheme, "https")
      assert_eq(u.host, "example.com:8443")
      assert_eq(u.pathname, "/api/items")
      assert_eq(u.query_int("page", 0), 2)
    }
    None => fail("expected valid URL")
  }
  match Url::try_parse("/relative/path?ok=1") {
    Some(u) => {
      assert_eq(u.scheme, "")
      assert_eq(u.host, "")
      assert_eq(u.pathname, "/relative/path")
      assert_eq(u.query_get("ok"), Some("1"))
    }
    None => fail("expected valid relative URL")
  }
  match Url::try_parse("http://[::1]:8080/ping") {
    Some(u) => {
      assert_eq(u.scheme, "http")
      assert_eq(u.host, "[::1]:8080")
      assert_eq(u.pathname, "/ping")
    }
    None => fail("expected valid IPv6 URL")
  }
  for bad in [
    "",
    "   ",
    "not a url",
    "example.com/no-scheme",
    "://missing-scheme",
    "123://bad-scheme",
    "http://",
    "https:///no-host",
    "http://host:notaport/",
    "http://host:99999/",
    "http://[::1/bad",
    "//protocol-relative.example/path",
    "https://example.com/\r\ninjected",
    "http://exa mple.com/",
  ] {
    assert_true(Url::try_parse(bad) is None)
  }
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
          let restored : Headers = @json.from_json(headers_json)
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

///|
#derive(ToJson, FromJson, Eq, Debug)
struct HttpTestPayload {
  name : String
  count : Int32
}

///|
test "parse_cookies handles multiple pairs and whitespace" {
  let cookies = parse_cookies(
    "session=abc123; theme=dark;  empty= ; flag; weird=a=b; language=en-US",
  )
  assert_eq(cookies.get("session"), Some("abc123"))
  assert_eq(cookies.get("theme"), Some("dark"))
  assert_eq(cookies.get("empty"), Some(""))
  assert_eq(cookies.get("flag"), Some(""))
  assert_eq(cookies.get("weird"), Some("a=b"))
  assert_eq(cookies.get("language"), Some("en-US"))
  assert_eq(cookies.get("missing"), None)
  let empty : Map[String, String] = parse_cookies("")
  assert_eq(empty.length(), 0)
}

///|
test "Request::cookies and cookie look up Cookie header" {
  let headers = Headers::new()
  headers.set("Cookie", "a=1; b=two; c=three")
  let req = Request::new(Method::Get, Url::parse("https://example.com/"), headers~)
  let all = req.cookies()
  assert_eq(all.get("a"), Some("1"))
  assert_eq(all.get("b"), Some("two"))
  assert_eq(req.cookie("c"), Some("three"))
  assert_eq(req.cookie("missing"), None)
}

///|
test "SetCookie serializes attributes and Response appends multiple cookies" {
  let cookie = SetCookie::new(
    "session",
    "abc",
    path="/",
    domain="example.com",
    max_age=3600,
    expires="Wed, 21 Oct 2015 07:28:00 GMT",
    http_only=true,
    secure=true,
    same_site="Lax",
  )
  assert_eq(
    cookie.to_header_value(),
    "session=abc; Path=/; Domain=example.com; Max-Age=3600; Expires=Wed, 21 Oct 2015 07:28:00 GMT; HttpOnly; Secure; SameSite=Lax",
  )
  let plain = SetCookie::new("a", "b")
  assert_eq(plain.to_header_value(), "a=b")
  let resp = Response::text("ok")
    .with_cookie(SetCookie::new("a", "1", path="/"))
    .with_cookie(SetCookie::new("b", "2", http_only=true))
  let result = resp.to_event_result()
  let meta = @runtime.parse_json(result.meta)
  match meta {
    @json.Json::Object(obj) =>
      match obj.get("headers") {
        Some(headers_json) => {
          let restored : Headers = @json.from_json(headers_json)
          let values : Array[String] = ["a=1; Path=/", "b=2; HttpOnly"]
          assert_eq(restored.get_all("set-cookie"), values)
        }
        None => assert_true(false)
      }
    _ => assert_true(false)
  }
}

///|
test "CfProperties parses Cloudflare metadata and Request::cf" {
  let cf_json = @runtime.parse_json(
    "{\"colo\":\"SFO\",\"country\":\"US\",\"city\":\"San Francisco\",\"region\":\"California\",\"continent\":\"NA\",\"timezone\":\"America/Los_Angeles\",\"asn\":13335,\"asOrganization\":\"Cloudflare\",\"httpProtocol\":\"HTTP/2\",\"tlsVersion\":\"TLSv1.3\"}",
  )
  let cf = CfProperties::from_json(cf_json)
  assert_eq(cf.colo, Some("SFO"))
  assert_eq(cf.country, Some("US"))
  assert_eq(cf.city, Some("San Francisco"))
  assert_eq(cf.region, Some("California"))
  assert_eq(cf.continent, Some("NA"))
  assert_eq(cf.timezone, Some("America/Los_Angeles"))
  assert_eq(cf.asn, Some(13335))
  assert_eq(cf.as_organization, Some("Cloudflare"))
  assert_eq(cf.http_protocol, Some("HTTP/2"))
  assert_eq(cf.tls_version, Some("TLSv1.3"))
  assert_eq(@runtime.stringify_json(cf.raw), @runtime.stringify_json(cf_json))
  let empty = CfProperties::from_json(@json.Json::null())
  assert_eq(empty.colo, None)
  assert_eq(empty.asn, None)
  let meta = "{\"method\":\"GET\",\"url\":\"https://example.com/\",\"cf\":{\"colo\":\"NRT\",\"asn\":64500,\"country\":\"JP\"}}"
  let payload : @runtime.EventPayload = { meta, body: b"", }
  let req = Request::from_event(payload)
  let req_cf = req.cf()
  assert_eq(req_cf.colo, Some("NRT"))
  assert_eq(req_cf.asn, Some(64500))
  assert_eq(req_cf.country, Some("JP"))
  assert_eq(req_cf.city, None)
}

///|
test "Response::json_value and Request::json_as roundtrip typed JSON" {
  let value : HttpTestPayload = { name: "widget", count: 3, }
  let resp = Response::json_value(value, status=201)
  assert_eq(resp.status, 201)
  assert_eq(
    resp.header("content-type"),
    Some("application/json; charset=utf-8"),
  )
  let parsed = @runtime.parse_json(resp.body_text())
  match parsed {
    @json.Json::Object(obj) => {
      assert_eq(obj.get("name"), Some(@json.Json::string("widget")))
      assert_eq(obj.get("count"), Some(@json.Json::number(3.0)))
    }
    _ => assert_true(false)
  }
  let meta = "{\"method\":\"POST\",\"url\":\"https://example.com/\",\"headers\":[[\"content-type\",\"application/json\"]]}"
  let body = @runtime.encode_utf8("{\"name\":\"widget\",\"count\":3}")
  let payload : @runtime.EventPayload = { meta, body, }
  let req = Request::from_event(payload)
  let decoded : Ref[HttpTestPayload] = { val: { name: "", count: -1 } }
  @runtime.run_async_for_test(async fn() noraise {
    decoded.val = req.json_as() catch { _ => { name: "", count: -1 } }
  })
  assert_eq(decoded.val, value)
}

///|
test "Request::form_data parses urlencoded bodies" {
  let headers = Headers::new()
  headers.set("content-type", "application/x-www-form-urlencoded")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/form"),
    headers~,
    body=@runtime.encode_utf8("name=Alice+Smith&city=New%20York&tags=a&tags=b&empty="),
  )
  let form_ref : Ref[FormData] = { val: { entries: [] } }
  @runtime.run_async_for_test(async fn() noraise {
    form_ref.val = req.form_data() catch { _ => { entries: [] } }
  })
  let form = form_ref.val
  assert_eq(form.get_text("name"), Some("Alice Smith"))
  assert_eq(form.get_text("city"), Some("New York"))
  assert_eq(form.get_text("tags"), Some("a"))
  assert_eq(form.get_text("empty"), Some(""))
  assert_eq(form.get_text("missing"), None)
  let tags = form.get_all("tags")
  assert_eq(tags.length(), 2)
  match tags[1] {
    FormField::Text(text) => assert_eq(text, "b")
    _ => assert_true(false)
  }
  assert_eq(form.entries.length(), 5)
}

///|
test "Request::form_data parses multipart text and file fields" {
  let raw = "--boundary123\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nHello World\r\n--boundary123\r\nContent-Disposition: form-data; name=\"file\"; filename=\"hello.txt\"\r\nContent-Type: text/plain\r\n\r\nfile contents\r\n--boundary123--\r\n"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let form_ref : Ref[FormData] = { val: { entries: [] } }
  @runtime.run_async_for_test(async fn() noraise {
    form_ref.val = req.form_data() catch { _ => { entries: [] } }
  })
  let form = form_ref.val
  assert_eq(form.get_text("title"), Some("Hello World"))
  assert_eq(form.get_text("file"), None)
  match form.get("file") {
    Some(FormField::File(name~, content_type~, data~)) => {
      assert_eq(name, "hello.txt")
      assert_eq(content_type, "text/plain")
      assert_eq(@runtime.decode_utf8_lossy(data), "file contents")
    }
    _ => assert_true(false)
  }
  let quoted_headers = Headers::new()
  quoted_headers.set(
    "content-type",
    "multipart/form-data; boundary=\"boundary123\"",
  )
  let quoted_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers=quoted_headers,
    body=@runtime.encode_utf8(raw),
  )
  let quoted_form_ref : Ref[FormData] = { val: { entries: [] } }
  @runtime.run_async_for_test(async fn() noraise {
    quoted_form_ref.val = quoted_req.form_data() catch { _ => { entries: [] } }
  })
  assert_eq(quoted_form_ref.val.get_text("title"), Some("Hello World"))
}

///|
#cfg(target="wasm-gc")
test "ReadableStream from_bytes read, read_all, and cancel on wasm" {
  let first_out : Ref[Bytes?] = { val: None, }
  let eof_out : Ref[Bool] = { val: false, }
  let all_out : Ref[Bytes] = { val: b"", }
  let after_cancel_eof : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let s1 = ReadableStream::from_bytes(@runtime.encode_utf8("chunk"))
    first_out.val = s1.read() catch { _ => None }
    let second = s1.read() catch { _ => None }
    eof_out.val = match second {
      None => true
      Some(_) => false
    }
    let s2 = ReadableStream::from_bytes(@runtime.encode_utf8("streamed"))
    all_out.val = s2.read_all() catch { _ => b"" }
    let s3 = ReadableStream::from_bytes(@runtime.encode_utf8("cancelled"))
    s3.cancel() catch { _ => () }
    let after = s3.read() catch { _ => None }
    after_cancel_eof.val = match after {
      None => true
      Some(_) => false
    }
  })
  match first_out.val {
    Some(bytes) => assert_eq(@runtime.decode_utf8_lossy(bytes), "chunk")
    None => assert_true(false)
  }
  assert_true(eof_out.val)
  assert_eq(@runtime.decode_utf8_lossy(all_out.val), "streamed")
  assert_true(after_cancel_eof.val)
}

///|
#cfg(target="js")
async test "ReadableStream from_bytes read, read_all, and cancel on js" {
  let s1 = ReadableStream::from_bytes(@runtime.encode_utf8("chunk"))
  let first = s1.read() catch { _ => None }
  match first {
    Some(bytes) => assert_eq(@runtime.decode_utf8_lossy(bytes), "chunk")
    None => assert_true(false)
  }
  let eof = s1.read() catch { _ => None }
  assert_true(eof is None)
  let s2 = ReadableStream::from_bytes(@runtime.encode_utf8("streamed"))
  let all = s2.read_all() catch { _ => b"" }
  assert_eq(@runtime.decode_utf8_lossy(all), "streamed")
  let s3 = ReadableStream::from_bytes(@runtime.encode_utf8("cancelled"))
  s3.cancel() catch { _ => () }
  let after_cancel = s3.read() catch { _ => None }
  assert_true(after_cancel is None)
}

///|
#cfg(target="wasm-gc")
test "stream pair and SseWriter operate via host stream ops on wasm" {
  @runtime.reset_runtime_for_test()
  let next_id : Ref[Int32] = { val: 100, }
  let buffers : Map[Int32, Array[Bytes]] = Map([])
  let closed : Map[Int32, Bool] = Map([])
  let writer_to_reader : Map[Int32, Int32] = Map([])
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      let parsed = @runtime.parse_json(meta) catch {
        _ => @json.Json::null()
      }
      let m = match parsed {
        @json.Json::Object(obj) => obj
        _ => Map([])
      }
      let handle = match m.get("handle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      if op == "stream.create" {
        let r = next_id.val
        let w = next_id.val + 1
        next_id.val = next_id.val + 2
        let arr : Array[Bytes] = []
        buffers.set(r, arr)
        closed.set(r, false)
        writer_to_reader.set(w, r)
        let out : Map[String, @json.Json] = Map([])
        out.set("readableHandle", @json.Json::number(r.to_double()))
        out.set("writerHandle", @json.Json::number(w.to_double()))
        Ok({ meta: @runtime.stringify_json(@json.Json::object(out)), body: b"" })
      } else if op == "stream.write" {
        match writer_to_reader.get(handle) {
          Some(r) =>
            match buffers.get(r) {
              Some(arr) => arr.push(body)
              None => ()
            }
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.close" || op == "stream.abort" {
        match writer_to_reader.get(handle) {
          Some(r) => closed.set(r, true)
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.read_all" {
        let arr = match buffers.get(handle) {
          Some(a) => a
          None => []
        }
        let buf = StringBuilder()
        for chunk in arr {
          buf.write_string(@runtime.decode_utf8_lossy(chunk))
        }
        Ok({
          meta: "{\"ok\":true}",
          body: @runtime.encode_utf8(buf.to_string()),
        })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let all_out : Ref[Bytes] = { val: b"", }
  @runtime.run_async_for_test(async fn() noraise {
    let (stream, writer) = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse = SseWriter::new(writer)
    let _ = sse.send("hello", event="greeting", id="7", retry=5000) catch {
      _ => ()
    }
    let _ = sse.send("line1\nline2") catch { _ => () }
    let _ = sse.comment("ping") catch { _ => () }
    let _ = sse.close() catch { _ => () }
    all_out.val = stream.read_all() catch { _ => b"" }
  })
  assert_eq(
    @runtime.decode_utf8_lossy(all_out.val),
    "event: greeting\nid: 7\nretry: 5000\ndata: hello\n\ndata: line1\ndata: line2\n\n: ping\n\n",
  )
  @runtime.reset_runtime_for_test()
}

///|
#cfg(target="js")
async test "stream pair and SseWriter stream SSE on js" {
  let (stream, writer) = create_stream_pair()
  @runtime.run_async_for_test(async fn() noraise {
    let sse = SseWriter::new(writer)
    let _ = sse.send("hello", event="greeting", id="7", retry=5000) catch {
      _ => ()
    }
    let _ = sse.send("line1\nline2") catch { _ => () }
    let _ = sse.comment("ping") catch { _ => () }
    let _ = sse.close() catch { _ => () }
  })
  let all = stream.read_all() catch { _ => b"" }
  assert_eq(
    @runtime.decode_utf8_lossy(all),
    "event: greeting\nid: 7\nretry: 5000\ndata: hello\n\ndata: line1\ndata: line2\n\n: ping\n\n",
  )
}

///|
#cfg(target="js")
async test "Response::sse sets SSE headers and streams producer output on js" {
  let resp = Response::sse(async fn(sse) {
    sse.send("hello", event="greeting")
    sse.send("world")
  })
  assert_eq(resp.status, 200)
  assert_eq(
    resp.header("content-type"),
    Some("text/event-stream; charset=utf-8"),
  )
  assert_eq(resp.header("cache-control"), Some("no-cache"))
  match resp.stream_body {
    Some(raw) => {
      let stream = ReadableStream::from_js(raw)
      let all = stream.read_all() catch { _ => b"" }
      assert_eq(
        @runtime.decode_utf8_lossy(all),
        "event: greeting\ndata: hello\n\ndata: world\n\n",
      )
    }
    None => assert_true(false)
  }
}

///|
#cfg(target="wasm-gc")
test "Response::sse sets SSE headers and streams producer output on wasm" {
  @runtime.reset_runtime_for_test()
  let next_id : Ref[Int32] = { val: 200, }
  let buffers : Map[Int32, Array[Bytes]] = Map([])
  let writer_to_reader : Map[Int32, Int32] = Map([])
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      let parsed = @runtime.parse_json(meta) catch {
        _ => @json.Json::null()
      }
      let m = match parsed {
        @json.Json::Object(obj) => obj
        _ => Map([])
      }
      let handle = match m.get("handle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      if op == "stream.create" {
        let r = next_id.val
        let w = next_id.val + 1
        next_id.val = next_id.val + 2
        let arr : Array[Bytes] = []
        buffers.set(r, arr)
        writer_to_reader.set(w, r)
        let out : Map[String, @json.Json] = Map([])
        out.set("readableHandle", @json.Json::number(r.to_double()))
        out.set("writerHandle", @json.Json::number(w.to_double()))
        Ok({ meta: @runtime.stringify_json(@json.Json::object(out)), body: b"" })
      } else if op == "stream.write" {
        match writer_to_reader.get(handle) {
          Some(r) =>
            match buffers.get(r) {
              Some(arr) => arr.push(body)
              None => ()
            }
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.close" || op == "stream.abort" {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.read_all" {
        let arr = match buffers.get(handle) {
          Some(a) => a
          None => []
        }
        let buf = StringBuilder()
        for chunk in arr {
          buf.write_string(@runtime.decode_utf8_lossy(chunk))
        }
        Ok({
          meta: "{\"ok\":true}",
          body: @runtime.encode_utf8(buf.to_string()),
        })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let resp_out : Ref[(Int32, String?, String?)] = { val: (0, None, None) }
  let stream_out : Ref[Bytes] = { val: b"", }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = Response::sse(async fn(sse) {
      sse.send("hello", event="greeting")
      sse.send("world")
    }) catch {
      _ => Response::error("sse failed")
    }
    resp_out.val = (
      resp.status,
      resp.header("content-type"),
      resp.header("cache-control"),
    )
    let stream = ReadableStream::from_handle(resp.stream_handle())
    stream_out.val = stream.read_all() catch { _ => b"" }
  })
  let (status, content_type, cache_control) = resp_out.val
  assert_eq(status, 200)
  assert_eq(content_type, Some("text/event-stream; charset=utf-8"))
  assert_eq(cache_control, Some("no-cache"))
  assert_eq(
    @runtime.decode_utf8_lossy(stream_out.val),
    "event: greeting\ndata: hello\n\ndata: world\n\n",
  )
  @runtime.reset_runtime_for_test()
}

///|
#cfg(target="wasm-gc")
test "Request::body_stream and bytes drain bodyStreamHandle on wasm" {
  @runtime.reset_runtime_for_test()
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      let parsed = @runtime.parse_json(meta) catch {
        _ => @json.Json::null()
      }
      let handle = match parsed {
        @json.Json::Object(obj) =>
          match obj.get("handle") {
            Some(@json.Json::Number(n, ..)) => n.to_int()
            _ => 0
          }
        _ => 0
      }
      if op == "stream.read_all" && handle == 77 {
        Ok({ meta: "{\"ok\":true}", body: @runtime.encode_utf8("drained") })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let meta = "{\"method\":\"POST\",\"url\":\"https://example.com/body\",\"bodyStreamHandle\":77}"
  let payload : @runtime.EventPayload = { meta, body: b"", }
  let req = Request::from_event(payload)
  let drained_ref : Ref[Bytes] = { val: b"", }
  @runtime.run_async_for_test(async fn() noraise {
    drained_ref.val = req.bytes() catch { _ => b"" }
  })
  assert_eq(@runtime.decode_utf8_lossy(drained_ref.val), "drained")
  assert_eq(@runtime.decode_utf8_lossy(req.body), "drained")
  let stream_meta = "{\"method\":\"POST\",\"url\":\"https://example.com/body\",\"bodyStreamHandle\":88}"
  let payload2 : @runtime.EventPayload = { meta: stream_meta, body: b"", }
  let req2 = Request::from_event(payload2)
  match req2.body_stream() {
    Some(s) => assert_eq(s.handle_id(), 88)
    None => assert_true(false)
  }
  @runtime.reset_runtime_for_test()
}

///|
#cfg(target="wasm-gc")
test "buffered Response::stream preserves bytes on wasm" {
  let bytes = @runtime.encode_utf8("hello buffered")
  let resp = Response::stream(ReadableStream::from_bytes(bytes))
  assert_eq(resp.body_bytes(), bytes)
  let meta = @runtime.parse_json(resp.to_event_result().meta)
  match meta {
    @json.Json::Object(obj) => assert_false(obj.contains("streamHandle"))
    _ => assert_true(false)
  }
}

///|
#cfg(target="js")
async test "buffered Response::stream preserves bytes on js" {
  let bytes = @runtime.encode_utf8("hello buffered")
  let resp = Response::stream(ReadableStream::from_bytes(bytes))
  match resp.stream_js() {
    Some(raw) => {
      let all = ReadableStream::from_js(raw).read_all() catch { _ => b"" }
      assert_eq(all, bytes)
    }
    None => assert_true(false)
  }
}

///|
#cfg(target="js")
async test "SseWriter normalizes CR/LF and rejects injection on js" {
  let (stream, writer) = create_stream_pair()
  @runtime.run_async_for_test(async fn() noraise {
    let sse = SseWriter::new(writer)
    let _ = sse.send("a\r\nb\rc", event="ev\rt", id="id\rx", retry=5) catch {
      _ => ()
    }
    let _ = sse.comment("c1\r\nc2\rc3") catch { _ => () }
    let _ = sse.close() catch { _ => () }
  })
  let all = stream.read_all() catch { _ => b"" }
  assert_eq(
    @runtime.decode_utf8_lossy(all),
    "event: evt\nid: idx\nretry: 5\ndata: a\ndata: b\ndata: c\n\n: c1\n: c2\n: c3\n\n",
  )

  let pair2 = create_stream_pair()
  let sse2 = SseWriter::new(pair2.1)
  let nul_rejected = try {
    sse2.send("x", id="a\u{0}b")
    false
  } catch {
    _ => true
  }
  assert_true(nul_rejected)

  let pair3 = create_stream_pair()
  let sse3 = SseWriter::new(pair3.1)
  let neg_rejected = try {
    sse3.send("x", retry=-1)
    false
  } catch {
    _ => true
  }
  assert_true(neg_rejected)
}

///|
#cfg(target="wasm-gc")
test "SseWriter normalizes CR/LF and rejects injection on wasm" {
  @runtime.reset_runtime_for_test()
  let next_id : Ref[Int32] = { val: 400, }
  let buffers : Map[Int32, Array[Bytes]] = Map([])
  let writer_to_reader : Map[Int32, Int32] = Map([])
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      let parsed = @runtime.parse_json(meta) catch {
        _ => @json.Json::null()
      }
      let m = match parsed {
        @json.Json::Object(obj) => obj
        _ => Map([])
      }
      let handle = match m.get("handle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      if op == "stream.create" {
        let r = next_id.val
        let w = next_id.val + 1
        next_id.val = next_id.val + 2
        let arr : Array[Bytes] = []
        buffers.set(r, arr)
        writer_to_reader.set(w, r)
        let out : Map[String, @json.Json] = Map([])
        out.set("readableHandle", @json.Json::number(r.to_double()))
        out.set("writerHandle", @json.Json::number(w.to_double()))
        Ok({ meta: @runtime.stringify_json(@json.Json::object(out)), body: b"" })
      } else if op == "stream.write" {
        match writer_to_reader.get(handle) {
          Some(r) =>
            match buffers.get(r) {
              Some(arr) => arr.push(body)
              None => ()
            }
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.close" || op == "stream.abort" {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.read_all" {
        let arr = match buffers.get(handle) {
          Some(a) => a
          None => []
        }
        let buf = StringBuilder()
        for chunk in arr {
          buf.write_string(@runtime.decode_utf8_lossy(chunk))
        }
        Ok({
          meta: "{\"ok\":true}",
          body: @runtime.encode_utf8(buf.to_string()),
        })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let all_out : Ref[Bytes] = { val: b"", }
  let nul_rejected : Ref[Bool] = { val: false, }
  let neg_rejected : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let (stream, writer) = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse = SseWriter::new(writer)
    let _ = sse.send("a\r\nb\rc", event="ev\rt", id="id\rx", retry=5) catch {
      _ => ()
    }
    let _ = sse.close() catch { _ => () }
    all_out.val = stream.read_all() catch { _ => b"" }

    let pair2 = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse2 = SseWriter::new(pair2.1)
    nul_rejected.val = try {
      sse2.send("x", id="a\u{0}b")
      false
    } catch {
      _ => true
    }
    let pair3 = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse3 = SseWriter::new(pair3.1)
    neg_rejected.val = try {
      sse3.send("x", retry=-1)
      false
    } catch {
      _ => true
    }
  })
  assert_eq(
    @runtime.decode_utf8_lossy(all_out.val),
    "event: evt\nid: idx\nretry: 5\ndata: a\ndata: b\ndata: c\n\n",
  )
  assert_true(nul_rejected.val)
  assert_true(neg_rejected.val)
  @runtime.reset_runtime_for_test()
}

///|
test "parse_cookies first-wins and unquotes values" {
  let cookies = parse_cookies("a=1; a=2; b=\"hello world\"; b=again")
  assert_eq(cookies.get("a"), Some("1"))
  assert_eq(cookies.get("b"), Some("hello world"))
}

///|
test "SetCookie sanitizes injection and validates SameSite" {
  let injected = SetCookie::new("session", "abc; Path=/evil; HttpOnly")
  assert_eq(injected.to_header_value(), "session=abcPath=/evilHttpOnly")
  let bad_name = SetCookie::new("na;me", "v")
  assert_eq(bad_name.to_header_value(), "name=v")
  let bad_same_site = SetCookie::new("a", "b", same_site="Invalid")
  assert_eq(bad_same_site.to_header_value(), "a=b")
  let crlf = SetCookie::new("a", "b\r\nSet-Cookie: hacked=1")
  assert_false(crlf.to_header_value().contains("\r"))
  assert_false(crlf.to_header_value().contains("\n"))
}

///|
test "SetCookie::to_header_value_checked rejects invalid input" {
  let bad_name = try {
    let _ = SetCookie::new("bad name", "v").to_header_value_checked()
    false
  } catch {
    _ => true
  }
  assert_true(bad_name)
  let bad_value = try {
    let _ = SetCookie::new("a", "b;c").to_header_value_checked()
    false
  } catch {
    _ => true
  }
  assert_true(bad_value)
  let bad_ss = try {
    let _ = SetCookie::new("a", "b", same_site="nope").to_header_value_checked()
    false
  } catch {
    _ => true
  }
  assert_true(bad_ss)
}

///|
test "Response::headers_all returns all matching header values" {
  let resp = Response::text("ok")
    .with_appended_header("set-cookie", "a=1")
    .with_appended_header("set-cookie", "b=2")
  let values : Array[String] = ["a=1", "b=2"]
  assert_eq(resp.headers_all("set-cookie"), values)
  assert_eq(resp.headers_all("SET-COOKIE"), values)
  assert_eq(resp.headers_all("missing").length(), 0)
}

///|
test "Request::form_data handles mid-line boundary and quoted filename" {
  let raw = "--boundary123\r\nContent-Disposition: form-data; name=\"field\"\r\n\r\nvalue with --boundary123 inside\r\n--boundary123--\r\n"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let form_ref : Ref[FormData] = { val: { entries: [] } }
  @runtime.run_async_for_test(async fn() noraise {
    form_ref.val = req.form_data() catch { _ => { entries: [] } }
  })
  assert_eq(
    form_ref.val.get_text("field"),
    Some("value with --boundary123 inside"),
  )

  let raw2 = "--boundary123\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a;b.txt\"\r\nContent-Type: text/plain\r\n\r\nfiledata\r\n--boundary123--\r\n"
  let headers2 = Headers::new()
  headers2.set("content-type", "multipart/form-data; boundary=boundary123")
  let req2 = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers=headers2,
    body=@runtime.encode_utf8(raw2),
  )
  let form2_ref : Ref[FormData] = { val: { entries: [] } }
  @runtime.run_async_for_test(async fn() noraise {
    form2_ref.val = req2.form_data() catch { _ => { entries: [] } }
  })
  match form2_ref.val.get("file") {
    Some(FormField::File(name~, content_type~, data~)) => {
      assert_eq(name, "a;b.txt")
      assert_eq(content_type, "text/plain")
      assert_eq(@runtime.decode_utf8_lossy(data), "filedata")
    }
    _ => assert_true(false)
  }
}

///|
test "Request::form_data rejects multipart missing closing boundary" {
  let raw = "--boundary123\r\nContent-Disposition: form-data; name=\"field\"\r\n\r\ncontent"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let failed : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    failed.val = try {
      let _ = req.form_data()
      false
    } catch {
      _ => true
    }
  })
  assert_true(failed.val)
}

///|
test "Request body_stream then bytes raises Body already used" {
  let streamed : Ref[Bool] = { val: false, }
  let failed : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let req = Request::new(
      Method::Post,
      Url::parse("https://example.com/"),
      body=@runtime.encode_utf8("payload"),
    )
    let stream_opt = req.body_stream() catch { _ => None }
    match stream_opt {
      Some(_) => streamed.val = true
      None => ()
    }
    failed.val = try {
      let _ = req.bytes()
      false
    } catch {
      _ => true
    }
  })
  assert_true(streamed.val)
  assert_true(failed.val)
}

///|
#cfg(target="js")
async test "Request bytes then body_stream replays buffered body on js" {
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/"),
    body=@runtime.encode_utf8("replay me"),
  )
  let _ = req.bytes() catch { _ => b"" }
  let stream_opt = req.body_stream() catch { _ => None }
  match stream_opt {
    Some(s) =>
      assert_eq(
        @runtime.decode_utf8_lossy(s.read_all() catch { _ => b"" }),
        "replay me",
      )
    None => assert_true(false)
  }
}

///|
#cfg(target="wasm-gc")
test "Request bytes then body_stream replays buffered body on wasm" {
  let replayed : Ref[String] = { val: "", }
  @runtime.run_async_for_test(async fn() noraise {
    let req = Request::new(
      Method::Post,
      Url::parse("https://example.com/"),
      body=@runtime.encode_utf8("replay me"),
    )
    let _ = req.bytes() catch { _ => b"" }
    let stream_opt = req.body_stream() catch { _ => None }
    match stream_opt {
      Some(s) =>
        replayed.val = @runtime.decode_utf8_lossy(s.read_all() catch { _ => b"" })
      None => ()
    }
  })
  assert_eq(replayed.val, "replay me")
}

///|
test "Request text() then bytes() preserves original bytes with malformed UTF-8" {
  let raw_bytes = Bytes::from_array([b'a', b'\xFF', b'b'])
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/"),
    body=raw_bytes,
  )
  let text_ref : Ref[String] = { val: "", }
  let bytes_ref : Ref[Bytes] = { val: b"", }
  @runtime.run_async_for_test(async fn() noraise {
    text_ref.val = req.text() catch { _ => "" }
    bytes_ref.val = req.bytes() catch { _ => b"" }
  })
  assert_true(text_ref.val.contains("\u{FFFD}"))
  assert_eq(bytes_ref.val, raw_bytes)
}

///|
test "Response null-body statuses emit empty bodies" {
  for status in [204, 205, 304] {
    let resp = Response::text("should-not-appear", status=status)
    let er = resp.to_event_result()
    assert_eq(er.body.length(), 0)
  }
}

///|
test "Request::form_data accepts an optional multipart preamble" {
  let raw = "optional preamble\r\n--boundary123\r\nContent-Disposition: form-data; name=\"field\"\r\n\r\nvalue\r\n--boundary123--\r\n"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let form_ref : Ref[FormData] = { val: { entries: [] } }
  @runtime.run_async_for_test(async fn() noraise {
    form_ref.val = req.form_data() catch { _ => { entries: [] } }
  })
  assert_eq(form_ref.val.get_text("field"), Some("value"))
}

///|
test "Request::form_data rejects --boundary--junk closing delimiter" {
  let raw = "--boundary123\r\nContent-Disposition: form-data; name=\"field\"\r\n\r\nvalue\r\n--boundary123--junk\r\n"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let failed : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    failed.val = try {
      let _ = req.form_data()
      false
    } catch {
      _ => true
    }
  })
  assert_true(failed.val)
}

///|
test "Request::form_data rejects a body with no opening boundary" {
  let raw = "no boundary delimiter anywhere in this body"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let failed : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    failed.val = try {
      let _ = req.form_data()
      false
    } catch {
      _ => true
    }
  })
  assert_true(failed.val)
}

///|
test "Request::form_data rejects an oversized Content-Length before reading" {
  let raw = "--boundary123\r\nContent-Disposition: form-data; name=\"field\"\r\n\r\nvalue\r\n--boundary123--\r\n"
  let headers = Headers::new()
  headers.set("content-type", "multipart/form-data; boundary=boundary123")
  headers.set("content-length", "20000000")
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers~,
    body=@runtime.encode_utf8(raw),
  )
  let failed : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    failed.val = try {
      let _ = req.form_data()
      false
    } catch {
      _ => true
    }
  })
  assert_true(failed.val)
}

///|
test "SetCookie checked rejects empty name, non-ASCII value, and comma value" {
  let empty_name = try {
    let _ = SetCookie::new("", "v").to_header_value_checked()
    false
  } catch {
    _ => true
  }
  assert_true(empty_name)
  let non_ascii = try {
    let _ = SetCookie::new("a", "caf\u{00E9}").to_header_value_checked()
    false
  } catch {
    _ => true
  }
  assert_true(non_ascii)
  let comma = try {
    let _ = SetCookie::new("a", "b,c").to_header_value_checked()
    false
  } catch {
    _ => true
  }
  assert_true(comma)
}

///|
test "Url percent_decode is lossy and duplicate query params are first-wins" {
  assert_eq(percent_decode("a%FFb"), "a\u{FFFD}b")
  let url = Url::parse("https://example.com/?a=1&a=2&b=3")
  assert_eq(url.query_get("a"), Some("1"))
  assert_eq(url.query_get("b"), Some("3"))
}

///|
#cfg(target="js")
extern "js" fn js_mock_raw_request(bytes : Bytes) -> @runtime.JsAny =
  #| (bytes) => ({
  #|   method: "POST",
  #|   url: "https://example.com/",
  #|   headers: new Headers(),
  #|   body: null,
  #|   cf: null,
  #|   arrayBuffer: () => Promise.resolve(
  #|     bytes instanceof Uint8Array
  #|       ? bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
  #|       : new ArrayBuffer(0)
  #|   ),
  #| })

///|
#cfg(target="js")
async test "Request from_js preserves raw bytes when text() precedes bytes()" {
  let raw_bytes = Bytes::from_array([b'a', b'\xFF', b'b'])
  let req = Request::from_js(js_mock_raw_request(raw_bytes))
  let text = req.text() catch { _ => "" }
  let bytes = req.bytes() catch { _ => b"" }
  assert_true(text.contains("\u{FFFD}"))
  assert_eq(bytes, raw_bytes)
}
