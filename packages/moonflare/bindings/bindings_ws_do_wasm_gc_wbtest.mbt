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
test "bindings: sql base64 round-trips empty, unaligned, and all 0x00..0xFF bytes on wasm-gc" {
  assert_eq(sql_base64_encode(b""), "")
  assert_eq(sql_base64_decode(""), b"")
  assert_eq(sql_base64_encode(b"\x00"), "AA==")
  assert_eq(sql_base64_decode("AA=="), b"\x00")
  assert_eq(sql_base64_encode(b"\x01\x02"), "AQI=")
  assert_eq(sql_base64_decode("AQI="), b"\x01\x02")
  assert_eq(sql_base64_encode(b"\xde\xbe\xef\xff"), "3r7v/w==")
  assert_eq(sql_base64_decode("3r7v/w=="), b"\xde\xbe\xef\xff")

  let all_bytes = FixedArray::make(256, b'\x00')
  for i = 0; i < 256; i = i + 1 {
    all_bytes[i] = i.to_byte()
  }
  let raw = Bytes::from_array(all_bytes[:])
  let encoded = sql_base64_encode(raw)
  assert_eq(sql_base64_decode(encoded), raw)
}

///|
test "bindings: SqlStorage::exec_raw encodes/decodes tagged SqlValue rows, blobs, and Int64 on wasm-gc" {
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
          meta: "{\"rows\":[[{\"$t\":\"s\",\"v\":\"Ann\"},{\"$t\":\"s\",\"v\":\"Waltz House\"},null,{\"$t\":\"i\",\"v\":\"9223372036854775807\"},{\"$t\":\"r\",\"v\":3.14},{\"$t\":\"b\",\"v\":\"3r7v/w==\"}],[{\"$t\":\"s\",\"v\":\"Bob\"},{\"$t\":\"s\",\"v\":\"Foxtrot\"},{\"$t\":\"i\",\"v\":\"-9223372036854775808\"},{\"$t\":\"i\",\"v\":\"42\"},{\"$t\":\"r\",\"v\":-0.5},{\"$t\":\"b\",\"v\":\"\"}]],\"columnNames\":[\"name\",\"name\",\"note\",\"score\",\"ratio\",\"data\"],\"rowsRead\":5000000000,\"rowsWritten\":0}",
          body: b"",
        })
      }
    }),
  )
  let ctx = DurableObjectContext::from_id("PeopleDo", "do-sql-1")
  let query = "SELECT people.name, studios.name, people.note, people.score, people.ratio, people.data FROM people JOIN studios ON studios.id = people.studio_id WHERE people.id >= ?"
  let res = ctx.storage.sql.exec_raw(
    query,
    params=[
      SqlValue::Null,
      SqlValue::Int(9223372036854775807L),
      SqlValue::Real(3.14),
      SqlValue::Text("Ann"),
      SqlValue::Blob(b"\xde\xbe\xef\xff"),
    ],
  )
  assert_eq(seen_ops.val[0], "do.storage.sql.exec_raw")
  assert_eq(seen_metas.val[0].contains("\"doId\":\"do-sql-1\""), true)
  assert_eq(
    seen_metas.val[0].contains("{\"$t\":\"i\",\"v\":\"9223372036854775807\"}"),
    true,
  )
  assert_eq(
    seen_metas.val[0].contains("{\"$t\":\"r\",\"v\":3.14}"),
    true,
  )
  assert_eq(
    seen_metas.val[0].contains("{\"$t\":\"s\",\"v\":\"Ann\"}"),
    true,
  )
  assert_eq(
    seen_metas.val[0].contains("{\"$t\":\"b\",\"v\":\"3r7v/w==\"}"),
    true,
  )
  assert_eq(
    res.column_names,
    ["name", "name", "note", "score", "ratio", "data"],
  )
  assert_eq(res.rows_read, 5_000_000_000L)
  assert_eq(res.rows_written, 0L)
  assert_eq(res.to_array(), [
    [
      SqlValue::Text("Ann"),
      SqlValue::Text("Waltz House"),
      SqlValue::Null,
      SqlValue::Int(9223372036854775807L),
      SqlValue::Real(3.14),
      SqlValue::Blob(b"\xde\xbe\xef\xff"),
    ],
    [
      SqlValue::Text("Bob"),
      SqlValue::Text("Foxtrot"),
      SqlValue::Int(-9223372036854775808L),
      SqlValue::Int(42L),
      SqlValue::Real(-0.5),
      SqlValue::Blob(b""),
    ],
  ])
  assert_eq(
    res.one(),
    Some([
      SqlValue::Text("Ann"),
      SqlValue::Text("Waltz House"),
      SqlValue::Null,
      SqlValue::Int(9223372036854775807L),
      SqlValue::Real(3.14),
      SqlValue::Blob(b"\xde\xbe\xef\xff"),
    ]),
  )
  let json_rows = res.rows_json()
  assert_eq(json_rows.length(), 2)
  assert_eq(json_rows[0][0], Json::string("Ann"))
  assert_eq(json_rows[0][1], Json::string("Waltz House"))
  assert_eq(json_rows[0][2], Json::null())
  assert_eq(
    json_rows[0][5],
    Json::array([
      Json::number(222.0),
      Json::number(190.0),
      Json::number(239.0),
      Json::number(255.0),
    ]),
  )

  let empty = ctx.storage.sql.exec_raw("SELECT EMPTY")
  assert_eq(empty.column_names, ["name", "name"])
  assert_eq(empty.one(), None)
  assert_eq(empty.to_array().length(), 0)
  assert_eq(empty.rows_written, 1L)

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
