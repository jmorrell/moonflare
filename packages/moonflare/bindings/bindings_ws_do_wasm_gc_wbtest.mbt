///|
test "bindings: from_http preserves streaming handle on wasm" {
  let resp = @http.Response::stream(@http.ReadableStream::from_handle(77))
  let do_resp = DurableObjectResponse::from_http(resp)
  assert_eq(do_resp.stream_handle, 77)
}

///|
priv struct CloseAckTestDo {}

///|
impl DurableObject for CloseAckTestDo with init(_ctx, _env) {
  CloseAckTestDo::{}
}

///|
test "bindings: default web_socket_close acknowledges close codes" {
  @transport.reset_for_test()
  let closes : Ref[Array[String]] = { val: [] }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      if op == "ws.close" {
        closes.val.push(meta)
      }
      Ok({ meta: "{\"ok\":true}", body: b"" })
    }),
  )
  let ws = WebSocket::from_handle(42)
  @transport.run_async(async fn() noraise {
    let inst = CloseAckTestDo::{}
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
  @transport.reset_for_test()
}
