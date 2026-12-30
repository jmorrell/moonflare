///|
#derive(FromJson)
priv struct WsDoTestRow {
  id : Int
  name : String
}

///|
test "bindings: DurableObjectResponse::from_http preserves response fields" {
  let headers = @http.Headers::new()
  headers.set("content-type", "text/plain")
  headers.set("x-custom", "yes")
  let resp = @http.Response::new(
    @runtime.encode_utf8("created"),
    status=201,
    headers~,
  )
  let do_resp = DurableObjectResponse::from_http(resp)
  assert_eq(do_resp.status, 201)
  assert_eq(@runtime.decode_utf8_lossy(do_resp.body), "created")
  let mut found_custom = false
  let mut found_content_type = false
  for pair in do_resp.headers {
    if pair.0 == "x-custom" && pair.1 == "yes" {
      found_custom = true
    }
    if pair.0 == "content-type" && pair.1 == "text/plain" {
      found_content_type = true
    }
  }
  assert_eq(found_custom, true)
  assert_eq(found_content_type, true)
}

///|
test "bindings: DurableObjectResponse::new and websocket accessor" {
  let r = DurableObjectResponse::new(
    @runtime.encode_utf8("hello"),
    status=201,
    headers=[("x-a", "b")],
  )
  assert_eq(r.status, 201)
  assert_eq(@runtime.decode_utf8_lossy(r.body), "hello")
  assert_eq(r.headers.length(), 1)
  match r.websocket() {
    None => ()
    Some(_) => fail("DurableObjectResponse::new must not carry a websocket")
  }
}

///|
test "bindings: from_http never honors spoofed x-moonflare-websocket-handle" {
  let headers = @http.Headers::new()
  headers.set("x-moonflare-websocket-handle", "99999")
  headers.set("content-type", "text/plain")
  let resp = @http.Response::new(
    @runtime.encode_utf8("ok"),
    status=200,
    headers~,
  )
  let do_resp = DurableObjectResponse::from_http(resp)
  assert_eq(do_resp.status, 200)
  match do_resp.websocket() {
    None => ()
    Some(_) =>
      fail("spoofed x-moonflare-websocket-handle must not produce a websocket")
  }
}

///|
test "bindings: SqlStorageResult typed row helpers" {
  let rows : Array[Json] = [
    { "id": 1, "name": "alpha" },
    { "id": 2, "name": "beta" },
  ]
  let result : SqlStorageResult = {
    rows,
    column_names: ["id", "name"],
    rows_read: 2,
    rows_written: 0,
  }
  let parsed : Array[WsDoTestRow] = result.rows_as() catch { _ => [] }
  assert_eq(parsed.length(), 2)
  assert_eq(parsed[0].id, 1)
  assert_eq(parsed[0].name, "alpha")
  assert_eq(parsed[1].id, 2)
  assert_eq(parsed[1].name, "beta")
  let first : WsDoTestRow? = result.one_as() catch { _ => None }
  match first {
    Some(row) => {
      assert_eq(row.id, 1)
      assert_eq(row.name, "alpha")
    }
    None => fail("expected first row")
  }
  let empty : SqlStorageResult = {
    rows: [],
    column_names: [],
    rows_read: 0,
    rows_written: 0,
  }
  let none : WsDoTestRow? = empty.one_as() catch { _ => None }
  assert_eq(none is None, true)
}

///|
test "bindings: SqlStorageRawResult one, to_array, and duplicate columns" {
  let rows : Array[Array[Json]] = [
    [Json::string("Ann"), Json::string("Waltz House")],
    [Json::string("Bob"), Json::null()],
  ]
  let result : SqlStorageRawResult = {
    rows,
    column_names: ["name", "name"],
    rows_read: 2,
    rows_written: 0,
  }
  assert_eq(result.column_names, ["name", "name"])
  assert_eq(result.rows_read, 2)
  assert_eq(result.rows_written, 0)
  let arr = result.to_array()
  assert_eq(arr.length(), 2)
  assert_eq(arr[0], [Json::string("Ann"), Json::string("Waltz House")])
  assert_eq(arr[1], [Json::string("Bob"), Json::null()])
  assert_eq(
    result.one(),
    Some([Json::string("Ann"), Json::string("Waltz House")]),
  )
  let empty : SqlStorageRawResult = {
    rows: [],
    column_names: ["name", "name"],
    rows_read: 0,
    rows_written: 1,
  }
  assert_eq(empty.one(), None)
  assert_eq(empty.to_array().length(), 0)
  assert_eq(empty.rows_written, 1)
}

///|
test "bindings: WebSocketMessage variants carry payloads" {
  let text = WebSocketMessage::Text("hello")
  match text {
    WebSocketMessage::Text(value) => assert_eq(value, "hello")
    _ => fail("expected text message")
  }
  let binary = WebSocketMessage::Binary(b"\x01\x02")
  match binary {
    WebSocketMessage::Binary(value) => assert_eq(value.length(), 2)
    _ => fail("expected binary message")
  }
}
