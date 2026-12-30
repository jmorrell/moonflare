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
    rows_read: 2L,
    rows_written: 0L,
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
    rows_read: 0L,
    rows_written: 0L,
  }
  let none : WsDoTestRow? = empty.one_as() catch { _ => None }
  assert_eq(none is None, true)
}

///|
test "bindings: SqlValue helpers, to_json, and from_json" {
  let v_null = SqlValue::Null
  let v_int = SqlValue::Int(42L)
  let v_real = SqlValue::Real(3.14)
  let v_text = SqlValue::Text("hello")
  let v_blob = SqlValue::Blob(b"\xde\xbe\xef\xff")

  assert_eq(v_null.is_null(), true)
  assert_eq(v_int.is_null(), false)
  assert_eq(v_real.is_null(), false)
  assert_eq(v_text.is_null(), false)
  assert_eq(v_blob.is_null(), false)
  assert_eq(SqlValue::from_int(42), SqlValue::Int(42L))
  assert_eq(SqlValue::from_bool(true), SqlValue::Int(1L))
  assert_eq(SqlValue::from_bool(false), SqlValue::Int(0L))

  assert_eq(v_int.as_int(), Some(42L))
  assert_eq(v_real.as_int(), None)
  assert_eq(v_null.as_int(), None)

  // as_real keeps strict SQLite storage-class separation (Real only)
  assert_eq(v_real.as_real(), Some(3.14))
  assert_eq(v_int.as_real(), None)
  assert_eq(v_null.as_real(), None)

  assert_eq(v_text.as_text(), Some("hello"))
  assert_eq(v_int.as_text(), None)

  assert_eq(v_blob.as_blob(), Some(b"\xde\xbe\xef\xff"))
  assert_eq(v_text.as_blob(), None)

  // to_json
  assert_eq(v_null.to_json(), Json::null())
  assert_eq(v_int.to_json(), Json::number(42.0))
  assert_eq(v_real.to_json(), Json::number(3.14))
  assert_eq(v_text.to_json(), Json::string("hello"))
  assert_eq(
    v_blob.to_json(),
    Json::array([
      Json::number(222.0),
      Json::number(190.0),
      Json::number(239.0),
      Json::number(255.0),
    ]),
  )
  assert_eq(SqlValue::Blob(b"").to_json(), Json::array([]))

  // from_json
  assert_eq(SqlValue::from_json(Json::null()), SqlValue::Null)
  assert_eq(SqlValue::from_json(Json::boolean(true)), SqlValue::Int(1L))
  assert_eq(SqlValue::from_json(Json::boolean(false)), SqlValue::Int(0L))
  assert_eq(SqlValue::from_json(Json::number(42.0)), SqlValue::Int(42L))
  assert_eq(SqlValue::from_json(Json::number(-7.0)), SqlValue::Int(-7L))
  assert_eq(SqlValue::from_json(Json::number(3.14)), SqlValue::Real(3.14))
  assert_eq(SqlValue::from_json(Json::number(1.0e20)), SqlValue::Real(1.0e20))
  assert_eq(SqlValue::from_json(Json::string("hi")), SqlValue::Text("hi"))
  assert_eq(
    SqlValue::from_json({ "k": 1 }),
    SqlValue::Text("{\"k\":1}"),
  )
  assert_eq(
    SqlValue::from_json(Json::number(9223372036854775807.0, repr="9223372036854775807")),
    SqlValue::Int(9223372036854775807L),
  )
  assert_eq(
    SqlValue::from_json(Json::number(-9223372036854775808.0, repr="-9223372036854775808")),
    SqlValue::Int(-9223372036854775808L),
  )
}

///|
test "bindings: SqlStorageRawResult one, to_array, rows_json, and duplicate columns" {
  let rows : Array[Array[SqlValue]] = [
    [SqlValue::Text("Ann"), SqlValue::Text("Waltz House")],
    [SqlValue::Text("Bob"), SqlValue::Null],
  ]
  let result : SqlStorageRawResult = {
    rows,
    column_names: ["name", "name"],
    rows_read: 5_000_000_000L,
    rows_written: 0L,
  }
  assert_eq(result.column_names, ["name", "name"])
  assert_eq(result.rows_read, 5_000_000_000L)
  assert_eq(result.rows_written, 0L)
  let arr = result.to_array()
  assert_eq(arr.length(), 2)
  assert_eq(arr[0], [SqlValue::Text("Ann"), SqlValue::Text("Waltz House")])
  assert_eq(arr[1], [SqlValue::Text("Bob"), SqlValue::Null])
  assert_eq(
    result.one(),
    Some([SqlValue::Text("Ann"), SqlValue::Text("Waltz House")]),
  )
  assert_eq(result.rows_json(), [
    [Json::string("Ann"), Json::string("Waltz House")],
    [Json::string("Bob"), Json::null()],
  ])
  let empty : SqlStorageRawResult = {
    rows: [],
    column_names: ["name", "name"],
    rows_read: 0L,
    rows_written: 1L,
  }
  assert_eq(empty.one(), None)
  assert_eq(empty.to_array().length(), 0)
  assert_eq(empty.rows_json().length(), 0)
  assert_eq(empty.rows_written, 1L)
}

///|
test "bindings: SqlStorageResult holds Int64 row counts" {
  let big : SqlStorageResult = {
    rows: [],
    column_names: ["id"],
    rows_read: 5_000_000_000L,
    rows_written: 3_000_000_000L,
  }
  assert_eq(big.rows_read, 5_000_000_000L)
  assert_eq(big.rows_written, 3_000_000_000L)
}

///|
test "bindings: StructuredValue variants and from_json" {
  let j : Json = {
    "n": null,
    "b": true,
    "f": false,
    "x": 3.5,
    "s": "ok",
    "arr": [1, "two"],
  }
  let sv = StructuredValue::from_json(j)
  assert_eq(
    sv,
    StructuredValue::Object({
      "n": StructuredValue::Null,
      "b": StructuredValue::Bool(true),
      "f": StructuredValue::Bool(false),
      "x": StructuredValue::Number(3.5),
      "s": StructuredValue::String("ok"),
      "arr": StructuredValue::Array([
        StructuredValue::Number(1.0),
        StructuredValue::String("two"),
      ]),
    }),
  )
  let rich = StructuredValue::Map([
    (
      StructuredValue::BigInt(9007199254740993N),
      StructuredValue::Bytes(b"\x00\xff"),
    ),
    (
      StructuredValue::BigInt(1234567890123456789012345678901234567890N),
      StructuredValue::BigInt(-999999999999999999999999999999999999N),
    ),
    (
      StructuredValue::Date(1735689600000L),
      StructuredValue::Set([StructuredValue::String("a")]),
    ),
  ])
  assert_eq(rich, rich)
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
