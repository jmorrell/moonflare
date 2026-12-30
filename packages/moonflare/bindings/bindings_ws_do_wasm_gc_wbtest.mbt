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
test "bindings: sql wire blob base64 round-trips empty, unaligned, and all 0x00..0xFF bytes on wasm-gc" {
  assert_eq(
    sql_value_to_wire_json(SqlValue::Blob(b"")),
    { "$t": Json::string("b"), "v": Json::string("") },
  )
  assert_eq(
    sql_value_from_wire_json({ "$t": Json::string("b"), "v": Json::string("") }),
    SqlValue::Blob(b""),
  )
  assert_eq(
    sql_value_to_wire_json(SqlValue::Blob(b"\x00")),
    { "$t": Json::string("b"), "v": Json::string("AA==") },
  )
  assert_eq(
    sql_value_from_wire_json({ "$t": Json::string("b"), "v": Json::string("AA==") }),
    SqlValue::Blob(b"\x00"),
  )
  assert_eq(
    sql_value_to_wire_json(SqlValue::Blob(b"\x01\x02")),
    { "$t": Json::string("b"), "v": Json::string("AQI=") },
  )
  assert_eq(
    sql_value_from_wire_json({ "$t": Json::string("b"), "v": Json::string("AQI=") }),
    SqlValue::Blob(b"\x01\x02"),
  )
  assert_eq(
    sql_value_to_wire_json(SqlValue::Blob(b"\xde\xbe\xef\xff")),
    { "$t": Json::string("b"), "v": Json::string("3r7v/w==") },
  )
  assert_eq(
    sql_value_from_wire_json({ "$t": Json::string("b"), "v": Json::string("3r7v/w==") }),
    SqlValue::Blob(b"\xde\xbe\xef\xff"),
  )

  let all_bytes = FixedArray::make(256, b'\x00')
  for i = 0; i < 256; i = i + 1 {
    all_bytes[i] = i.to_byte()
  }
  let raw = Bytes::from_array(all_bytes[:])
  let wire = sql_value_to_wire_json(SqlValue::Blob(raw))
  assert_eq(sql_value_from_wire_json(wire), SqlValue::Blob(raw))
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

///|
test "bindings: StructuredValue light $mf wire codec on wasm-gc" {
  // Normal JSON subtree stays completely raw (zero $mf wrappers).
  let plain = StructuredValue::Object({
    "name": StructuredValue::String("Ann"),
    "score": StructuredValue::Number(9.5),
    "ok": StructuredValue::Bool(true),
    "empty": StructuredValue::Null,
    "arr": StructuredValue::Array([StructuredValue::Number(1.0), StructuredValue::String("x")]),
  })
  let plain_wire = structured_value_to_wire_json(plain)
  let plain_str = @runtime.stringify_json(plain_wire)
  assert_eq(plain_str.contains("$mf"), false)
  assert_eq(structured_value_from_wire_json(plain_wire), plain)

  // Non-JSON types + escaped literal $mf key round-trip losslessly.
  let all_bytes_arr = FixedArray::make(256, b'\x00')
  for i = 0; i < 256; i = i + 1 {
    all_bytes_arr[i] = i.to_byte()
  }
  let all_bytes = Bytes::from_array(all_bytes_arr[:])
  let huge_pos = 1234567890123456789012345678901234567890N
  let huge_neg = -999999999999999999999999999999999999N
  let rich = StructuredValue::Object({
    "big": StructuredValue::BigInt(9007199254740993N),
    "max": StructuredValue::BigInt(9223372036854775807N),
    "min": StructuredValue::BigInt(-9223372036854775808N),
    "huge_pos": StructuredValue::BigInt(huge_pos),
    "huge_neg": StructuredValue::BigInt(huge_neg),
    "bytes": StructuredValue::Bytes(all_bytes),
    "empty_bytes": StructuredValue::Bytes(b""),
    "date": StructuredValue::Date(1735689600123L),
    "pre1970": StructuredValue::Date(-86400000L),
    "inf": StructuredValue::Number(1.0 / 0.0),
    "ninf": StructuredValue::Number(-1.0 / 0.0),
    "map": StructuredValue::Map([
      (StructuredValue::BigInt(1N), StructuredValue::String("one")),
      (StructuredValue::BigInt(huge_pos), StructuredValue::BigInt(huge_neg)),
      (StructuredValue::Date(0L), StructuredValue::Bytes(b"\xde\xad")),
    ]),
    "set": StructuredValue::Set([
      StructuredValue::String("a"),
      StructuredValue::BigInt(9007199254740993N),
      StructuredValue::BigInt(huge_neg),
    ]),
    "escaped": StructuredValue::Object({
      "$mf": StructuredValue::String("bigint"),
      "v": StructuredValue::String("not-a-bigint"),
    }),
  })
  let rich_wire = structured_value_to_wire_json(rich)
  let rich_str = @runtime.stringify_json(rich_wire)
  assert_true(rich_str.contains("\"$mf\":\"bigint\""))
  assert_true(rich_str.contains("\"1234567890123456789012345678901234567890\""))
  assert_true(rich_str.contains("\"-999999999999999999999999999999999999\""))
  assert_true(rich_str.contains("\"$mf\":\"bytes\""))
  assert_true(rich_str.contains("\"$mf\":\"date\""))
  assert_true(rich_str.contains("\"$mf\":\"map\""))
  assert_true(rich_str.contains("\"$mf\":\"set\""))
  assert_true(rich_str.contains("\"$mf\":\"obj\""))
  assert_eq(structured_value_from_wire_json(rich_wire), rich)

  // NaN round-trips via $mf: "num"
  let nan_wire = structured_value_to_wire_json(StructuredValue::Number(0.0 / 0.0))
  match structured_value_from_wire_json(nan_wire) {
    StructuredValue::Number(d) => assert_true(d.is_nan())
    _ => fail("expected NaN")
  }
}

///|
test "bindings: DO storage & SyncKvStorage bytes, structured, null parity, list options, and sql.exec Int64 on wasm-gc" {
  @transport.reset_for_test()
  let seen_ops : Ref[Array[String]] = { val: [] }
  let seen_metas : Ref[Array[String]] = { val: [] }
  let seen_bodies : Ref[Array[Bytes]] = { val: [] }
  let stored_bytes : Ref[Bytes] = { val: b"" }
  let stored_structured_json : Ref[String] = { val: "null" }

  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      seen_ops.val.push(op)
      seen_metas.val.push(meta)
      seen_bodies.val.push(body)
      match op {
        "do.storage.put_bytes" | "do.storage.kv.put_bytes" => {
          stored_bytes.val = body
          Ok({ meta: "{\"ok\":true}", body: b"" })
        }
        "do.storage.get_bytes" | "do.storage.kv.get_bytes" =>
          if meta.contains("\"key\":\"missing\"") {
            Ok({ meta: "{\"found\":false}", body: b"" })
          } else if meta.contains("\"key\":\"wrong\"") {
            Err("expected binary value")
          } else {
            Ok({ meta: "{\"found\":true}", body: stored_bytes.val })
          }
        "do.storage.put_structured" | "do.storage.kv.put_structured" => {
          let parsed = @runtime.parse_json(meta) catch { _ => Json::null() }
          match parsed {
            Object(obj) =>
              match obj.get("value") {
                Some(v) => stored_structured_json.val = @runtime.stringify_json(v)
                None => stored_structured_json.val = "null"
              }
            _ => ()
          }
          Ok({ meta: "{\"ok\":true}", body: b"" })
        }
        "do.storage.get_structured" | "do.storage.kv.get_structured" =>
          if meta.contains("\"key\":\"missing\"") {
            Ok({ meta: "{\"found\":false}", body: b"" })
          } else {
            Ok({
              meta: "{\"found\":true,\"value\":" + stored_structured_json.val + "}",
              body: b"",
            })
          }
        "do.storage.get" =>
          if meta.contains("\"key\":\"is_null\"") {
            Ok({ meta: "{\"found\":true,\"value\":null}", body: b"" })
          } else {
            Ok({ meta: "{\"found\":false}", body: b"" })
          }
        "do.storage.list" | "do.storage.kv.list" =>
          Ok({ meta: "{\"entries\":[[\"b\",2],[\"a\",1]]}", body: b"" })
        "do.storage.sql.exec" =>
          Ok({
            meta: "{\"rows\":[{\"id\":1}],\"columnNames\":[\"id\"],\"rowsRead\":5000000000,\"rowsWritten\":3000000000}",
            body: b"",
          })
        _ => Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )

  let ctx = DurableObjectContext::from_id("BinDo", "do-bin-1")
  let payload = b"\x00\x01\x7f\x80\xfe\xff"

  // SyncKvStorage bytes + structured + list + sql.exec Int64
  ctx.storage.kv.put_bytes("k", payload)
  assert_eq(seen_ops.val[0], "do.storage.kv.put_bytes")
  assert_eq(seen_bodies.val[0], payload)
  // Raw binary channel: meta must NOT contain base64 payload!
  assert_eq(seen_metas.val[0].contains("AA"), false)
  assert_eq(ctx.storage.kv.get_bytes("k"), Some(payload))
  assert_eq(ctx.storage.kv.get_bytes("missing"), None)

  let kv_sv = StructuredValue::Map([
    (
      StructuredValue::BigInt(9007199254740993N),
      StructuredValue::Date(1735689600000L),
    ),
    (
      StructuredValue::BigInt(1234567890123456789012345678901234567890N),
      StructuredValue::BigInt(-999999999999999999999999999999999999N),
    ),
  ])
  ctx.storage.kv.put_structured("sk", kv_sv)
  assert_eq(ctx.storage.kv.get_structured("sk"), Some(kv_sv))
  assert_eq(ctx.storage.kv.get_structured("missing"), None)

  let kv_list = ctx.storage.kv.list(
    prefix="p:",
    start="p:1",
    end="p:9",
    reverse=true,
    limit=5,
  )
  assert_eq(kv_list.length(), 2)
  let kv_list_meta = seen_metas.val[seen_metas.val.length() - 1]
  assert_true(kv_list_meta.contains("\"prefix\":\"p:\""))
  assert_true(kv_list_meta.contains("\"start\":\"p:1\""))
  assert_true(kv_list_meta.contains("\"end\":\"p:9\""))
  assert_true(kv_list_meta.contains("\"reverse\":true"))
  assert_true(kv_list_meta.contains("\"limit\":5"))

  let sql_res = ctx.storage.sql.exec("SELECT 1")
  assert_eq(sql_res.rows_read, 5_000_000_000L)
  assert_eq(sql_res.rows_written, 3_000_000_000L)

  // Async DurableObjectStorage bytes + structured + null parity + list options
  let async_ok : Ref[Bool] = { val: false }
  @transport.run_async(async fn() noraise {
    try {
      assert_eq(ctx.storage.get("is_null"), Some(Json::null()))
      assert_eq(ctx.storage.get("missing"), None)
      ctx.storage.put_bytes("ab", payload)
      assert_eq(ctx.storage.get_bytes("ab"), Some(payload))
      assert_eq(ctx.storage.get_bytes("missing"), None)
      let mismatch_err : Ref[Bool] = { val: false }
      let _ = Some(ctx.storage.get_bytes("wrong")) catch {
        @runtime.HostError(_) => {
          mismatch_err.val = true
          None
        }
      }
      assert_eq(mismatch_err.val, true)
      ctx.storage.put_structured("as", kv_sv)
      assert_eq(ctx.storage.get_structured("as"), Some(kv_sv))
      let _ = ctx.storage.list(
        prefix="x:",
        start_after="x:1",
        end="x:9",
        reverse=true,
        limit=3,
        allow_concurrency=true,
        no_cache=true,
      )
      let list_meta = seen_metas.val[seen_metas.val.length() - 1]
      assert_true(list_meta.contains("\"startAfter\":\"x:1\""))
      assert_true(list_meta.contains("\"end\":\"x:9\""))
      assert_true(list_meta.contains("\"reverse\":true"))
      assert_true(list_meta.contains("\"allowConcurrency\":true"))
      assert_true(list_meta.contains("\"noCache\":true"))
      async_ok.val = true
    } catch {
      _ => ()
    }
  })
  assert_eq(async_ok.val, true)
  @transport.reset_for_test()
}
