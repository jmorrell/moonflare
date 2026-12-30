///|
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
extern "js" fn js_make_mock_sql_state() -> @runtime.JsAny =
  #| () => {
  #|   const calls = [];
  #|   return {
  #|     id: { toString: () => "sql-do-1", name: "sql-room" },
  #|     calls,
  #|     storage: {
  #|       sql: {
  #|         exec(query, ...params) {
  #|           calls.push({
  #|             query,
  #|             params: params.map((p) => {
  #|               if (p === null) return { kind: "null" };
  #|               if (p instanceof Uint8Array) return { kind: "u8", bytes: Array.from(p) };
  #|               return { kind: typeof p, val: p };
  #|             }),
  #|           });
  #|           if (query.includes("FAIL")) {
  #|             throw new Error("boom sql syntax");
  #|           }
  #|           if (query.includes("TYPES")) {
  #|             const u8 = new Uint8Array([0x00, 0xde, 0xbe, 0xef, 0xff]);
  #|             const ab = new Uint8Array([0xde, 0xbe, 0xef, 0xff]).buffer;
  #|             const backing = new Uint8Array([9, 1, 2, 3, 9]);
  #|             const sub = backing.subarray(1, 4);
  #|             return {
  #|               toArray() {
  #|                 return [{ a: null, b: u8, c: ab }];
  #|               },
  #|               raw() {
  #|                 let done = false;
  #|                 return {
  #|                   [Symbol.iterator]() { return this; },
  #|                   next() {
  #|                     if (done) return { done: true, value: undefined };
  #|                     done = true;
  #|                     return {
  #|                       done: false,
  #|                       value: [
  #|                         null,
  #|                         42,
  #|                         3.14,
  #|                         1e20,
  #|                         9223372036854775807n,
  #|                         -9223372036854775808n,
  #|                         "hello",
  #|                         u8,
  #|                         ab,
  #|                         sub,
  #|                       ],
  #|                     };
  #|                   },
  #|                 };
  #|               },
  #|               columnNames: ["n", "i", "r", "big_r", "max_i", "min_i", "s", "u8", "ab", "sub"],
  #|               rowsRead: 5000000000,
  #|               rowsWritten: 3000000000,
  #|             };
  #|           }
  #|           let drained = false;
  #|           const rawRows = [
  #|             ["Ann", "Waltz House"],
  #|             ["Bob", null],
  #|           ];
  #|           return {
  #|             toArray() {
  #|               drained = true;
  #|               return [{ name: "Waltz House" }, { name: null }];
  #|             },
  #|             raw() {
  #|               // Plain iterable without ES2025 Iterator.prototype.toArray
  #|               let idx = 0;
  #|               return {
  #|                 [Symbol.iterator]() { return this; },
  #|                 next() {
  #|                   if (idx >= rawRows.length) {
  #|                     drained = true;
  #|                     return { done: true, value: undefined };
  #|                   }
  #|                   return { done: false, value: rawRows[idx++] };
  #|                 },
  #|               };
  #|             },
  #|             columnNames: ["name", "name"],
  #|             get rowsRead() {
  #|               return drained ? 2 : 0;
  #|             },
  #|             rowsWritten: 0,
  #|           };
  #|         },
  #|       },
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_make_no_sql_state() -> @runtime.JsAny =
  #| () => ({
  #|   id: { toString: () => "no-sql-do", name: null },
  #|   storage: {},
  #| })

///|
extern "js" fn js_mock_sql_calls_json(state : @runtime.JsAny) -> String =
  #| (state) => JSON.stringify(state.calls)

///|
test "bindings: SqlStorage::exec_raw preserves duplicate columns, SqlValue types, blobs, and Int64 counts on js" {
  let state = js_make_mock_sql_state()
  let ctx = DurableObjectContext::from_js_state("PeopleDo", state)
  let query = "SELECT people.name, studios.name FROM people JOIN studios ON studios.id = people.studio_id WHERE people.id >= ?"
  let res = ctx.storage.sql.exec_raw(query, params=[SqlValue::Int(1L)])
  assert_eq(res.column_names, ["name", "name"])
  assert_eq(res.rows_read, 2L)
  assert_eq(res.rows_written, 0L)
  assert_eq(res.to_array(), [
    [SqlValue::Text("Ann"), SqlValue::Text("Waltz House")],
    [SqlValue::Text("Bob"), SqlValue::Null],
  ])
  assert_eq(
    res.one(),
    Some([SqlValue::Text("Ann"), SqlValue::Text("Waltz House")]),
  )
  assert_eq(res.rows_json(), [
    [Json::string("Ann"), Json::string("Waltz House")],
    [Json::string("Bob"), Json::null()],
  ])

  // Bind all 5 SqlValue param types and verify exact JS types + lossless decoding
  // of Null, Int (safe + BigInt Int64::MAX/MIN), Real (3.14 + 1e20), Text, and
  // Blob (Uint8Array, ArrayBuffer, and non-zero byteOffset subarray).
  let raw_res = ctx.storage.sql.exec_raw(
    "SELECT TYPES",
    params=[
      SqlValue::Null,
      SqlValue::Int(42L),
      SqlValue::Real(3.14),
      SqlValue::Text("hi"),
      SqlValue::Blob(b"\xde\xbe\xef\xff"),
    ],
  )
  assert_eq(raw_res.rows_read, 5_000_000_000L)
  assert_eq(raw_res.rows_written, 3_000_000_000L)
  assert_eq(
    raw_res.one(),
    Some([
      SqlValue::Null,
      SqlValue::Int(42L),
      SqlValue::Real(3.14),
      SqlValue::Real(1.0e20),
      SqlValue::Int(9223372036854775807L),
      SqlValue::Int(-9223372036854775808L),
      SqlValue::Text("hello"),
      SqlValue::Blob(b"\x00\xde\xbe\xef\xff"),
      SqlValue::Blob(b"\xde\xbe\xef\xff"),
      SqlValue::Blob(b"\x01\x02\x03"),
    ]),
  )
  let calls_json = js_mock_sql_calls_json(state)
  assert_eq(calls_json.contains("{\"kind\":\"null\"}"), true)
  assert_eq(calls_json.contains("{\"kind\":\"number\",\"val\":42}"), true)
  assert_eq(calls_json.contains("{\"kind\":\"number\",\"val\":3.14}"), true)
  assert_eq(calls_json.contains("{\"kind\":\"string\",\"val\":\"hi\"}"), true)
  assert_eq(
    calls_json.contains("{\"kind\":\"u8\",\"bytes\":[222,190,239,255]}"),
    true,
  )

  // Error from sqlite exec is surfaced as HostError.
  let err_msg : Ref[String?] = { val: None, }
  let _ = Some(ctx.storage.sql.exec_raw("FAIL")) catch {
    @runtime.HostError(msg) => {
      err_msg.val = Some(msg)
      None
    }
  }
  assert_eq(err_msg.val, Some("boom sql syntax"))

  // Missing SQLite storage raises HostError.
  let no_sql_ctx = DurableObjectContext::from_js_state(
    "PlainDo",
    js_make_no_sql_state(),
  )
  let missing_err : Ref[Bool] = { val: false, }
  let _ = Some(no_sql_ctx.storage.sql.exec_raw("SELECT 1")) catch {
    @runtime.HostError(msg) => {
      missing_err.val = msg.contains("SQLite storage is not enabled")
      None
    }
  }
  assert_eq(missing_err.val, true)
}
