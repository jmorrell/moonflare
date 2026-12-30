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

///|
test "bindings: SqlStorage::exec_raw decodes positional rows and duplicate columns on wasm-gc" {
  @transport.reset_for_test()
  let seen_ops : Ref[Array[String]] = { val: [] }
  let seen_metas : Ref[Array[String]] = { val: [] }
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      seen_ops.val.push(op)
      seen_metas.val.push(meta)
      if meta.contains("FAIL") {
        Err("sqlite syntax error")
      } else if meta.contains("EMPTY") {
        Ok({
          meta: "{\"rows\":[],\"columnNames\":[\"name\",\"name\"],\"rowsRead\":0,\"rowsWritten\":1}",
          body: b"",
        })
      } else {
        Ok({
          meta: "{\"rows\":[[\"Ann\",\"Waltz House\",null],[\"Bob\",\"Foxtrot\",42]],\"columnNames\":[\"name\",\"name\",\"score\"],\"rowsRead\":2,\"rowsWritten\":0}",
          body: b"",
        })
      }
    }),
  )
  let ctx = DurableObjectContext::from_id("PeopleDo", "do-sql-1")
  let query = "SELECT people.name, studios.name, people.score FROM people JOIN studios ON studios.id = people.studio_id WHERE people.id >= ?"
  let res = ctx.storage.sql.exec_raw(query, params=[Json::number(1.0)])
  assert_eq(seen_ops.val[0], "do.storage.sql.exec_raw")
  assert_eq(seen_metas.val[0].contains("\"doId\":\"do-sql-1\""), true)
  assert_eq(seen_metas.val[0].contains("\"params\":[1]"), true)
  assert_eq(res.column_names, ["name", "name", "score"])
  assert_eq(res.rows_read, 2)
  assert_eq(res.rows_written, 0)
  assert_eq(res.to_array(), [
    [Json::string("Ann"), Json::string("Waltz House"), Json::null()],
    [Json::string("Bob"), Json::string("Foxtrot"), Json::number(42.0)],
  ])
  assert_eq(
    res.one(),
    Some([Json::string("Ann"), Json::string("Waltz House"), Json::null()]),
  )

  let empty = ctx.storage.sql.exec_raw("SELECT EMPTY")
  assert_eq(empty.column_names, ["name", "name"])
  assert_eq(empty.one(), None)
  assert_eq(empty.to_array().length(), 0)
  assert_eq(empty.rows_written, 1)

  let err_msg : Ref[String?] = { val: None }
  let _ = Some(ctx.storage.sql.exec_raw("FAIL")) catch {
    @runtime.HostError(msg) => {
      err_msg.val = Some(msg)
      None
    }
  }
  assert_eq(err_msg.val, Some("sqlite syntax error"))
  @transport.reset_for_test()
}
