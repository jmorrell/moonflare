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
  #|           calls.push({ query, params });
  #|           if (query.includes("FAIL")) {
  #|             throw new Error("boom sql syntax");
  #|           }
  #|           if (query.includes("TYPES")) {
  #|             const u8 = new Uint8Array([1, 2, 3]);
  #|             const ab = new ArrayBuffer(4);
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
  #|                     return { done: false, value: [null, u8, ab] };
  #|                   },
  #|                 };
  #|               },
  #|               columnNames: ["a", "b", "c"],
  #|               rowsRead: 1,
  #|               rowsWritten: 0,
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
test "bindings: SqlStorage::exec_raw preserves duplicate columns and special values on js" {
  let state = js_make_mock_sql_state()
  let ctx = DurableObjectContext::from_js_state("PeopleDo", state)
  let query = "SELECT people.name, studios.name FROM people JOIN studios ON studios.id = people.studio_id WHERE people.id >= ?"
  let res = ctx.storage.sql.exec_raw(query, params=[Json::number(1.0)])
  assert_eq(res.column_names, ["name", "name"])
  assert_eq(res.rows_read, 2)
  assert_eq(res.rows_written, 0)
  assert_eq(res.to_array(), [
    [Json::string("Ann"), Json::string("Waltz House")],
    [Json::string("Bob"), Json::null()],
  ])
  assert_eq(res.one(), Some([Json::string("Ann"), Json::string("Waltz House")]))
  let calls_json = js_mock_sql_calls_json(state)
  assert_eq(calls_json.contains("\"params\":[1]"), true)

  // Verify null, Uint8Array, and ArrayBuffer round-trip identically to exec().
  let obj_res = ctx.storage.sql.exec("SELECT TYPES")
  let raw_res = ctx.storage.sql.exec_raw("SELECT TYPES")
  match (obj_res.one(), raw_res.one()) {
    (Some(Object(obj)), Some(cells)) => {
      assert_eq(cells.length(), 3)
      assert_eq(Some(cells[0]), obj.get("a"))
      assert_eq(Some(cells[1]), obj.get("b"))
      assert_eq(Some(cells[2]), obj.get("c"))
    }
    _ => fail("expected matching TYPES rows")
  }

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
