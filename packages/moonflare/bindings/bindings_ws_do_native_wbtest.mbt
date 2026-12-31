///|
extern "js" fn js_make_mock_sql_state() -> @cf_sys.JsValue =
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
extern "js" fn js_make_no_sql_state() -> @cf_sys.JsValue =
  #| () => ({
  #|   id: { toString: () => "no-sql-do", name: null },
  #|   storage: {},
  #| })

///|
extern "js" fn js_mock_sql_calls_json(state : @cf_sys.JsValue) -> String =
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
  let raw_res = ctx.storage.sql.exec_raw("SELECT TYPES", params=[
    SqlValue::Null,
    SqlValue::Int(42L),
    SqlValue::Real(3.14),
    SqlValue::Text("hi"),
    SqlValue::Blob(b"\xde\xbe\xef\xff"),
  ])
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

  // Error from sqlite exec is surfaced as CfError.
  let err_msg : Ref[String?] = { val: None, }
  let _ = Some(ctx.storage.sql.exec_raw("FAIL")) catch {
    err => {
      err_msg.val = Some(err.message())
      None
    }
  }
  assert_eq(err_msg.val, Some("boom sql syntax"))

  // Missing SQLite storage raises CfError.
  let no_sql_ctx = DurableObjectContext::from_js_state(
    "PlainDo",
    js_make_no_sql_state(),
  )
  let missing_err : Ref[Bool] = { val: false, }
  let _ = Some(no_sql_ctx.storage.sql.exec_raw("SELECT 1")) catch {
    err => {
      missing_err.val = err.message().contains("SQLite storage is not enabled")
      None
    }
  }
  assert_eq(missing_err.val, true)
}

///|
test "bindings: SqlStorage::exec widens Int64 counts and rejects binary blobs on js" {
  let state = js_make_mock_sql_state()
  let ctx = DurableObjectContext::from_js_state("PeopleDo", state)
  let ok_res = ctx.storage.sql.exec("SELECT name FROM people")
  assert_eq(ok_res.rows_read, 2L)
  assert_eq(ok_res.rows_written, 0L)
  // Row containing Uint8Array / ArrayBuffer must fail loudly and point to exec_raw.
  let blob_err : Ref[String?] = { val: None, }
  let _ = Some(ctx.storage.sql.exec("SELECT TYPES")) catch {
    err => {
      blob_err.val = Some(err.message())
      None
    }
  }
  match blob_err.val {
    Some(msg) => assert_true(msg.contains("exec_raw"))
    None => fail("expected SqlStorage::exec to fail loudly on binary column")
  }
}

///|
test "bindings: SqlStorage::{exec_query, exec_query_raw, exec_params} bind SqlQuery <+ and ToSqlValue on js" {
  let state = js_make_mock_sql_state()
  let ctx = DurableObjectContext::from_js_state("QueryDo", state)

  let injection = "' OR '1'='1"
  let opt_none : String? = None
  let ids : Array[Int] = [1, 2]
  let empty_ids : Array[Int] = []
  let q = SqlQuery::new()
  q <+ "SELECT name FROM people WHERE bio = \{injection} AND nick = \{opt_none} AND id IN (\{q => q.write_in(ids)}) AND ex NOT IN (\{q => q.write_in(empty_ids)})"
  let obj_res = ctx.storage.sql.exec_query(q)
  assert_eq(obj_res.rows_read, 2L)

  let q_raw = SqlQuery::new()
  q_raw <+ "SELECT TYPES WHERE active = \{true} AND data = \{b"\x00\xde\xad"}"
  let raw_res = ctx.storage.sql.exec_query_raw(q_raw)
  assert_eq(raw_res.rows_read, 5_000_000_000L)

  let params_res = ctx.storage.sql.exec_params(
    "SELECT name FROM people WHERE a = ? AND b = ? AND c = ? AND d = ?",
    ["alice", 7, (None : String?), b"\xca\xfe"],
  )
  assert_eq(params_res.column_names, ["name", "name"])

  let calls_json = js_mock_sql_calls_json(state)
  assert_true(
    calls_json.contains(
      "SELECT name FROM people WHERE bio = ? AND nick = ? AND id IN (?, ?) AND ex NOT IN (SELECT NULL WHERE 0)",
    ),
  )
  assert_true(calls_json.contains("{\"kind\":\"string\",\"val\":\"' OR '1'='1\"}"))
  assert_true(calls_json.contains("{\"kind\":\"null\"}"))
  assert_true(calls_json.contains("{\"kind\":\"u8\",\"bytes\":[0,222,173]}"))
  assert_true(calls_json.contains("{\"kind\":\"u8\",\"bytes\":[202,254]}"))
}

///|
extern "js" fn js_make_rich_do_storage_state() -> @cf_sys.JsValue =
  #| () => {
  #|   const map = new Map();
  #|   const listCalls = [];
  #|   const kvListCalls = [];
  #|   const filterKeys = (opts = {}) => {
  #|     const prefix = opts.prefix || "";
  #|     let keys = Array.from(map.keys()).filter((k) => {
  #|       if (prefix && !k.startsWith(prefix)) return false;
  #|       if (opts.start != null && k < opts.start) return false;
  #|       if (opts.startAfter != null && k <= opts.startAfter) return false;
  #|       if (opts.end != null && k >= opts.end) return false;
  #|       return true;
  #|     }).sort();
  #|     if (opts.reverse) keys.reverse();
  #|     if (opts.limit != null) keys = keys.slice(0, opts.limit);
  #|     return keys;
  #|   };
  #|   return {
  #|     id: { toString: () => "rich-do-1", name: "rich" },
  #|     map,
  #|     listCalls,
  #|     kvListCalls,
  #|     storage: {
  #|       async get(k) { return map.get(k); },
  #|       async put(k, v) { map.set(k, v); },
  #|       async delete(k) { return map.delete(k); },
  #|       async list(opts = {}) {
  #|         listCalls.push({ ...opts });
  #|         const out = new Map();
  #|         for (const k of filterKeys(opts)) out.set(k, map.get(k));
  #|         return out;
  #|       },
  #|       kv: {
  #|         get(k) { return map.get(k); },
  #|         put(k, v) { map.set(k, v); },
  #|         delete(k) { return map.delete(k); },
  #|         list(opts = {}) {
  #|           kvListCalls.push({ ...opts });
  #|           return filterKeys(opts).map((k) => [k, map.get(k)]);
  #|         },
  #|       },
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_rich_state_get_type(
  state : @cf_sys.JsValue,
  key : String,
) -> String =
  #| (state, key) => {
  #|   if (!state.map.has(key)) return "missing";
  #|   const v = state.map.get(key);
  #|   if (v === null) return "null";
  #|   if (v instanceof Uint8Array) return "Uint8Array";
  #|   if (v instanceof Date) return "Date";
  #|   if (v instanceof Map) return "Map";
  #|   if (v instanceof Set) return "Set";
  #|   return typeof v;
  #| }

///|
extern "js" fn js_rich_state_seed_raw(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   state.map.set("raw_ab", new Uint8Array([0xaa, 0xbb, 0xcc]).buffer);
  #|   const backing = new Uint8Array([9, 1, 2, 3, 9]);
  #|   state.map.set("raw_sub", backing.subarray(1, 4));
  #|   state.map.set("raw_date", new Date("2025-06-07T08:09:10.111Z"));
  #|   state.map.set("raw_nan", NaN);
  #|   state.map.set("raw_inf", Infinity);
  #|   state.map.set("raw_ninf", -Infinity);
  #|   state.map.set("raw_big_overflow", 9223372036854775808n);
  #|   state.map.set("raw_huge_pos", 1234567890123456789012345678901234567890n);
  #|   state.map.set("raw_huge_neg", -999999999999999999999999999999999999n);
  #|   state.map.set("raw_bad_date", new Date(NaN));
  #| }

///|
extern "js" fn js_rich_state_calls_json(state : @cf_sys.JsValue) -> String =
  #| (state) => JSON.stringify({ list: state.listCalls, kvList: state.kvListCalls })

///|
test "bindings: SyncKvStorage null parity, bytes, structured values, strict JSON, and list options on js" {
  let state = js_make_rich_do_storage_state()
  js_rich_state_seed_raw(state)
  let ctx = DurableObjectContext::from_js_state("RichDo", state)
  let kv = ctx.storage.kv

  // 1. null parity vs missing
  assert_eq(kv.get("absent"), None)
  kv.put("is_null", Json::null())
  assert_eq(kv.get("is_null"), Some(Json::null()))

  // 2. Date -> ISO-8601 & NaN/Infinity -> null on JSON path
  assert_eq(kv.get("raw_date"), Some(Json::string("2025-06-07T08:09:10.111Z")))
  assert_eq(kv.get("raw_nan"), Some(Json::null()))
  assert_eq(kv.get("raw_inf"), Some(Json::null()))
  assert_eq(kv.get("raw_ninf"), Some(Json::null()))

  // 3. get_bytes / put_bytes with all 0x00..0xFF bytes, empty, ArrayBuffer, subarray
  let all_bytes_arr = FixedArray::make(256, b'\x00')
  for i = 0; i < 256; i = i + 1 {
    all_bytes_arr[i] = i.to_byte()
  }
  let all_bytes = Bytes::from_array(all_bytes_arr[:])
  kv.put_bytes("bin:all", all_bytes)
  assert_eq(js_rich_state_get_type(state, "bin:all"), "Uint8Array")
  assert_eq(kv.get_bytes("bin:all"), Some(all_bytes))
  kv.put_bytes("bin:empty", b"")
  assert_eq(kv.get_bytes("bin:empty"), Some(b""))
  assert_eq(kv.get_bytes("bin:missing"), None)
  assert_eq(kv.get_bytes("raw_ab"), Some(b"\xaa\xbb\xcc"))
  assert_eq(kv.get_bytes("raw_sub"), Some(b"\x01\x02\x03"))

  // Type mismatch: get() on binary fails loudly; get_bytes() on string/null fails loudly
  let json_on_bin_err : Ref[String?] = { val: None, }
  let _ = Some(kv.get("bin:all")) catch {
    err => {
      json_on_bin_err.val = Some(err.message())
      None
    }
  }
  assert_true(json_on_bin_err.val.unwrap_or("").contains("get_bytes"))

  kv.put("txt", Json::string("hello"))
  let bin_on_txt_err : Ref[String?] = { val: None, }
  let _ = Some(kv.get_bytes("txt")) catch {
    err => {
      bin_on_txt_err.val = Some(err.message())
      None
    }
  }
  assert_true(bin_on_txt_err.val.unwrap_or("").contains("expected binary"))

  let bin_on_null_err : Ref[String?] = { val: None, }
  let _ = Some(kv.get_bytes("is_null")) catch {
    err => {
      bin_on_null_err.val = Some(err.message())
      None
    }
  }
  assert_true(bin_on_null_err.val.unwrap_or("").contains("expected binary"))

  // 4. get_structured / put_structured lossless roundtrip (real V8 BigInt incl. >64-bit, Date, Map, Set, Bytes, literal $mf)
  let huge_pos = 1234567890123456789012345678901234567890N
  let huge_neg = -999999999999999999999999999999999999N
  let complex = StructuredValue::Object({
    "null": StructuredValue::Null,
    "bool": StructuredValue::Bool(true),
    "big": StructuredValue::BigInt(9007199254740993N),
    "max": StructuredValue::BigInt(9223372036854775807N),
    "min": StructuredValue::BigInt(-9223372036854775808N),
    "huge_pos": StructuredValue::BigInt(huge_pos),
    "huge_neg": StructuredValue::BigInt(huge_neg),
    "num": StructuredValue::Number(3.14),
    "inf": StructuredValue::Number(1.0 / 0.0),
    "ninf": StructuredValue::Number(-1.0 / 0.0),
    "str": StructuredValue::String("hi"),
    "bytes": StructuredValue::Bytes(all_bytes),
    "date": StructuredValue::Date(1735689600123L),
    "pre1970": StructuredValue::Date(-86400000L),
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
    "literal_mf": StructuredValue::Object({
      "$mf": StructuredValue::String("bigint"),
      "v": StructuredValue::String("999"),
    }),
  })
  kv.put_structured("s:complex", complex)
  assert_eq(kv.get_structured("s:complex"), Some(complex))

  kv.put_structured("s:big", StructuredValue::BigInt(9007199254740993N))
  assert_eq(js_rich_state_get_type(state, "s:big"), "bigint")
  kv.put_structured("s:huge", StructuredValue::BigInt(huge_pos))
  assert_eq(js_rich_state_get_type(state, "s:huge"), "bigint")
  assert_eq(
    kv.get_structured("s:huge"),
    Some(StructuredValue::BigInt(huge_pos)),
  )
  kv.put_structured("s:date", StructuredValue::Date(1735689600000L))
  assert_eq(js_rich_state_get_type(state, "s:date"), "Date")
  kv.put_structured("s:map", StructuredValue::Map([]))
  assert_eq(js_rich_state_get_type(state, "s:map"), "Map")
  kv.put_structured("s:set", StructuredValue::Set([]))
  assert_eq(js_rich_state_get_type(state, "s:set"), "Set")
  kv.put_structured("s:nan", StructuredValue::Number(0.0 / 0.0))
  match kv.get_structured("s:nan") {
    Some(StructuredValue::Number(d)) => assert_true(d.is_nan())
    _ => fail("expected NaN Number")
  }

  // Non-JSON structured values fail loudly when read via JSON get()
  for k in ["s:big", "s:huge", "s:map", "s:set"] {
    let err_val : Ref[String?] = { val: None, }
    let _ = Some(kv.get(k)) catch {
      err => {
        err_val.val = Some(err.message())
        None
      }
    }
    assert_true(err_val.val.unwrap_or("").contains("get_structured"))
  }

  // Arbitrary-precision (>64-bit) JS BigInts decode losslessly on get_structured
  assert_eq(
    kv.get_structured("raw_big_overflow"),
    Some(StructuredValue::BigInt(9223372036854775808N)),
  )
  assert_eq(
    kv.get_structured("raw_huge_pos"),
    Some(StructuredValue::BigInt(huge_pos)),
  )
  assert_eq(
    kv.get_structured("raw_huge_neg"),
    Some(StructuredValue::BigInt(huge_neg)),
  )

  let bad_date_err : Ref[Bool] = { val: false, }
  let _ = Some(kv.get_structured("raw_bad_date")) catch {
    err => {
      bad_date_err.val = err.message().contains("Invalid Date")
      None
    }
  }
  assert_eq(bad_date_err.val, true)

  // 5. SyncKvStorage::list pagination options
  kv.put("p:1", Json::number(1.0))
  kv.put("p:2", Json::number(2.0))
  kv.put("p:3", Json::number(3.0))
  kv.put("p:4", Json::number(4.0))
  let page1 = kv.list(prefix="p:", start="p:2", end="p:4")
  assert_eq(page1.map(fn(e) { e.0 }), ["p:2", "p:3"])
  let page2 = kv.list(
    prefix="p:",
    start_after="p:1",
    end="p:4",
    reverse=true,
    limit=2,
  )
  assert_eq(page2.map(fn(e) { e.0 }), ["p:3", "p:2"])
  let calls_json = js_rich_state_calls_json(state)
  assert_true(calls_json.contains("\"startAfter\":\"p:1\""))
  assert_true(calls_json.contains("\"reverse\":true"))
}

///|
extern "js" fn js_make_sync_do_ws_env_and_state() -> @cf_sys.JsValue =
  #| () => {
  #|   const sockets = [];
  #|   const tagsByWs = new Map();
  #|   let autoResp = null;
  #|   let idCounter = 0;
  #|   const ws1 = {
  #|     id: "ws-1",
  #|     accepted: false,
  #|     sent: [],
  #|     attachment: null,
  #|     accept() { this.accepted = true; },
  #|     send(v) { this.sent.push(v); },
  #|     close() {},
  #|     serializeAttachment(v) { this.attachment = v; },
  #|     deserializeAttachment() { return this.attachment; },
  #|   };
  #|   const state = {
  #|     id: { toString: () => "sync-ws-do", name: "room-sync" },
  #|     storage: {},
  #|     acceptWebSocket(ws, tags) {
  #|       sockets.push(ws);
  #|       tagsByWs.set(ws, Array.isArray(tags) ? tags : []);
  #|     },
  #|     getWebSockets(tag) {
  #|       if (tag === undefined) return sockets.slice();
  #|       return sockets.filter((w) => (tagsByWs.get(w) || []).includes(tag));
  #|     },
  #|     getTags(ws) {
  #|       return tagsByWs.get(ws) || [];
  #|     },
  #|     setWebSocketAutoResponse(pair) {
  #|       autoResp = { request: pair.request, response: pair.response };
  #|     },
  #|     getAutoResp() { return autoResp; },
  #|   };
  #|   const env = {
  #|     ROOMS: {
  #|       newUniqueId(opts) {
  #|         idCounter += 1;
  #|         return opts && opts.jurisdiction
  #|           ? `uid-${opts.jurisdiction}-${idCounter}`
  #|           : `uid-${idCounter}`;
  #|       },
  #|     },
  #|   };
  #|   return { env, state, ws1 };
  #| }

///|
test "bindings: DO new_unique_id and WebSocket state methods are purely synchronous" {
  let bundle = js_make_sync_do_ws_env_and_state()
  let env = @runtime.Env::from_js(@cf_sys.js_object_get(bundle, "env"))
  let ns = durable_object(env, "ROOMS")
  assert_eq(ns.new_unique_id(), "uid-1")
  assert_eq(ns.new_unique_id(jurisdiction="eu"), "uid-eu-2")

  let state = @cf_sys.js_object_get(bundle, "state")
  let ctx = DurableObjectContext::from_js_state("SyncRoom", state)
  let ws = WebSocket::from_js(@cf_sys.js_object_get(bundle, "ws1"))
  ctx.accept_websocket(ws, tags=["chat", "user:ada"])
  ctx.set_websocket_auto_response("ping", "pong")
  assert_eq(ctx.get_websockets().length(), 1)
  assert_eq(ctx.get_websockets(tag="chat").length(), 1)
  assert_eq(ctx.get_websockets(tag="other").length(), 0)
  assert_eq(ctx.get_tags(ws), ["chat", "user:ada"])
}
