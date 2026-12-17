///|
#derive(FromJson)
priv struct WsDoTestRow {
  id : Int32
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
    Json::object(
      Map([("id", Json::number(1.0)), ("name", Json::string("alpha"))]),
    ),
    Json::object(
      Map([("id", Json::number(2.0)), ("name", Json::string("beta"))]),
    ),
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

///|
#cfg(target="js")
test "bindings: from_http preserves streaming body on js" {
  let bytes = @runtime.encode_utf8("streamed-chunk")
  let resp = @http.Response::stream(@http.ReadableStream::from_bytes(bytes))
  let do_resp = DurableObjectResponse::from_http(resp)
  match do_resp.stream_js {
    Some(_) => ()
    None => fail("streaming body must be preserved")
  }
}

///|
#cfg(any(target="wasm", target="wasm-gc"))
test "bindings: from_http preserves streaming handle on wasm" {
  let resp = @http.Response::stream(@http.ReadableStream::from_handle(77))
  let do_resp = DurableObjectResponse::from_http(resp)
  assert_eq(do_resp.stream_handle, 77)
}

///|
#cfg(any(target="wasm", target="wasm-gc"))
priv struct CloseAckTestDo {}

///|
#cfg(any(target="wasm", target="wasm-gc"))
impl DurableObject for CloseAckTestDo with init(_ctx, _env) {
  CloseAckTestDo::{ }
}

///|
#cfg(any(target="wasm", target="wasm-gc"))
test "bindings: default web_socket_close acknowledges close codes" {
  @runtime.reset_runtime_for_test()
  let closes : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      if op == "ws.close" {
        closes.val.push(meta)
      }
      Ok({ meta: "{\"ok\":true}", body: b"", })
    }),
  )
  let ws = WebSocket::from_handle(42)
  @runtime.run_async_for_test(async fn() noraise {
    let inst = CloseAckTestDo::{ }
    let _ = DurableObject::web_socket_close(inst, ws, 1006, "", true) catch {
      _ => ()
    }
    let _ = DurableObject::web_socket_close(inst, ws, 1001, "bye", true) catch {
      _ => ()
    }
  })
  assert_eq(closes.val.length(), 2)
  assert_eq(closes.val[0].contains("\"code\":1000"), true)
  assert_eq(closes.val[1].contains("\"code\":1001"), true)
  assert_eq(closes.val[1].contains("\"reason\":\"bye\""), true)
  @runtime.reset_runtime_for_test()
}
