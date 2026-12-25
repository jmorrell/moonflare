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

///|
#derive(Eq, Debug)
struct AuthUser {
  id : Int
  role : String
}

///|
extenum @http.TypedBox += {
  BoxInt(Int)
  BoxStr(String)
  BoxUser(AuthUser)
}

///|
test "http TypedKey and Request locals store distinct typed values" {
  let user_id_key : @http.TypedKey[Int] = @http.TypedKey::new(
    name="user_id",
    box=v => BoxInt(v),
    unbox=b => {
      match b {
        BoxInt(v) => Some(v)
        _ => None
      }
    },
  )
  let trace_key : @http.TypedKey[String] = @http.TypedKey::new(
    box=v => BoxStr(v),
    unbox=b => {
      match b {
        BoxStr(v) => Some(v)
        _ => None
      }
    },
  )
  let tenant_key : @http.TypedKey[String] = @http.TypedKey::new(
    name="tenant",
    box=v => BoxStr(v),
    unbox=b => {
      match b {
        BoxStr(v) => Some(v)
        _ => None
      }
    },
  )
  let user_key : @http.TypedKey[AuthUser] = @http.TypedKey::new(
    name="auth_user",
    box=v => BoxUser(v),
    unbox=b => {
      match b {
        BoxUser(v) => Some(v)
        _ => None
      }
    },
  )
  let wrong_unbox_key : @http.TypedKey[Int] = @http.TypedKey::new(
    name="wrong_unbox",
    box=v => BoxStr(v.to_string()),
    unbox=b => {
      match b {
        BoxInt(v) => Some(v)
        _ => None
      }
    },
  )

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
  req.set_local(user_key, { id: 7, role: "admin" })
  req.set_local(wrong_unbox_key, 99)

  assert_eq(req.get_local(user_id_key), Some(42))
  assert_eq(req.get_local(trace_key), Some("trace-1"))
  assert_eq(req.get_local(tenant_key), Some("acme"))
  assert_eq(req.get_local(user_key), Some({ id: 7, role: "admin" }))
  assert_eq(req.get_local(wrong_unbox_key), None)

  // Overwriting and removing affect only the targeted key.
  req.set_local(user_id_key, 100)
  assert_eq(req.get_local(user_id_key), Some(100))
  req.remove_local(trace_key)
  assert_eq(req.get_local(trace_key), None)
  assert_eq(req.get_local(tenant_key), Some("acme"))
}

///|
test "http Request::with_pathname preserves metadata and shares locals" {
  let from_parent : @http.TypedKey[String] = @http.TypedKey::new(
    name="from_parent",
    box=v => BoxStr(v),
    unbox=b => {
      match b {
        BoxStr(v) => Some(v)
        _ => None
      }
    },
  )
  let from_sub : @http.TypedKey[Int] = @http.TypedKey::new(
    name="from_sub",
    box=v => BoxInt(v),
    unbox=b => {
      match b {
        BoxInt(v) => Some(v)
        _ => None
      }
    },
  )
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
