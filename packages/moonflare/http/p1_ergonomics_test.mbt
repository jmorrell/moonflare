///|
#derive(ToJson, FromJson, Eq, Debug)
struct P1Payload {
  name : String
  count : Int32
  note : String?
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct P1Nested {
  label : String
  tags : Array[@json.Json]
  meta : P1Payload
}

///|
test "p1 HttpError::json and HttpError::json_value" {
  let err = @http.HttpError::json(
    422,
    { "error": "invalid_input", "message": "Name required" },
    headers=[("x-err", "1"), ("set-cookie", "a=1"), ("set-cookie", "b=2")],
  )
  assert_eq(err.status(), 422)
  assert_eq(err.message(), "Name required")
  let resp = err.to_response()
  assert_eq(resp.status(), 422)
  assert_eq(
    resp.header("content-type"),
    Some("application/json; charset=utf-8"),
  )
  assert_eq(resp.header("x-err"), Some("1"))
  assert_eq(resp.headers_all("set-cookie"), ["a=1", "b=2"])
  assert_eq(
    resp.body_text(),
    "{\"error\":\"invalid_input\",\"message\":\"Name required\"}",
  )

  let err_code = @http.HttpError::json(409, { "error": "conflict" })
  assert_eq(err_code.message(), "conflict")

  let err_arr = @http.HttpError::json(400, ["a", "b"])
  assert_eq(err_arr.message(), "Bad Request")
  assert_eq(err_arr.to_response().body_text(), "[\"a\",\"b\"]")

  let typed : P1Payload = { name: "x", count: 2, note: None, }
  let err_val = @http.HttpError::json_value(400, typed, headers={
    "x-typed": "yes",
  })
  assert_eq(err_val.status(), 400)
  assert_eq(err_val.to_response().header("x-typed"), Some("yes"))
  assert_eq(err_val.to_response().body_text(), "{\"name\":\"x\",\"count\":2}")
}

///|
test "p1 decode_json_bytes valid, strip_nulls, invalid_json, and validation_error" {
  let ok_bytes = @cf_sys.encode_utf8("{\"name\":\"alpha\",\"count\":3}")
  let parsed : P1Payload = @http.decode_json_bytes(ok_bytes) catch {
    _ => fail("expected valid decode")
  }
  assert_eq(parsed, { name: "alpha", count: 3, note: None, })

  let nested_bytes = @cf_sys.encode_utf8(
    "{\"label\":\"top\",\"tags\":[\"a\",null,\"b\"],\"meta\":{\"name\":\"m\",\"count\":1,\"note\":null}}",
  )
  let nested : P1Nested = @http.decode_json_bytes(
    nested_bytes,
    strip_nulls=true,
  ) catch {
    _ => fail("expected valid decode with strip_nulls")
  }
  assert_eq(nested.label, "top")
  assert_eq(nested.tags, [
    @json.Json::string("a"),
    @json.Json::null(),
    @json.Json::string("b"),
  ])
  assert_eq(nested.meta, { name: "m", count: 1, note: None, })

  // Without strip_nulls, explicit null on an optional String? field works or fails
  // depending on FromJson; verify invalid JSON raises 400 invalid_json:
  let bad_json_err : @http.HttpError? = try {
    let _ : P1Payload = @http.decode_json_bytes(@cf_sys.encode_utf8("{bad"))
    None
  } catch {
    @http.HttpError::HttpError(..) as e => Some(e)
    _ => None
  }
  match bad_json_err {
    Some(e) => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"invalid_json\""))
    }
    None => fail("expected HttpError 400 invalid_json")
  }

  // Empty bytes -> invalid_json
  let empty_err : @http.HttpError? = try {
    let _ : P1Payload = @http.decode_json_bytes(b"")
    None
  } catch {
    @http.HttpError::HttpError(..) as e => Some(e)
    _ => None
  }
  match empty_err {
    Some(e) => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"invalid_json\""))
    }
    None => fail("expected HttpError 400 invalid_json on empty bytes")
  }

  // Valid JSON but wrong schema -> validation_error
  let schema_err : @http.HttpError? = try {
    let _ : P1Payload = @http.decode_json_bytes(
      @cf_sys.encode_utf8("{\"name\":123}"),
    )
    None
  } catch {
    @http.HttpError::HttpError(..) as e => Some(e)
    _ => None
  }
  match schema_err {
    Some(e) => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"validation_error\""))
    }
    None => fail("expected HttpError 400 validation_error")
  }
}

///|
test "p1 Request::bearer_token" {
  let make = fn(auth : String?) {
    match auth {
      Some(v) =>
        @http.Request::new(
          @http.Method::Get,
          @http.Url::parse("https://example.com/"),
          headers=[("Authorization", v)],
        )
      None =>
        @http.Request::new(
          @http.Method::Get,
          @http.Url::parse("https://example.com/"),
        )
    }
  }
  assert_eq(make(None).bearer_token(), None)
  assert_eq(make(Some("Basic abc")).bearer_token(), None)
  assert_eq(make(Some("Bearer")).bearer_token(), None)
  assert_eq(make(Some("Bearer   ")).bearer_token(), None)
  assert_eq(make(Some("BearerToken")).bearer_token(), None)
  assert_eq(make(Some("Bearer abc")).bearer_token(), Some("abc"))
  assert_eq(make(Some("bearer   xyz.123  ")).bearer_token(), Some("xyz.123"))
  assert_eq(make(Some("BEARER\ttok")).bearer_token(), Some("tok"))
}

///|
test "p1 Request::param_required and require_local" {
  let req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://example.com/users/42"),
  )
  req.set_params(Map([("id", "42"), ("empty", "")]))
  assert_eq(req.param_required("id") catch { _ => "" }, "42")

  let missing_err = Some(req.param_required("missing")) catch {
    e => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"missing_param\""))
      None
    }
  }
  assert_true(missing_err is None)

  let empty_err = Some(req.param_required("empty")) catch {
    e => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"missing_param\""))
      None
    }
  }
  assert_true(empty_err is None)

  let user_key : @http.TypedKey[String] = @http.TypedKey::new("user")
  let unauth = Some(req.require_local(user_key)) catch {
    e => {
      assert_eq(e.status(), 401)
      None
    }
  }
  assert_true(unauth is None)

  let forbid = Some(req.require_local(user_key, status=403)) catch {
    e => {
      assert_eq(e.status(), 403)
      None
    }
  }
  assert_true(forbid is None)

  req.set_local(user_key, "alice")
  assert_eq(req.require_local(user_key) catch { _ => "" }, "alice")
}

///|
test "p1 Request::query_int clamping and query_int64" {
  let req = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse(
      "https://example.com/?low=-5&mid=25&high=500&big=9007199254740993&neg=-9007199254740993&bad=nope",
    ),
  )
  assert_eq(req.query_int("mid", 10), 25)
  assert_eq(req.query_int("low", 10, min=1, max=100), 1)
  assert_eq(req.query_int("high", 10, min=1, max=100), 100)
  assert_eq(req.query_int("mid", 10, min=1, max=100), 25)
  assert_eq(req.query_int("missing", 10, min=1, max=100), 10)
  assert_eq(req.query_int("missing", 0, min=1, max=100), 1)
  assert_eq(req.query_int("missing", 200, max=100), 100)
  assert_eq(req.query_int("bad", 50, min=1, max=100), 50)

  assert_eq(req.query_int64("big", 0L), 9007199254740993L)
  assert_eq(req.query_int64("neg", 0L), -9007199254740993L)
  assert_eq(req.query_int64("bad", 42L), 42L)
  assert_eq(req.query_int64("missing", 99L), 99L)
}

///|
test "p1 Request::with_header and Request::with_query" {
  let key : @http.TypedKey[String] = @http.TypedKey::new("trace")
  let base = @http.Request::new(
    @http.Method::Get,
    @http.Url::parse("https://example.com/search?old=1"),
    headers=[("X-Orig", "yes"), ("X-Replace", "old")],
  )
  base.set_local(key, "t1")

  let h_req = base.with_header("x-replace", "new").with_header("x-added", "2")
  assert_eq(base.header("x-replace"), Some("old"))
  assert_eq(base.header("x-added"), None)
  assert_eq(h_req.header("x-orig"), Some("yes"))
  assert_eq(h_req.header("X-Replace"), Some("new"))
  assert_eq(h_req.header("x-added"), Some("2"))
  assert_eq(h_req.get_local(key), Some("t1"))

  let q_req = h_req.with_query([
    ("q", "hello world"),
    ("tag", "a"),
    ("tag", "b"),
  ])
  assert_eq(base.query("old"), Some("1"))
  assert_eq(q_req.query("old"), None)
  assert_eq(q_req.query("q"), Some("hello world"))
  assert_eq(q_req.query_all("tag"), ["a", "b"])
  assert_eq(q_req.url.pathname, "/search")
  assert_eq(q_req.header("x-added"), Some("2"))

  let cleared = q_req.with_query([])
  assert_eq(cleared.url.search, "")
  assert_eq(cleared.query("q"), None)

  let rel = @http.Request::new(@http.Method::Get, @http.Url::parse("/items")).with_query([
      ("k", "a/b"),
    ],
  )
  assert_eq(rel.url.scheme, "")
  assert_eq(rel.url.host, "")
  assert_eq(rel.url.pathname, "/items")
  assert_eq(rel.query("k"), Some("a/b"))
}

///|
test "p1 SetCookie::clear" {
  let c = @http.SetCookie::clear("session")
  assert_eq(
    c.to_header_value(),
    "session=; Path=/; Max-Age=0; HttpOnly; Secure",
  )

  let c2 = @http.SetCookie::clear(
    "session",
    path="/app",
    domain="example.com",
    secure=false,
    same_site=Lax,
  )
  assert_eq(
    c2.to_header_value(),
    "session=; Path=/app; Domain=example.com; Max-Age=0; HttpOnly; SameSite=Lax",
  )
}

///|
test "p1 percent_encode RFC 3986" {
  assert_eq(@http.percent_encode("AZaz09-._~"), "AZaz09-._~")
  assert_eq(
    @http.percent_encode("hello world!*'()"),
    "hello%20world%21%2A%27%28%29",
  )
  assert_eq(@http.percent_encode("a/b?c=d&e=f+g"), "a%2Fb%3Fc%3Dd%26e%3Df%2Bg")
  assert_eq(@http.percent_encode("café"), "caf%C3%A9")
  assert_eq(@http.percent_encode("🚀"), "%F0%9F%9A%80")
  assert_eq(@http.percent_encode(""), "")
}

///|
test "p1 Html::append and Html::attr_if" {
  let part = @http.Html::new()
  part <+ "<span>\{1 < 2}</span>"
  let doc = @http.Html::new()
  doc <+
    "<input type=\"checkbox\"\{@http.Html::attr_if("checked", true)}\{@http.Html::attr_if("disabled", false)}>"
  doc.append(part)
  assert_eq(
    doc.to_string(),
    "<input type=\"checkbox\" checked><span>true</span>",
  )
  // Appending does not drain `part`
  assert_eq(part.to_string(), "<span>true</span>")
}

///|
test "p1 Response::clone on buffered responses" {
  let empty = @http.Response::new(b"", status=204)
  let empty_copy = empty.clone() catch { _ => fail("expected clone") }
  assert_eq(empty_copy.status(), 204)
  assert_eq(empty_copy.body_bytes(), b"")

  let txt = @http.Response::text("hello", status=201, headers=[("x-a", "1")])
  let txt_copy = txt.clone() catch { _ => fail("expected clone") }
  assert_eq(txt_copy.status(), 201)
  assert_eq(txt_copy.body_text(), "hello")
  assert_eq(txt_copy.header("x-a"), Some("1"))
  let _ = txt_copy.with_header("x-a", "2")
  assert_eq(txt.header("x-a"), Some("1"))

  let bin = @http.Response::bytes(
    b"\x01\x02\x03",
    content_type="application/octet-stream",
  )
  let bin_copy = bin.clone() catch { _ => fail("expected clone") }
  assert_eq(bin_copy.body_bytes(), b"\x01\x02\x03")
  assert_eq(bin_copy.header("content-type"), Some("application/octet-stream"))
}
