///|
extern "js" fn test_make_float32_array() -> JsValue =
  #| () => new Float32Array([1.5, 2.5, -3.0])

///|
extern "js" fn test_make_float64_array() -> JsValue =
  #| () => new Float64Array([0.125, 42.75])

///|
extern "js" fn test_make_number_array() -> JsValue =
  #| () => [10, 20.5, 30]

///|
extern "js" fn test_make_bigint(s : String) -> JsValue =
  #| (s) => BigInt(s)

///|
extern "js" fn test_js_typeof(v : JsValue) -> String =
  #| (v) => typeof v

///|
extern "js" fn test_make_d1_result() -> JsValue =
  #| () => ({
  #|   success: true,
  #|   meta: {
  #|     duration: 1.25,
  #|     size_after: 4096,
  #|     rows_read: 2,
  #|     rows_written: 1,
  #|     last_row_id: 7,
  #|     changed_db: true,
  #|     changes: 1,
  #|     served_by_region: "WNAM",
  #|   },
  #|   results: [
  #|     { id: 1, note: "alpha", rawDate: new Date("2025-01-02T03:04:05.000Z") },
  #|     { id: 2, note: "beta" },
  #|   ],
  #| })

///|
extern "js" fn test_make_r2_objects() -> JsValue =
  #| () => ({
  #|   objects: [
  #|     { key: "hello.txt", size: 5, uploaded: new Date("2025-06-01T00:00:00.000Z") },
  #|   ],
  #|   delimitedPrefixes: ["dir/"],
  #|   truncated: true,
  #|   cursor: "abc123",
  #| })

///|
test "JsDate roundtrip and type guard" {
  let d = JsDate::from_epoch_ms(1735787045000.0)
  assert_eq(d.epoch_ms(), 1735787045000.0)
  assert_eq(d.to_iso_string(), "2025-01-02T03:04:05.000Z")
  let back = JsDate::from_js_value(d.as_js_value())
  assert_eq(back.to_iso_string(), "2025-01-02T03:04:05.000Z")
  let not_date : Result[JsDate, CfError] = Ok(
    JsDate::from_js_value(js_from_string("2025-01-02")),
  ) catch {
    e => Err(e)
  }
  assert_true(not_date is Err(_))
}

///|
test "js_to_double_array handles Float32Array, Float64Array, and Array" {
  assert_eq(js_to_double_array(test_make_float32_array()), [1.5, 2.5, -3.0])
  assert_eq(js_to_double_array(test_make_float64_array()), [0.125, 42.75])
  assert_eq(js_to_double_array(test_make_number_array()), [10.0, 20.5, 30.0])
  let bad : Result[Array[Double], CfError] = Ok(
    js_to_double_array(js_from_string("not an array")),
  ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(_))
}

///|
test "Int64 JS conversion handles safe numbers, bigint, and rejects invalid" {
  let safe_js = js_from_int64(42L)
  assert_eq(test_js_typeof(safe_js), "number")
  assert_eq(js_to_int64(safe_js), 42L)
  let max_js = js_from_int64(9223372036854775807L)
  assert_eq(test_js_typeof(max_js), "bigint")
  assert_eq(js_to_int64(max_js), 9223372036854775807L)
  let min_js = js_from_int64(-9223372036854775808L)
  assert_eq(test_js_typeof(min_js), "bigint")
  assert_eq(js_to_int64(min_js), -9223372036854775808L)
  assert_eq(
    js_to_int64(test_make_bigint("1234567890123456789")),
    1234567890123456789L,
  )
  let bad_float : Result[Int64, CfError] = Ok(js_to_int64(js_from_double(1.5))) catch {
    e => Err(e)
  }
  assert_true(bad_float is Err(_))
  let bad_overflow : Result[Int64, CfError] = Ok(
    js_to_int64(test_make_bigint("9223372036854775808")),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_overflow is Err(_))
}

///|
test "dataStruct from_js_value decodes D1Result, VectorizeVector, and R2Objects directly" {
  let d1 = D1Result::from_js_value(test_make_d1_result())
  assert_eq(d1.success, true)
  assert_eq(d1.meta.rows_read, 2)
  assert_eq(d1.meta.served_by_region, Some("WNAM"))
  assert_eq(d1.results.length(), 2)
  assert_eq(js_as_string(js_object_get(d1.results[0], "note")), "alpha")
  let row_date = JsDate::from_js_value(js_object_get(d1.results[0], "rawDate"))
  assert_eq(row_date.to_iso_string(), "2025-01-02T03:04:05.000Z")

  let vec_obj = js_object_new()
  js_object_set(vec_obj, "id", js_from_string("v1"))
  js_object_set(vec_obj, "values", test_make_float32_array())
  let vec = VectorizeVector::from_js_value(vec_obj)
  assert_eq(vec.id, "v1")
  assert_eq(vec.values, [1.5, 2.5, -3.0])
  let vec_back = VectorizeVector::from_js_value(vec.to_js_value())
  assert_eq(vec_back.values, [1.5, 2.5, -3.0])

  let r2 = R2Objects::from_js_value(test_make_r2_objects())
  assert_eq(r2.truncated, true)
  assert_eq(r2.cursor, Some("abc123"))
  assert_eq(r2.delimited_prefixes, ["dir/"])
  assert_eq(r2.objects.length(), 1)
  assert_eq(r2.objects[0].key(), "hello.txt")
  assert_eq(
    r2.objects[0].uploaded().to_iso_string(),
    "2025-06-01T00:00:00.000Z",
  )
}

///|
test "generated constructors and static methods work on global Web APIs" {
  let headers = Headers::new()
  headers.append("x-test", "1")
  assert_eq(headers.get("x-test"), Some("1"))

  let fd = FormData::new()
  assert_true(!js_is_nullish(fd.as_js_value()))

  let resp = Response::static_json(js_from_string("ok"))
  assert_eq(resp.status(), 200)
  let redir = Response::redirect("https://example.com/", status=302)
  assert_eq(redir.status(), 302)
  let err_resp = Response::error()
  assert_eq(err_resp.type_(), "error")

  let aborted = AbortSignal::abort(reason=js_from_string("stop"))
  assert_eq(aborted.aborted(), true)

  let url = URL::new(js_from_string("https://example.com/path?a=1&b=2&a=3#top"))
  assert_eq(url.pathname(), "/path")
  let sp = url.search_params()
  assert_eq(sp.get("a"), Some("1"))
  assert_eq(sp.get_all("a"), ["1", "3"])
  assert_eq(sp.size(), 3)
}

///|
extern "js" fn test_make_trace_item() -> JsValue =
  #| () => ({
  #|   event: { request: { method: "GET", url: "https://example.com/", headers: { "x-id": "1" } }, response: { status: 200 } },
  #|   eventTimestamp: 1700000000000,
  #|   logs: [{ timestamp: 1700000000001, level: "info", message: ["hello"] }],
  #|   exceptions: [{ timestamp: 1700000000002, name: "Error", message: "boom", stack: "Error: boom" }],
  #|   diagnosticsChannelEvents: [],
  #|   scriptName: "demo-worker",
  #|   outcome: "ok",
  #|   executionModel: "stateless",
  #|   truncated: false,
  #|   cpuTime: 1.5,
  #|   wallTime: 3.2,
  #| })

///|
extern "js" fn test_make_incoming_cf() -> JsValue =
  #| () => ({
  #|   colo: "YVR",
  #|   country: "CA",
  #|   continent: "NA",
  #|   city: "Squamish",
  #|   asn: 852,
  #|   asOrganization: "TELUS",
  #|   isEUCountry: false,
  #|   httpProtocol: "HTTP/2",
  #|   requestPriority: "",
  #|   edgeRequestKeepAliveStatus: 1,
  #|   tlsVersion: "TLSv1.3",
  #|   tlsCipher: "AEAD-AES256-GCM-SHA384",
  #|   botManagement: { score: 99 },
  #|   clientTrustScore: 99,
  #|   tlsClientAuth: { certPresented: "0" },
  #| })

///|
extern "js" fn test_install_mock_cf_email() -> Unit =
  #| () => {
  #|   globalThis.__mf_cf_email = {
  #|     EmailMessage: class EmailMessage {
  #|       constructor(from, to, raw) {
  #|         this.from = from;
  #|         this.to = to;
  #|         this.raw = raw;
  #|       }
  #|     },
  #|   };
  #| }

///|
test "TraceItem, IncomingRequestCfProperties, RequestInitCfProperties, and EmailMessage::new" {
  let item = TraceItem::from_js_value(test_make_trace_item())
  assert_eq(item.script_name, Some("demo-worker"))
  assert_eq(item.outcome, "ok")
  assert_eq(item.logs.length(), 1)
  assert_eq(item.logs[0].level, "info")
  assert_eq(item.exceptions.length(), 1)
  assert_eq(item.exceptions[0].name, "Error")
  assert_eq(item.exceptions[0].message, "boom")
  let fetch_info = TraceItemFetchEventInfo::from_js_value(item.event)
  assert_eq(fetch_info.request.method_, "GET")
  assert_eq(fetch_info.response.map(fn(r) { r.status }), Some(200))

  let cf = IncomingRequestCfProperties::from_js_value(test_make_incoming_cf())
  assert_eq(cf.colo, Some("YVR"))
  assert_eq(cf.country, Some("CA"))
  assert_eq(cf.continent, Some(ContinentCode::NA))
  assert_eq(
    cf.edge_request_keep_alive_status,
    Some(IncomingRequestCfPropertiesEdgeRequestKeepAliveStatus::N1),
  )

  let cf_init = RequestInitCfProperties::new(
    cache_everything=true,
    cache_ttl=60,
    polish=RequestInitCfPropertiesPolish::Lossless,
  ).to_js_value()
  assert_eq(js_as_bool(js_object_get(cf_init, "cacheEverything")), true)
  assert_eq(js_as_double(js_object_get(cf_init, "cacheTtl")), 60.0)
  assert_eq(js_as_string(js_object_get(cf_init, "polish")), "lossless")

  test_install_mock_cf_email()
  let msg = EmailMessage::new(
    "a@example.com", "b@example.com", "Subject: Hi\r\n\r\nHello",
  )
  assert_eq(msg.from(), "a@example.com")
  assert_eq(msg.to(), "b@example.com")
}

///|
extern "js" fn test_make_abort_controller() -> JsValue =
  #| () => new AbortController()

///|
extern "js" fn test_abort_controller_abort(
  ctrl : JsValue,
  reason : String,
) -> Unit =
  #| (ctrl, reason) => ctrl.abort(reason)

///|
extern "js" fn test_make_mock_worker_loader() -> JsValue =
  #| () => ({
  #|   get(name, getCode) {
  #|     const code = getCode();
  #|     return {
  #|       __capturedName: name,
  #|       __capturedCode: code,
  #|     };
  #|   },
  #| })

///|
extern "js" fn test_make_mock_tracing() -> JsValue =
  #| () => {
  #|   const events = [];
  #|   const spans = [];
  #|   const returnedPromises = [];
  #|   let active = undefined;
  #|   const mkSpan = (name) => {
  #|     const s = {
  #|       name,
  #|       ended: false,
  #|       endCount: 0,
  #|       attrs: {},
  #|       setAttribute(k, v) { this.attrs[k] = v; return this; },
  #|       end() {
  #|         this.ended = true;
  #|         this.endCount += 1;
  #|         events.push(`end:${name}`);
  #|       },
  #|     };
  #|     spans.push(s);
  #|     return s;
  #|   };
  #|   const runEnter = (name, cb) => {
  #|     const span = mkSpan(name);
  #|     const prev = active;
  #|     active = span;
  #|     events.push(`enter:${name}`);
  #|     const res = (() => {
  #|       try { return cb(span); }
  #|       catch (e) { active = prev; span.end(); throw e; }
  #|     })();
  #|     if (res && typeof res.then === "function") {
  #|       returnedPromises.push(`enter:${name}`);
  #|       return res.finally(() => { active = prev; span.end(); });
  #|     }
  #|     active = prev;
  #|     span.end();
  #|     return res;
  #|   };
  #|   // Matches real workerd semantics: startActiveSpan does NOT auto-end the span.
  #|   const runStartActive = (name, cb) => {
  #|     const span = mkSpan(name);
  #|     const prev = active;
  #|     active = span;
  #|     events.push(`startActive:${name}`);
  #|     const res = (() => {
  #|       try { return cb(span); }
  #|       catch (e) { active = prev; throw e; }
  #|     })();
  #|     if (res && typeof res.then === "function") {
  #|       returnedPromises.push(`startActive:${name}`);
  #|       return res.finally(() => { active = prev; });
  #|     }
  #|     active = prev;
  #|     return res;
  #|   };
  #|   return {
  #|     events,
  #|     spans,
  #|     returnedPromises,
  #|     enterSpan(name, cb) { return runEnter(name, cb); },
  #|     startActiveSpan(name, cb) { return runStartActive(name, cb); },
  #|     startSpan(name) { return mkSpan(name); },
  #|     getActiveSpan() { return active; },
  #|     withActiveSpan(span, cb) {
  #|       const prev = active;
  #|       active = span;
  #|       events.push(`with:${span.name}`);
  #|       try { return cb(); }
  #|       finally { active = prev; }
  #|     },
  #|   };
  #| }

///|
test "JS callback methods work natively (forEach, EventTarget listeners, WorkerLoader, Tracing::start_active_span)" {
  // Headers::for_each
  let headers = Headers::new()
  headers.append("x-a", "1")
  headers.append("x-b", "2")
  let seen_headers : Array[String] = []
  headers.for_each(fn(val, key, _parent) { seen_headers.push("\{key}=\{val}") })
  assert_eq(seen_headers, ["x-a=1", "x-b=2"])

  // URLSearchParams::for_each
  let sp = URL::new(js_from_string("https://example.com/?k=v1&k=v2")).search_params()
  let seen_params : Array[String] = []
  sp.for_each(fn(val, key, _parent) { seen_params.push("\{key}=\{val}") })
  assert_eq(seen_params, ["k=v1", "k=v2"])

  // FormData::for_each
  let fd = FormData::new()
  fd.append("field", js_from_string("hello"))
  let seen_fd : Array[String] = []
  fd.for_each(fn(val, key, _parent) {
    seen_fd.push("\{key}=\{js_as_string(val)}")
  })
  assert_eq(seen_fd, ["field=hello"])

  // AbortSignal::add_event_listener + remove_event_listener preserve JS closure identity
  let ctrl1 = test_make_abort_controller()
  let sig1 = AbortSignal::from_js_value(js_object_get(ctrl1, "signal"))
  let fired1 : Ref[Int32] = { val: 0, }
  let on_abort1 = fn(_ev : JsValue) { fired1.val = fired1.val + 1 }
  sig1.add_event_listener("abort", on_abort1)
  sig1.remove_event_listener("abort", on_abort1)
  test_abort_controller_abort(ctrl1, "removed")
  assert_eq(fired1.val, 0)

  let ctrl2 = test_make_abort_controller()
  let sig2 = AbortSignal::from_js_value(js_object_get(ctrl2, "signal"))
  let fired2 : Ref[Int32] = { val: 0, }
  sig2.add_event_listener("abort", fn(_ev : JsValue) {
    fired2.val = fired2.val + 1
  })
  test_abort_controller_abort(ctrl2, "fired")
  assert_eq(fired2.val, 1)

  // WorkerLoader::get with None (passes null) and callback
  let loader = WorkerLoader::from_js_value(test_make_mock_worker_loader())
  let stub = loader.get(None, fn() { js_from_string("worker-code") })
  assert_true(
    js_is_nullish(js_object_get(stub.as_js_value(), "__capturedName")),
  )
  assert_eq(
    js_as_string(js_object_get(stub.as_js_value(), "__capturedCode")),
    "worker-code",
  )

  // Tracing::start_active_span + enter_span + with_active_span
  let tr_raw = test_make_mock_tracing()
  let tr = Tracing::from_js_value(tr_raw)
  let v1 = tr.start_active_span("op.start", span => {
    assert_eq(
      js_as_string(js_object_get(span.as_js_value(), "name")),
      "op.start",
    )
    42
  })
  assert_eq(v1, 42)
  let v2 = tr.enter_span("op.enter", fn(_span) { "ok" })
  assert_eq(v2, "ok")
  let manual = tr.start_span("op.manual")
  let v3 = tr.with_active_span(manual, fn() { true })
  assert_eq(v3, true)
  let events_js = js_object_get(tr_raw, "events")
  assert_eq(js_array_length(events_js), 5)
  assert_eq(js_as_string(js_array_get(events_js, 0)), "startActive:op.start")
  assert_eq(js_as_string(js_array_get(events_js, 1)), "end:op.start")
  assert_eq(js_as_string(js_array_get(events_js, 2)), "enter:op.enter")
  assert_eq(js_as_string(js_array_get(events_js, 3)), "end:op.enter")
  assert_eq(js_as_string(js_array_get(events_js, 4)), "with:op.manual")
  let spans_js = js_object_get(tr_raw, "spans")
  assert_eq(js_as_int(js_object_get(js_array_get(spans_js, 0), "endCount")), 1)
  assert_eq(js_as_int(js_object_get(js_array_get(spans_js, 1), "endCount")), 1)
  assert_eq(js_as_int(js_object_get(js_array_get(spans_js, 2), "endCount")), 0)
}

///|
#derive(Eq, Debug, FromJson, ToJson)
struct TestRecord {
  id : Int32
  name : String
}

///|
#derive(Eq, Debug, FromJson, ToJson)
struct TestNullableRecord {
  id : Int32
  name : String
  note : String?
}

///|
#derive(Eq, Debug, FromJson, ToJson)
struct TestMeta {
  version : Int32
  tag : String
}

///|
test "SqlQuery <+ builds parameterized SQL, prevents SQL injection, handles write_in, Option, Bytes, and write_raw" {
  let injection = "'; DROP TABLE users; --"
  let opt_some : String? = Some("present")
  let opt_none : String? = None
  let ids : Array[Int32] = [10, 20, 30]
  let empty_ids : Array[Int32] = []
  let blob = b"\x00\x01\xfe\xff"

  let q = SqlQuery::new()
  q <+ "SELECT * FROM "
  q.write_raw("users")
  q <+ " WHERE name = \{injection} AND age = \{42} AND ts = \{1700000000000L}"
  q <+ " AND score = \{3.5} AND active = \{true} AND disabled = \{false}"
  q <+ " AND bio = \{opt_some} AND nick = \{opt_none} AND raw = \{blob}"
  q <+ " AND explicit = \{SqlValue::Text("raw-val")}"
  q <+ " AND id IN (\{q => q.write_in(ids)})"
  q <+ " AND excluded NOT IN (\{q => q.write_in(empty_ids)})"

  assert_eq(
    q.sql(),
    "SELECT * FROM users WHERE name = ? AND age = ? AND ts = ? AND score = ? AND active = ? AND disabled = ? AND bio = ? AND nick = ? AND raw = ? AND explicit = ? AND id IN (?, ?, ?) AND excluded NOT IN (SELECT NULL WHERE 0)",
  )
  assert_true(!q.sql().contains("DROP TABLE"))
  assert_eq(q.params(), [
    SqlValue::Text("'; DROP TABLE users; --"),
    SqlValue::Int(42L),
    SqlValue::Int(1700000000000L),
    SqlValue::Real(3.5),
    SqlValue::Int(1L),
    SqlValue::Int(0L),
    SqlValue::Text("present"),
    SqlValue::Null,
    SqlValue::Blob(b"\x00\x01\xfe\xff"),
    SqlValue::Text("raw-val"),
    SqlValue::Int(10L),
    SqlValue::Int(20L),
    SqlValue::Int(30L),
  ])
}

///|
extern "js" fn test_make_mock_d1() -> JsValue =
  #| () => {
  #|   const calls = [];
  #|   return {
  #|     calls,
  #|     prepare(sql) {
  #|       let bound = [];
  #|       const stmt = {
  #|         bind(...vals) {
  #|           bound = vals;
  #|           return stmt;
  #|         },
  #|         async all() {
  #|           calls.push({ op: "all", sql, bound });
  #|           return {
  #|             success: true,
  #|             meta: { duration: 1, size_after: 0, rows_read: 2, rows_written: 0, last_row_id: 0, changed_db: false, changes: 0 },
  #|             results: [
  #|               { id: 1, name: "alice", note: null },
  #|               { id: 2, name: "bob", note: "ok" },
  #|             ],
  #|           };
  #|         },
  #|         async first() {
  #|           calls.push({ op: "first", sql, bound });
  #|           return sql.includes("EMPTY") ? null : { id: 1, name: "alice" };
  #|         },
  #|         async run() {
  #|           calls.push({ op: "run", sql, bound });
  #|           return {
  #|             success: true,
  #|             meta: { duration: 1, size_after: 0, rows_read: 0, rows_written: 1, last_row_id: 9, changed_db: true, changes: 1 },
  #|             results: [],
  #|           };
  #|         },
  #|       };
  #|       return stmt;
  #|     },
  #|   };
  #| }

///|
extern "js" fn test_d1_call_summary(db : JsValue) -> String =
  #| (db) => JSON.stringify(db.calls.map((c) => ({
  #|   op: c.op,
  #|   sql: c.sql,
  #|   bound: c.bound.map((v) => v instanceof Uint8Array ? { u8: Array.from(v) } : v),
  #| })))

///|
async test "D1 SqlQuery helpers and bind_params bind native types and decode rows" {
  let raw_db = test_make_mock_d1()
  let db = D1Database::from_js_value(raw_db)

  let q_select = SqlQuery::new()
  q_select <+
    "SELECT id, name, note FROM users WHERE id IN (\{q => q.write_in([1, 2])})"
  let rows : Array[TestNullableRecord] = db.query_as(q_select)
  assert_eq(rows, [
    { id: 1, name: "alice", note: None, },
    { id: 2, name: "bob", note: Some("ok"), },
  ])

  let q_first = SqlQuery::new()
  q_first <+ "SELECT id, name FROM users WHERE name = \{"alice"}"
  let first : TestRecord? = db.first_as(q_first)
  assert_eq(first, Some({ id: 1, name: "alice", }))

  let q_empty = SqlQuery::new()
  q_empty <+ "SELECT id, name FROM EMPTY WHERE id = \{99}"
  let missing : TestRecord? = db.first_as(q_empty)
  assert_eq(missing, None)

  let q_insert = SqlQuery::new()
  let none_str : String? = None
  q_insert <+
    "INSERT INTO users (name, note, data) VALUES (\{"'; DROP"}, \{none_str}, \{b"\x01\xff"})"
  let run_res = db.run_query(q_insert)
  assert_eq(run_res.success, true)
  assert_eq(run_res.meta.changes, 1)

  let _ = db
    .prepare("INSERT INTO mix VALUES (?, ?, ?, ?, ?)")
    .bind_params(["alice", 42, true, (None : String?), b"\xde\xad"])
    .run()

  let summary = test_d1_call_summary(raw_db)
  assert_true(
    summary.contains(
      "\"sql\":\"SELECT id, name, note FROM users WHERE id IN (?, ?)\"",
    ),
  )
  assert_true(summary.contains("\"bound\":[1,2]"))
  assert_true(summary.contains("{\"u8\":[1,255]}"))
  assert_true(summary.contains("[\"alice\",42,1,null,{\"u8\":[222,173]}]"))
}

///|
extern "js" fn test_make_mock_cf_bindings() -> JsValue =
  #| () => {
  #|   const kvStore = new Map();
  #|   const r2Store = new Map();
  #|   const queueSent = [];
  #|   const queueBatches = [];
  #|   const vecCalls = [];
  #|   const aiCalls = [];
  #|   return {
  #|     queueSent,
  #|     queueBatches,
  #|     vecCalls,
  #|     aiCalls,
  #|     kv: {
  #|       async put(k, v, opts) { kvStore.set(k, { value: v, metadata: opts?.metadata ?? null }); },
  #|       async getWithMetadata(k, type) {
  #|         const entry = kvStore.get(k);
  #|         if (!entry) return { value: null, metadata: null, cacheStatus: null };
  #|         const val = type === "json" ? JSON.parse(entry.value) : entry.value;
  #|         return { value: val, metadata: entry.metadata, cacheStatus: null };
  #|       },
  #|     },
  #|     r2: {
  #|       async put(k, v) {
  #|         const text = v && typeof v.getReader === "function"
  #|           ? await new Response(v).text()
  #|           : String(v);
  #|         r2Store.set(k, text);
  #|         return { key: k, version: "v1", size: text.length, etag: "e1", httpEtag: "\"e1\"", checksums: {}, uploaded: new Date("2025-01-01T00:00:00.000Z"), storageClass: "Standard" };
  #|       },
  #|       async get(k, opts) {
  #|         if (!r2Store.has(k)) return null;
  #|         const raw = r2Store.get(k);
  #|         const onlyIf = opts && opts.onlyIf;
  #|         if (onlyIf && onlyIf.etagMatches && onlyIf.etagMatches !== "e1") {
  #|           return {
  #|             key: k, version: "v1", size: raw.length, etag: "e1", httpEtag: "\"e1\"", checksums: {}, uploaded: new Date("2025-01-01T00:00:00.000Z"), storageClass: "Standard",
  #|           };
  #|         }
  #|         return {
  #|           key: k, version: "v1", size: raw.length, etag: "e1", httpEtag: "\"e1\"", checksums: {}, uploaded: new Date("2025-01-01T00:00:00.000Z"), storageClass: "Standard",
  #|           body: new ReadableStream({
  #|             start(c) {
  #|               c.enqueue(new TextEncoder().encode(raw));
  #|               c.close();
  #|             },
  #|           }),
  #|           async text() { return raw; },
  #|           async json() { return JSON.parse(raw); },
  #|         };
  #|       },
  #|     },
  #|     queue: {
  #|       async send(body, options) {
  #|         queueSent.push({ body, options: options ?? null });
  #|         return { metadata: { ok: true } };
  #|       },
  #|       async sendBatch(messages, options) {
  #|         queueBatches.push({ messages: Array.from(messages), options: options ?? null });
  #|         return { metadata: { count: messages.length } };
  #|       },
  #|     },
  #|     vectorize: {
  #|       async query(vector, options) {
  #|         vecCalls.push({ op: "query", vector, options: options ?? null });
  #|         return { count: 1, matches: [{ id: "doc-1", score: 0.99, values: vector }] };
  #|       },
  #|       async upsert(vectors) {
  #|         vecCalls.push({ op: "upsert", vectors });
  #|         return { mutationId: "mut-upsert-1" };
  #|       },
  #|       async insert(vectors) {
  #|         vecCalls.push({ op: "insert", vectors });
  #|         return { mutationId: "mut-insert-1" };
  #|       },
  #|     },
  #|     ai: {
  #|       async run(model, inputs, options) {
  #|         aiCalls.push({ model, inputs: inputs ?? null, options: options ?? null });
  #|         if (model === "@cf/meta/typed") return { id: 7, name: "llama" };
  #|         return { model, echo: inputs ?? null, opts: options ?? null };
  #|       },
  #|     },
  #|   };
  #| }

///|
extern "js" fn test_mock_bindings_json(m : JsValue) -> String =
  #| (m) => JSON.stringify({
  #|   queueSent: m.queueSent,
  #|   queueBatches: m.queueBatches,
  #|   vecCalls: m.vecCalls,
  #|   aiCalls: m.aiCalls,
  #| })

///|
async test "cf_sys ergonomic helpers (KV metadata, R2 JSON, Queue text/json/batch, Vectorize, Ai run_json/run_as)" {
  let mocks = test_make_mock_cf_bindings()

  // KV metadata helpers
  let kv = KVNamespace::from_js_value(js_object_get(mocks, "kv"))
  let meta_json : Json = { "version": 2, "tag": "prod" }
  kv.put_text(
    "greeting",
    "hello-kv",
    options=KVNamespacePutOptions::new(metadata=json_to_js(meta_json)),
  )
  let (txt, txt_meta) = kv.get_with_metadata_text("greeting")
  assert_eq(txt, Some("hello-kv"))
  assert_eq(txt_meta, Some(meta_json))

  kv.put_value(
    "rec",
    ({ id: 7, name: "widget", } : TestRecord),
    options=KVNamespacePutOptions::new(metadata=json_to_js(meta_json)),
  )
  let (raw_j, raw_m) = kv.get_with_metadata_json("rec")
  assert_eq(raw_j, Some({ "id": 7, "name": "widget" }))
  assert_eq(raw_m, Some(meta_json))
  let (typed_v, typed_m) : (TestRecord?, TestMeta?) = kv.get_with_metadata_as(
    "rec",
  )
  assert_eq(typed_v, Some({ id: 7, name: "widget", }))
  assert_eq(typed_m, Some({ version: 2, tag: "prod", }))
  let (miss_v, miss_m) : (TestRecord?, TestMeta?) = kv.get_with_metadata_as(
    "missing",
  )
  assert_eq(miss_v, None)
  assert_eq(miss_m, None)

  // R2 JSON / typed helpers
  let r2 = R2Bucket::from_js_value(js_object_get(mocks, "r2"))
  let _ = r2.put_json("cfg.json", { "enabled": true, "n": 3 })
  assert_eq(r2.get_json("cfg.json"), Some({ "enabled": true, "n": 3 }))
  let _ = r2.put_value("rec.json", ({ id: 9, name: "r2-item", } : TestRecord))
  let r2_rec : TestRecord? = r2.get_as("rec.json")
  assert_eq(r2_rec, Some({ id: 9, name: "r2-item", }))
  assert_eq(r2.get_json("absent.json"), None)
  let r2_miss : TestRecord? = r2.get_as("absent.json")
  assert_eq(r2_miss, None)

  // Queue text / json / batch helpers
  let q = Queue::from_js_value(js_object_get(mocks, "queue"))
  let _ = q.send_text("plain-msg")
  let _ = q.send_text(
    "delayed-msg",
    options=QueueSendOptions::new(delay_seconds=5),
  )
  let _ = q.send_json({ "event": "signup" })
  let _ = q.send_batch_values(
    [({ id: 1, name: "a", } : TestRecord), { id: 2, name: "b", }],
    options=QueueSendBatchOptions::new(delay_seconds=15),
  )

  // Vectorize helpers
  let vec = Vectorize::from_js_value(js_object_get(mocks, "vectorize"))
  let v_item = VectorizeVector::new(id="doc-1", values=[0.1, 0.2, 0.3])
  let up = vec.upsert_vectors([v_item])
  assert_eq(up.mutation_id, "mut-upsert-1")
  let ins = vec.insert_vectors([v_item])
  assert_eq(ins.mutation_id, "mut-insert-1")
  let matches = vec.query_vector(
    [0.1, 0.2, 0.3],
    options=VectorizeQueryOptions::new(top_k=5),
  )
  assert_eq(matches.count, 1)
  assert_eq(matches.matches[0].id, "doc-1")

  // Ai run_json / run_as helpers
  let ai = Ai::from_js_value(js_object_get(mocks, "ai"))
  let ai_j = ai.run_json("@cf/meta/echo", inputs={ "prompt": "hi" }, options={
    "gateway": "gw",
  })
  assert_eq(ai_j, {
    "model": "@cf/meta/echo",
    "echo": { "prompt": "hi" },
    "opts": { "gateway": "gw" },
  })
  let ai_rec : TestRecord = ai.run_as("@cf/meta/typed", inputs={ "q": "x" })
  assert_eq(ai_rec, { id: 7, name: "llama", })

  let log_json = test_mock_bindings_json(mocks)
  assert_true(
    log_json.contains(
      "\"body\":\"plain-msg\",\"options\":{\"contentType\":\"text\"}",
    ),
  )
  assert_true(
    log_json.contains(
      "\"body\":\"delayed-msg\",\"options\":{\"contentType\":\"text\",\"delaySeconds\":5}",
    ),
  )
  assert_true(log_json.contains("\"body\":{\"event\":\"signup\"}"))
  assert_true(
    log_json.contains(
      "[{\"body\":{\"id\":1,\"name\":\"a\"}},{\"body\":{\"id\":2,\"name\":\"b\"}}]",
    ),
  )
  assert_true(log_json.contains("\"delaySeconds\":15"))
  assert_true(log_json.contains("\"op\":\"query\""))
  assert_true(log_json.contains("\"topK\":5"))

  // R2Bucket::get_conditional + get_object precondition failure + put_stream
  let stream_put = r2.put_stream(
    "streamed.txt",
    ReadableStream::from_bytes(b"stream-data"),
  )
  assert_true(stream_put is Some(_))
  assert_eq(r2.get_text("streamed.txt"), Some("stream-data"))

  let cond_fail_opts = R2GetOptions::new(
    only_if=R2Conditional::new(etag_matches="wrong-etag"),
  )
  match r2.get_conditional("streamed.txt", cond_fail_opts) {
    R2GetResult::PreconditionFailed(meta) => {
      assert_eq(meta.key(), "streamed.txt")
      assert_eq(meta.etag(), "e1")
    }
    _ => fail("expected PreconditionFailed")
  }
  // get_object must return None (never fabricate an invalid R2ObjectBody)
  assert_true(r2.get_object("streamed.txt", options=cond_fail_opts) is None)

  let cond_ok_opts = R2GetOptions::new(
    only_if=R2Conditional::new(etag_matches="e1"),
  )
  match r2.get_conditional("streamed.txt", cond_ok_opts) {
    R2GetResult::Found(obj) => assert_eq(obj.text(), "stream-data")
    _ => fail("expected Found")
  }
  match r2.get_conditional("does-not-exist.txt", cond_ok_opts) {
    R2GetResult::Missing => ()
    _ => fail("expected Missing")
  }
}

///|
extern "js" fn test_check_proto_own_prop(obj : JsValue) -> Bool =
  #| (obj) => {
  #|   const hasOwn = Object.prototype.hasOwnProperty.call(obj, "__proto__");
  #|   const protoIntact = Object.getPrototypeOf(obj) === Object.prototype;
  #|   const valOk = hasOwn && obj["__proto__"] && obj["__proto__"].admin === true;
  #|   return hasOwn && protoIntact && valOk && ({}).admin === undefined;
  #| }

///|
test "M4: js_object_set and json_to_js_value safely define __proto__ as own data property" {
  let obj = json_to_js_value({ "__proto__": { "admin": true }, "ok": 1 })
  assert_true(test_check_proto_own_prop(obj))
  let decoded = js_to_json(obj)
  match decoded {
    Object(m) => {
      assert_true(m.get("__proto__") is Some(_))
      assert_eq(m.get("ok"), Some(Json::number(1.0)))
    }
    _ => fail("expected Object")
  }
}

///|
test "H4: sql_value_to_js enforces IEEE-754 safe integer bounds and rejects Int64 > 2^53-1" {
  // Boundaries succeed as JS safe integer numbers
  let max_safe = sql_value_to_js(SqlValue::Int(9007199254740991L))
  assert_eq(test_js_typeof(max_safe), "number")
  let min_safe = sql_value_to_js(SqlValue::Int(-9007199254740991L))
  assert_eq(test_js_typeof(min_safe), "number")

  // Above 2^53-1 and below -(2^53-1) raise clear CfError mentioning Text
  for bad in [9007199254740992L, -9007199254740992L, 9223372036854775807L] {
    let err : Ref[String?] = { val: None, }
    let _ = try {
      let _ = sql_value_to_js(SqlValue::Int(bad))
      ()
    } catch {
      CfError(msg, ..) => err.val = Some(msg)
    }
    match err.val {
      Some(msg) => {
        assert_true(msg.contains("9007199254740991"))
        assert_true(msg.contains("Text"))
      }
      None => fail("expected safe-integer range error for \{bad}")
    }
  }
}

///|
test "M8: generated string enums decode unknown literals to Unknown/Other and roundtrip" {
  let unknown_continent = ContinentCode::from_js_value(js_from_string("ZZ"))
  assert_eq(unknown_continent, ContinentCode::Unknown("ZZ"))
  assert_eq(js_as_string(unknown_continent.to_js_value()), "ZZ")

  // InstanceStatusStatus already has literal "unknown" -> Unknown, so unknown
  // future statuses decode to Other(String) without breaking InstanceStatus decode.
  let raw_status = js_object_new()
  js_object_set(raw_status, "status", js_from_string("migrating"))
  let decoded = InstanceStatus::from_js_value(raw_status)
  assert_eq(decoded.status, InstanceStatusStatus::Other("migrating"))
  assert_eq(js_as_string(decoded.status.to_js_value()), "migrating")

  let known_unknown = InstanceStatusStatus::from_js_value(
    js_from_string("unknown"),
  )
  assert_eq(known_unknown, InstanceStatusStatus::Unknown)
}

///|
test "SqlQuery::append and ToSqlValue impls for Json, UInt, Float, StringView" {
  let base = SqlQuery::new()
  base <+ "SELECT * FROM items WHERE active = \{true}"
  let filter = SqlQuery::new()
  let view : StringView = "prefix-alice"[7:]
  let count : UInt32 = 42U
  let ratio : Float = 1.5
  let meta : Json = { "k": "v" }
  filter <+
    " AND name = \{view} AND count = \{count} AND ratio = \{ratio} AND meta = \{meta}"
  base.append(filter)
  assert_eq(
    base.sql(),
    "SELECT * FROM items WHERE active = ? AND name = ? AND count = ? AND ratio = ? AND meta = ?",
  )
  assert_eq(base.params(), [
    SqlValue::Int(1L),
    SqlValue::Text("alice"),
    SqlValue::Int(42L),
    SqlValue::Real(1.5),
    SqlValue::Text("{\"k\":\"v\"}"),
  ])
}

///|
extern "js" fn test_make_rich_cf_js_error(
  msg : String,
  name : String,
  retryable : Bool,
  overloaded : Bool,
  cause_msg : String,
) -> JsValue =
  #| (msg, name, retryable, overloaded, causeMsg) => {
  #|   const cause = causeMsg ? new Error(causeMsg) : undefined;
  #|   const err = cause ? new Error(msg, { cause }) : new Error(msg);
  #|   err.name = name;
  #|   if (retryable) err.retryable = true;
  #|   if (overloaded) err.overloaded = true;
  #|   return err;
  #| }

///|
extern "js" fn test_make_throwing_kv(err : JsValue) -> JsValue =
  #| (err) => ({
  #|   get() { throw err; },
  #| })

///|
extern "js" fn test_make_throwing_headers_target(err : JsValue) -> JsValue =
  #| (err) => ({
  #|   get() { throw err; },
  #| })

///|
extern "js" fn test_js_strict_eq(a : JsValue, b : JsValue) -> Bool =
  #| (a, b) => a === b

///|
extern "js" fn test_js_is_error(v : JsValue) -> Bool =
  #| (v) => v instanceof Error

///|
async test "CfError preserves JS error metadata across sync and async bindings" {
  // 1. Direct CfError::from_js + roundtrip to_js_error identity preservation
  let js_err = test_make_rich_cf_js_error(
    "Durable Object reset", "DurableObjectError", true, true, "code updated",
  )
  let cf_err = CfError::from_js(js_err)
  assert_eq(cf_err.message(), "Durable Object reset")
  assert_eq(cf_err.name(), Some("DurableObjectError"))
  assert_true(cf_err.stack() is Some(_))
  assert_eq(cf_err.is_retryable(), true)
  assert_eq(cf_err.is_overloaded(), true)
  assert_eq(cf_err.cause(), Some("code updated"))
  match cf_err.raw() {
    Some(raw) => assert_true(test_js_strict_eq(raw, js_err))
    None => fail("expected raw JS error handle")
  }
  assert_true(test_js_strict_eq(cf_err.to_js_error(), js_err))

  // 2. MoonBit-constructed CfError::new reconstructs JS Error with metadata
  let constructed = CfError::new(
    "overloaded shard",
    name="OverloadError",
    stack="OverloadError: overloaded shard\n    at shard:1:1",
    retryable=true,
    overloaded=true,
    cause="hot key",
  )
  let reconstructed = constructed.to_js_error()
  assert_true(test_js_is_error(reconstructed))
  assert_eq(
    js_as_string(js_object_get(reconstructed, "message")),
    "overloaded shard",
  )
  assert_eq(js_as_string(js_object_get(reconstructed, "name")), "OverloadError")
  assert_eq(js_as_bool(js_object_get(reconstructed, "retryable")), true)
  assert_eq(js_as_bool(js_object_get(reconstructed, "overloaded")), true)
  assert_eq(js_as_string(js_object_get(reconstructed, "cause")), "hot key")

  // 3. Generated sync binding (Headers::get) preserves metadata from caught JS error
  let sync_err = test_make_rich_cf_js_error(
    "sync host boom", "TypeError", true, false, "bad header",
  )
  let mock_headers = Headers::from_js_value(
    test_make_throwing_headers_target(sync_err),
  )
  let caught_sync : Ref[CfError?] = { val: None, }
  let _ = try {
    let _ = mock_headers.get("x-test")
    ()
  } catch {
    err => caught_sync.val = Some(err)
  }
  match caught_sync.val {
    Some(err) => {
      assert_eq(err.message(), "sync host boom")
      assert_eq(err.name(), Some("TypeError"))
      assert_true(err.stack() is Some(_))
      assert_eq(err.is_retryable(), true)
      assert_eq(err.is_overloaded(), false)
      assert_eq(err.cause(), Some("bad header"))
      match err.raw() {
        Some(raw) => assert_true(test_js_strict_eq(raw, sync_err))
        None => fail("expected raw JS error on sync binding failure")
      }
    }
    None => fail("expected sync binding to raise CfError")
  }

  // 4. Generated async binding (KVNamespace::get) preserves metadata from rejected JS error
  let async_err = test_make_rich_cf_js_error(
    "async overloaded", "Error", true, true, "kv throttle",
  )
  let mock_kv = KVNamespace::from_js_value(test_make_throwing_kv(async_err))
  let caught_async : Ref[CfError?] = { val: None, }
  let _ = try {
    let _ = mock_kv.get(js_from_string("k"))
    ()
  } catch {
    err => caught_async.val = Some(err)
  }
  match caught_async.val {
    Some(err) => {
      assert_eq(err.message(), "async overloaded")
      assert_eq(err.name(), Some("Error"))
      assert_true(err.stack() is Some(_))
      assert_eq(err.is_retryable(), true)
      assert_eq(err.is_overloaded(), true)
      assert_eq(err.cause(), Some("kv throttle"))
      match err.raw() {
        Some(raw) => assert_true(test_js_strict_eq(raw, async_err))
        None => fail("expected raw JS error on async binding failure")
      }
    }
    None => fail("expected async binding to raise CfError")
  }
}

///|
extern "js" fn test_special_json_values() -> JsValue =
  #| () => ({
  #|   date: new Date("2025-01-02T03:04:05.678Z"),
  #|   invalidDate: new Date(NaN),
  #|   nan: NaN,
  #|   posInf: Infinity,
  #|   negInf: -Infinity,
  #|   arr: [new Date(0), NaN, Infinity, -Infinity, undefined],
  #|   omitUndef: undefined,
  #|   ok: 42,
  #| })

///|
extern "js" fn test_non_json_case(kind : String) -> JsValue =
  #| (kind) => {
  #|   switch (kind) {
  #|     case "u8": return new Uint8Array([1, 2, 3]);
  #|     case "ab": return new Uint8Array([4, 5]).buffer;
  #|     case "i32": return new Int32Array([10, 20]);
  #|     case "dv": return new DataView(new ArrayBuffer(4));
  #|     case "map": return new Map([["a", 1]]);
  #|     case "set": return new Set([1, 2]);
  #|     case "bigint": return 9007199254740993n;
  #|     case "nested_u8": return { ok: true, nested: [1, { bin: new Uint8Array([9]) }] };
  #|     case "nested_bigint": return { items: [1, 2n] };
  #|     case "nested_map": return { m: new Map() };
  #|     case "nested_set": return { s: new Set() };
  #|     case "circular": {
  #|       const o = { a: 1 };
  #|       o.self = o;
  #|       return o;
  #|     }
  #|     default: return null;
  #|   }
  #| }

///|
test "json_to_js_value, js_to_json_lossy, and js_to_json_checked roundtrip and strict checks" {
  let orig : Json = { "s": "hello", "n": 42, "b": true, "a": [1, null] }
  assert_eq(js_to_json_lossy(json_to_js_value(orig)), orig)

  let raw = test_special_json_values()
  let expected : Json = {
    "date": "2025-01-02T03:04:05.678Z",
    "invalidDate": null,
    "nan": null,
    "posInf": null,
    "negInf": null,
    "arr": ["1970-01-01T00:00:00.000Z", null, null, null, null],
    "ok": 42,
  }
  assert_eq(js_to_json_lossy(raw), expected)
  assert_eq(js_to_json_checked(raw), expected)

  let cases : Array[(String, String)] = [
    ("u8", "get_bytes"),
    ("ab", "get_bytes"),
    ("i32", "get_bytes"),
    ("dv", "get_bytes"),
    ("map", "get_structured"),
    ("set", "get_structured"),
    ("bigint", "get_structured"),
    ("nested_u8", "get_bytes"),
    ("nested_bigint", "exec_raw"),
    ("nested_map", "get_structured"),
    ("nested_set", "get_structured"),
    ("circular", "circular"),
  ]
  for pair in cases {
    let (kind, expected_hint) = pair
    let err_msg : Ref[String?] = { val: None, }
    let _ = Some(js_to_json_checked(test_non_json_case(kind))) catch {
      err => {
        err_msg.val = Some(err.message())
        None
      }
    }
    match err_msg.val {
      Some(msg) => assert_true(msg.contains(expected_hint))
      None => fail("expected CfError for non-JSON kind: \{kind}")
    }
  }
}

///|
extern "js" fn test_multi_chunk_stream() -> ReadableStream =
  #| () => new ReadableStream({
  #|   start(c) {
  #|     c.enqueue(new Uint8Array([104, 101, 108]));
  #|     c.enqueue(new Uint8Array([108, 111]));
  #|     c.close();
  #|   },
  #| })

///|
async test "ReadableStream read_all and ReadableStreamDefaultReader read_bytes" {
  let s1 = ReadableStream::from_bytes(b"hello-world")
  assert_eq(s1.read_all(), b"hello-world")

  let s2 = test_multi_chunk_stream()
  assert_eq(s2.read_all(), b"hello")

  let s3 = test_multi_chunk_stream()
  let reader = s3.default_reader()
  assert_eq(reader.read_bytes(), Some(b"hel"))
  assert_eq(reader.read_bytes(), Some(b"lo"))
  assert_eq(reader.read_bytes(), None)
  reader.release_lock()

  let empty = ReadableStream::from_bytes(b"")
  assert_eq(empty.read_all(), b"")
}

///|
test "R2PutOptions, R2GetOptions, and R2MultipartOptions accept typed structs, Headers, and JsValue without .to_js_value()" {
  let put_typed = R2PutOptions::new(
    http_metadata=R2HTTPMetadata::new(
      content_type="text/html; charset=utf-8",
      cache_control="public, max-age=60",
    ),
    only_if=R2Conditional::new(etag_matches="\"v1\""),
  ).to_js_value()
  let meta_js = js_object_get(put_typed, "httpMetadata")
  assert_eq(
    js_as_string(js_object_get(meta_js, "contentType")),
    "text/html; charset=utf-8",
  )
  assert_eq(
    js_as_string(js_object_get(meta_js, "cacheControl")),
    "public, max-age=60",
  )
  let cond_js = js_object_get(put_typed, "onlyIf")
  assert_eq(js_as_string(js_object_get(cond_js, "etagMatches")), "v1")

  let hdrs = Headers::new(
    init=headers_init_to_js([("content-type", "image/webp")]),
  )
  let put_hdrs = R2PutOptions::new(http_metadata=hdrs, only_if=hdrs).to_js_value()
  assert_eq(
    Headers::from_js_value(js_object_get(put_hdrs, "httpMetadata")).get(
      "content-type",
    ),
    Some("image/webp"),
  )

  let get_typed = R2GetOptions::new(
    only_if=R2Conditional::new(etag_does_not_match="\"old\""),
  ).to_js_value()
  assert_eq(
    js_as_string(
      js_object_get(js_object_get(get_typed, "onlyIf"), "etagDoesNotMatch"),
    ),
    "old",
  )

  let get_weak = R2GetOptions::new(
    only_if=R2Conditional::new(etag_does_not_match="W/\"abc\""),
  ).to_js_value()
  assert_eq(
    js_as_string(
      js_object_get(js_object_get(get_weak, "onlyIf"), "etagDoesNotMatch"),
    ),
    "abc",
  )

  let get_star = R2GetOptions::new(
    only_if=R2Conditional::new(etag_does_not_match="*"),
  ).to_js_value()
  assert_eq(
    js_as_string(
      js_object_get(js_object_get(get_star, "onlyIf"), "etagDoesNotMatch"),
    ),
    "*",
  )

  assert_eq(
    R2Conditional::from_if_none_match("W/\"abc\"").map(fn(c) {
      js_as_string(js_object_get(c.to_js_value(), "etagDoesNotMatch"))
    }),
    Some("abc"),
  )
  assert_eq(
    R2Conditional::from_if_none_match("  \"old\"  ").map(fn(c) {
      js_as_string(js_object_get(c.to_js_value(), "etagDoesNotMatch"))
    }),
    Some("old"),
  )
  assert_eq(
    R2Conditional::from_if_none_match("*").map(fn(c) {
      js_as_string(js_object_get(c.to_js_value(), "etagDoesNotMatch"))
    }),
    Some("*"),
  )
  assert_true(R2Conditional::from_if_none_match("   ") is None)
  assert_true(R2Conditional::from_if_none_match("\"a\", \"b\"") is None)
  assert_eq(
    R2Conditional::from_if_none_match("\"a,b\"").map(fn(c) {
      js_as_string(js_object_get(c.to_js_value(), "etagDoesNotMatch"))
    }),
    Some("a,b"),
  )

  let mp_typed = R2MultipartOptions::new(
    http_metadata=R2HTTPMetadata::new(content_type="application/octet-stream"),
  ).to_js_value()
  assert_eq(
    js_as_string(
      js_object_get(js_object_get(mp_typed, "httpMetadata"), "contentType"),
    ),
    "application/octet-stream",
  )
}

///|
#derive(ToJson, FromJson, Eq, Debug)
priv struct WbWorkflowOutput {
  order_id : String
  ok : Bool
}

///|
test "generated string enums implement to_string() and Show" {
  assert_eq(InstanceStatusStatus::Running.to_string(), "running")
  assert_eq(
    InstanceStatusStatus::WaitingForPause.to_string(),
    "waitingForPause",
  )
  assert_eq(InstanceStatusStatus::Other("custom").to_string(), "custom")
  assert_eq("\{InstanceStatusStatus::Complete}", "complete")
  assert_eq(QueueContentType::Json.to_string(), "json")
  assert_eq(QueueContentType::Unknown("cbor").to_string(), "cbor")
  assert_eq("\{BrowserRunCloseSessionStatus::Closed}", "closed")
}

///|
test "InstanceStatus output_json, output_as, error_json, and to_json" {
  let ok_status = InstanceStatus::from_js_value(
    json_to_js_value({
      "status": "complete",
      "output": { "order_id": "ord-1", "ok": true },
    }),
  )
  assert_eq(
    ok_status.output_json(),
    Some(({ "order_id": "ord-1", "ok": true } : Json)),
  )
  let decoded : WbWorkflowOutput? = ok_status.output_as()
  assert_eq(decoded, Some({ order_id: "ord-1", ok: true, }))
  assert_eq(ok_status.error_json(), None)
  assert_eq(
    ok_status.to_json(),
    (
      { "status": "complete", "output": { "order_id": "ord-1", "ok": true } } :
      Json),
  )

  let err_status = InstanceStatus::from_js_value(
    json_to_js_value({
      "status": "errored",
      "error": { "name": "Error", "message": "boom" },
    }),
  )
  assert_eq(err_status.output_json(), None)
  assert_eq(
    err_status.error_json(),
    Some(({ "name": "Error", "message": "boom" } : Json)),
  )
  assert_eq(
    err_status.to_json(),
    (
      { "status": "errored", "error": { "name": "Error", "message": "boom" } } :
      Json),
  )
}

///|
test "HeadersInput, JsInput, VectorizeReturnMetadata, and AnalyticsDataInput option traits" {
  // HeadersInput via Map, Array pairs, Headers, and JsValue
  let h_map = Headers::from({ "x-one": "1", "x-two": "2" })
  assert_eq(h_map.get("x-one"), Some("1"))
  assert_eq(h_map.get("x-two"), Some("2"))

  let dup_pairs : Array[(String, String)] = [
    ("set-cookie", "a=1; Path=/"),
    ("set-cookie", "b=2; HttpOnly"),
  ]
  let resp_init = ResponseInit::new(status=200, headers=dup_pairs)
  let resp = Response::new(body=js_from_string("ok"), init=resp_init)
  assert_eq(resp.headers().get_set_cookie(), ["a=1; Path=/", "b=2; HttpOnly"])

  let req_init = RequestInit::new(method_="POST", headers={ "x-req": "yes" })
  let req = Request::new(js_from_string("https://example.com/"), init=req_init)
  assert_eq(req.headers().get("x-req"), Some("yes"))

  // JsInput + VectorizeReturnMetadata
  let kv_opts = KVNamespacePutOptions::new(expiration_ttl=60, metadata={
    "version": 2,
  }).to_js_value()
  assert_eq(
    js_to_json_lossy(js_object_get(kv_opts, "metadata")),
    ({ "version": 2 } : Json),
  )

  let wf_opts = WorkflowInstanceCreateOptions::new(id="wf-9", params={
    "count": 3,
  }).to_js_value()
  assert_eq(
    js_to_json_lossy(js_object_get(wf_opts, "params")),
    ({ "count": 3 } : Json),
  )

  let vec_opts = VectorizeQueryOptions::new(top_k=4, return_metadata=All, filter={
    "kind": "doc",
  }).to_js_value()
  assert_eq(js_as_string(js_object_get(vec_opts, "returnMetadata")), "all")
  assert_eq(
    js_to_json_lossy(js_object_get(vec_opts, "filter")),
    ({ "kind": "doc" } : Json),
  )

  let vec_indexed = VectorizeQueryOptions::new(return_metadata=Indexed).to_js_value()
  assert_eq(
    js_as_string(js_object_get(vec_indexed, "returnMetadata")),
    "indexed",
  )

  let vec_none = VectorizeQueryOptions::new(return_metadata=None).to_js_value()
  assert_eq(js_as_bool(js_object_get(vec_none, "returnMetadata")), false)

  let vec_item = VectorizeVector::new(id="v-1", values=[0.5, 0.5], metadata={
    "title": "hi",
  }).to_js_value()
  assert_eq(
    js_to_json_lossy(js_object_get(vec_item, "metadata")),
    ({ "title": "hi" } : Json),
  )

  // AnalyticsDataInput (String, Bytes, None)
  let dp = AnalyticsEngineDataPoint::new(
    indexes=["idx-a", (None : String?)],
    doubles=[1.5],
    blobs=["blob-a", b"\x01\x02"],
  ).to_js_value()
  let idx_arr = js_object_get(dp, "indexes")
  assert_eq(js_as_string(js_array_get(idx_arr, 0)), "idx-a")
  assert_true(js_is_nullish(js_array_get(idx_arr, 1)))
  let blobs_arr = js_object_get(dp, "blobs")
  assert_eq(js_as_string(js_array_get(blobs_arr, 0)), "blob-a")
  assert_eq(js_as_bytes(js_array_get(blobs_arr, 1)), b"\x01\x02")
}

///|
extern "js" fn test_make_mock_workflow_capture() -> JsValue =
  #| () => {
  #|   const calls = [];
  #|   return {
  #|     calls,
  #|     async create(options) {
  #|       calls.push(options);
  #|       return { id: options && options.id ? options.id : "auto-id" };
  #|     },
  #|   };
  #| }

///|
async test "Workflow::create_value serializes ToJson params without json_to_js" {
  let raw_wf = test_make_mock_workflow_capture()
  let wf = Workflow::from_js_value(raw_wf)
  let inst = wf.create_value(
    ({ order_id: "ord-7", ok: true, } : WbWorkflowOutput),
    id="wf-ord-7",
  )
  assert_eq(inst.id(), "wf-ord-7")
  let calls = js_object_get(raw_wf, "calls")
  assert_eq(
    js_to_json_lossy(js_array_get(calls, 0)),
    ({ "id": "wf-ord-7", "params": { "order_id": "ord-7", "ok": true } } : Json),
  )
}

///|
async test "SqlQuery::validate catches interpolations in single quotes and comments while allowing escaped quotes and comment apostrophes" {
  let term = "moon"
  let id = 7

  // 1. Single-quote interpolation fails with clear guidance
  let q_like = SqlQuery::new()
  q_like <+ "SELECT id, name FROM users WHERE title LIKE '%\{term}%'"
  let like_err : Ref[String?] = { val: None, }
  let _ = try {
    q_like.validate()
    ()
  } catch {
    CfError(msg, ..) => like_err.val = Some(msg)
  }
  match like_err.val {
    Some(msg) => {
      assert_true(msg.contains("single quotes"))
      assert_true(msg.contains("LIKE"))
      assert_true(msg.contains("pattern"))
    }
    None => fail("expected CfError for interpolation inside single quotes")
  }

  // Same rejection through D1 helpers
  let db = D1Database::from_js_value(test_make_mock_d1())
  let d1_prep_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = db.prepare_query(q_like)
    ()
  } catch {
    CfError(msg, ..) => d1_prep_err.val = Some(msg)
  }
  assert_true(d1_prep_err.val.unwrap_or("").contains("single quotes"))

  let d1_query_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = db.query(q_like)
    ()
  } catch {
    CfError(msg, ..) => d1_query_err.val = Some(msg)
  }
  assert_true(d1_query_err.val.unwrap_or("").contains("single quotes"))

  let d1_query_as_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ : Array[TestRecord] = db.query_as(q_like)
    ()
  } catch {
    err => d1_query_as_err.val = Some("\{err}")
  }
  assert_true(d1_query_as_err.val.unwrap_or("").contains("single quotes"))

  let d1_first_as_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ : TestRecord? = db.first_as(q_like)
    ()
  } catch {
    err => d1_first_as_err.val = Some("\{err}")
  }
  assert_true(d1_first_as_err.val.unwrap_or("").contains("single quotes"))

  let d1_run_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = db.run_query(q_like)
    ()
  } catch {
    CfError(msg, ..) => d1_run_err.val = Some(msg)
  }
  assert_true(d1_run_err.val.unwrap_or("").contains("single quotes"))

  // 2. write_in inside single quotes fails (both non-empty and empty)
  let q_in = SqlQuery::new()
  q_in <+ "SELECT id FROM users WHERE id IN ('\{q => q.write_in([1, 2])}')"
  let in_err : Ref[Bool] = { val: false, }
  let _ = try {
    q_in.validate()
    ()
  } catch {
    CfError(_, ..) => in_err.val = true
  }
  assert_true(in_err.val)

  let q_in_empty = SqlQuery::new()
  let empty_ids : Array[Int32] = []
  q_in_empty <+
    "SELECT id FROM users WHERE id IN ('\{q => q.write_in(empty_ids)}')"
  let in_empty_err : Ref[Bool] = { val: false, }
  let _ = try {
    q_in_empty.validate()
    ()
  } catch {
    CfError(_, ..) => in_empty_err.val = true
  }
  assert_true(in_empty_err.val)

  // 3. Escaped single quotes stay balanced
  let q_escaped = SqlQuery::new()
  q_escaped <+
    "SELECT id, name FROM users WHERE name = 'O''Brien' AND id = \{id}"
  q_escaped.validate()
  let _ = db.prepare_query(q_escaped)

  // 4. Apostrophes inside line and block comments do NOT toggle quote state
  let q_line_comment_ok = SqlQuery::new()
  q_line_comment_ok <+
    "SELECT id, name FROM users -- user's rows\nWHERE id = \{id}"
  q_line_comment_ok.validate()
  let _ = db.prepare_query(q_line_comment_ok)

  let q_block_comment_ok = SqlQuery::new()
  q_block_comment_ok <+
    "SELECT id, name FROM users /* user's rows */ WHERE id = \{id}"
  q_block_comment_ok.validate()
  let _ = db.prepare_query(q_block_comment_ok)

  // 5. Comment delimiters inside single quotes do NOT start comments
  let q_delim_in_str = SqlQuery::new()
  q_delim_in_str <+
    "SELECT id, name FROM users WHERE url = 'https://a--b/*c*/' AND id = \{id}"
  q_delim_in_str.validate()

  // 6. Interpolation inside line or block comments raises CfError
  let q_in_line_comment = SqlQuery::new()
  q_in_line_comment <+ "SELECT id FROM users -- \{id}"
  let line_err : Ref[String?] = { val: None, }
  let _ = try {
    q_in_line_comment.validate()
    ()
  } catch {
    CfError(msg, ..) => line_err.val = Some(msg)
  }
  assert_true(line_err.val.unwrap_or("").contains("line comment"))

  let q_in_block_comment = SqlQuery::new()
  q_in_block_comment <+ "SELECT id FROM users /* \{id} */"
  let block_err : Ref[String?] = { val: None, }
  let _ = try {
    q_in_block_comment.validate()
    ()
  } catch {
    CfError(msg, ..) => block_err.val = Some(msg)
  }
  assert_true(block_err.val.unwrap_or("").contains("block comment"))

  // 7. append propagates invalid_reason and tracks open quote/comment state
  let q_base = SqlQuery::new()
  q_base <+ "SELECT id FROM users WHERE 1 = 1 "
  q_base.append(q_like)
  let append_invalid : Ref[Bool] = { val: false, }
  let _ = try {
    q_base.validate()
    ()
  } catch {
    CfError(_, ..) => append_invalid.val = true
  }
  assert_true(append_invalid.val)

  let q_open_quote = SqlQuery::new()
  q_open_quote.write_raw("SELECT id FROM users WHERE title LIKE '%")
  let q_part = SqlQuery::new()
  q_part <+ "\{term}"
  q_open_quote.append(q_part)
  let append_into_quote : Ref[String?] = { val: None, }
  let _ = try {
    q_open_quote.validate()
    ()
  } catch {
    CfError(msg, ..) => append_into_quote.val = Some(msg)
  }
  assert_true(append_into_quote.val.unwrap_or("").contains("single quotes"))
}

///|
extern "js" fn test_make_method_trait_mocks() -> JsValue =
  #| () => {
  #|   const calls = [];
  #|   return {
  #|     calls,
  #|     span: {
  #|       setAttributes(attrs) { calls.push(["setAttributes", attrs]); return this; },
  #|       recordException(ex) { calls.push(["recordException", ex]); },
  #|     },
  #|     browser: {
  #|       async quickAction(action, opts) {
  #|         calls.push(["quickAction", action, opts]);
  #|         return new Response("ok", { status: 200 });
  #|       },
  #|     },
  #|     repo: {
  #|       async readFile(args) {
  #|         calls.push(["readFile", args]);
  #|         return new Blob(["hello"], { type: "text/plain" });
  #|       },
  #|     },
  #|     pipeline: {
  #|       async send(records) { calls.push(["send", records]); },
  #|     },
  #|     analytics: {
  #|       writeDataPoint(ev) { calls.push(["writeDataPoint", ev]); },
  #|     },
  #|     media: {
  #|       transform(t) {
  #|         calls.push(["media.transform", t]);
  #|         return {
  #|           output(o) {
  #|             calls.push(["media.output", o]);
  #|             return { contentType() { return "image/jpeg"; } };
  #|           },
  #|         };
  #|       },
  #|     },
  #|     hyperdrive: {
  #|       host: "pg.internal",
  #|       port: 5432,
  #|       database: "app",
  #|     },
  #|   };
  #| }

///|
async test "CryptoAlgorithm on SubtleCrypto + JsInput methods + positional Media/Analytics + Hyperdrive::port Int" {
  // Real Web Crypto subtle digest + HMAC sign/verify using String and Map/Json CryptoAlgorithm
  let subtle = crypto().subtle()
  let payload = js_from_bytes(b"moonflare-crypto")
  let digest = subtle.digest("SHA-256", payload)
  assert_eq(digest.length(), 32)
  let digest_obj = subtle.digest({ "name": "SHA-256" }, payload)
  assert_eq(digest, digest_obj)

  let key = subtle.import_key(
    "raw",
    js_from_bytes(b"super-secret-hmac-key"),
    ({ "name": "HMAC", "hash": "SHA-256" } : Json),
    false,
    ["sign", "verify"],
  )
  let sig = subtle.sign("HMAC", key, payload)
  let ok = subtle.verify("HMAC", key, js_from_bytes(sig), payload)
  assert_eq(ok, true)

  // JsInput methods + positional Media/Analytics + Hyperdrive::port() -> Int
  let m = test_make_method_trait_mocks()
  let span = Span::from_js_value(js_object_get(m, "span"))
  span
  ..set_attributes({ "http.method": "GET", "env": "prod" })
  .record_exception("timeout")

  let browser = BrowserRun::from_js_value(js_object_get(m, "browser"))
  let shot = browser.quick_action("screenshot", { "url": "https://example.com" })
  assert_eq(shot.status(), 200)

  let repo = ArtifactsRepo::from_js_value(js_object_get(m, "repo"))
  let blob = repo.read_file({ "ref": "main", "path": "README.md" })
  assert_true(blob is Some(_))

  let pipeline = Pipeline::from_js_value(js_object_get(m, "pipeline"))
  pipeline.send([{ "event": "click", "page": "home" }])

  let ae = AnalyticsEngineDataset::from_js_value(js_object_get(m, "analytics"))
  ae.write_data_point(
    AnalyticsEngineDataPoint::new(blobs=["evt"], doubles=[1.0]),
  )

  let media = MediaTransformer::from_js_value(js_object_get(m, "media"))
  let out = media
    .transform(MediaTransformationInputOptions::new(width=320, fit=Cover))
    .output(MediaTransformationOutputOptions::new(mode=Frame, format=Jpg))
  assert_eq(out.content_type(), "image/jpeg")

  let hd = Hyperdrive::from_js_value(js_object_get(m, "hyperdrive"))
  let port : Int32 = hd.port()
  assert_eq(port, 5432)

  let recorded = js_to_json_lossy(js_object_get(m, "calls"))
  assert_eq(
    recorded,
    (
      [
        ["setAttributes", { "http.method": "GET", "env": "prod" }],
        ["recordException", "timeout"],
        ["quickAction", "screenshot", { "url": "https://example.com" }],
        ["readFile", { "ref": "main", "path": "README.md" }],
        ["send", [{ "event": "click", "page": "home" }]],
        ["writeDataPoint", { "blobs": ["evt"], "doubles": [1] }],
        ["media.transform", { "width": 320, "fit": "cover" }],
        ["media.output", { "mode": "frame", "format": "jpg" }],
      ] : Json),
  )
}

///|
#derive(FromJson, Eq, Debug)
priv struct WbNestedMeta {
  note : String?
  flags : Int64
  active : Bool
}

///|
#derive(FromJson, Eq, Debug)
priv struct WbSqlFullRow {
  id : Int64
  count : UInt64
  enabled : Bool
  archived : Bool
  opt_ts : Int64?
  opt_flag : Bool?
  opt_text : String?
  meta : WbNestedMeta
  tags : Array[String?]
}

///|
test "decode_sql_row coerces Int64, UInt64, 0/1 Bool, and strips nested nulls" {
  let row : Json = {
    "id": 9007199254740991.0,
    "count": 42,
    "enabled": 1,
    "archived": 0,
    "opt_ts": 123456,
    "opt_flag": 1,
    "opt_text": null,
    "meta": { "note": null, "flags": 7, "active": 1 },
    "tags": [["a"], null, ["b"]],
  }
  let decoded : WbSqlFullRow = decode_sql_row(row)
  assert_eq(decoded, {
    id: 9007199254740991L,
    count: 42UL,
    enabled: true,
    archived: false,
    opt_ts: Some(123456L),
    opt_flag: Some(true),
    opt_text: None,
    meta: { note: None, flags: 7L, active: true, },
    tags: [Some("a"), None, Some("b")],
  })

  // Non-boolean number (2) for Bool must still raise JsonDecodeError
  let bad_bool : Result[WbSqlFullRow, @json.JsonDecodeError] = Ok(
    decode_sql_row({
      "id": 1,
      "count": 1,
      "enabled": 2,
      "archived": 0,
      "meta": { "flags": 0, "active": 0 },
      "tags": [],
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_bool is Err(_))

  // Unsafe number (> 2^53 - 1) for Int64 must still raise JsonDecodeError
  let bad_int64 : Result[WbSqlFullRow, @json.JsonDecodeError] = Ok(
    decode_sql_row({
      "id": 9007199254740992.0,
      "count": 1,
      "enabled": 1,
      "archived": 0,
      "meta": { "flags": 0, "active": 0 },
      "tags": [],
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_int64 is Err(_))

  // Negative number for UInt64 must still raise JsonDecodeError
  let bad_uint64 : Result[WbSqlFullRow, @json.JsonDecodeError] = Ok(
    decode_sql_row({
      "id": 1,
      "count": -1,
      "enabled": 1,
      "archived": 0,
      "meta": { "flags": 0, "active": 0 },
      "tags": [],
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_uint64 is Err(_))

  // Missing required field still raises JsonDecodeError
  let bad_missing : Result[WbSqlFullRow, @json.JsonDecodeError] = Ok(
    decode_sql_row({ "id": 1 }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_missing is Err(_))
}

///|
test "SafeInt64 JSON and ToSqlValue codecs" {
  let small : SafeInt64 = @json.from_json((42 : Json))
  assert_eq(small, SafeInt64(42L))
  assert_eq(ToJson::to_json(small), (42 : Json))
  assert_eq(ToSqlValue::to_sql_value(small), SqlValue::Int(42L))

  let from_str : SafeInt64 = @json.from_json(("9223372036854775807" : Json))
  assert_eq(from_str, SafeInt64(9223372036854775807L))
  assert_eq(ToJson::to_json(from_str), ("9223372036854775807" : Json))

  let neg_big : SafeInt64 = @json.from_json(("-9007199254740992" : Json))
  assert_eq(neg_big, SafeInt64(-9007199254740992L))
  assert_eq(ToJson::to_json(neg_big), ("-9007199254740992" : Json))

  let max_safe : SafeInt64 = @json.from_json((9007199254740991.0 : Json))
  assert_eq(max_safe, SafeInt64(9007199254740991L))
  assert_eq(ToJson::to_json(max_safe), (9007199254740991.0 : Json))

  let bad_unsafe : Result[SafeInt64, @json.JsonDecodeError] = Ok(
    @json.from_json((9007199254740992.0 : Json)),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_unsafe is Err(_))

  let bad_float : Result[SafeInt64, @json.JsonDecodeError] = Ok(
    @json.from_json((1.5 : Json)),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_float is Err(_))
}

///|
test "VectorizeIndexInfo::from_js_value handles null, ISO string, number, and UUID" {
  let empty = VectorizeIndexInfo::from_js_value(
    json_to_js_value({
      "vectorCount": 0,
      "dimensions": 768,
      "processedUpToDatetime": null,
      "processedUpToMutation": null,
    }),
  )
  assert_eq(empty.vector_count, 0.0)
  assert_eq(empty.dimensions, 768)
  assert_eq(empty.processed_up_to_datetime, None)
  assert_eq(empty.processed_up_to_mutation, None)

  let iso = VectorizeIndexInfo::from_js_value(
    json_to_js_value({
      "vectorCount": 42,
      "dimensions": 1536,
      "processedUpToDatetime": "2026-12-01T12:34:56.789Z",
      "processedUpToMutation": "550e8400-e29b-41d4-a716-446655440000",
    }),
  )
  assert_eq(iso.vector_count, 42.0)
  assert_eq(iso.dimensions, 1536)
  assert_eq(iso.processed_up_to_datetime, Some("2026-12-01T12:34:56.789Z"))
  assert_eq(
    iso.processed_up_to_mutation,
    Some("550e8400-e29b-41d4-a716-446655440000"),
  )

  let num_ts = VectorizeIndexInfo::from_js_value(
    json_to_js_value({
      "vectorCount": 10,
      "dimensions": 384,
      "processedUpToDatetime": 1735689600000.0,
      "processedUpToMutation": "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d",
    }),
  )
  assert_eq(num_ts.processed_up_to_datetime, Some("1735689600000"))
  assert_eq(
    num_ts.processed_up_to_mutation,
    Some("a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"),
  )
}

///|
extern "js" fn test_resolve_next_tick() -> JsPromise =
  #| () => new Promise((resolve) => queueMicrotask(() => resolve(undefined)))

///|
async test "Tracing::start_active_span_async returns Promise and ends span after settle" {
  let tr_raw = test_make_mock_tracing()
  let tr = Tracing::from_js_value(tr_raw)

  let val = tr.start_active_span_async("rpc.ok", async fn(span) {
    span.set_attr("k", "v")
    assert_eq(js_as_bool(js_object_get(span.as_js_value(), "ended")), false)
    let _ = await_promise(test_resolve_next_tick())
    // Still open while async body is executing
    assert_eq(js_as_bool(js_object_get(span.as_js_value(), "ended")), false)
    99
  })
  assert_eq(val, 99)

  // Error path must still end the span once and preserve original error
  let err_res : Result[Unit, Error] = Ok(
    tr.start_active_span_async("rpc.fail", async fn(span) {
      let _ = await_promise(test_resolve_next_tick())
      assert_eq(js_as_bool(js_object_get(span.as_js_value(), "ended")), false)
      raise CfError::from_message("boom")
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(err_res is Err(_))

  let enter_val = tr.enter_span_async("rpc.enter", async fn(_span) {
    let _ = await_promise(test_resolve_next_tick())
    "entered"
  })
  assert_eq(enter_val, "entered")

  let promises = js_object_get(tr_raw, "returnedPromises")
  assert_eq(js_array_length(promises), 3)
  assert_eq(js_as_string(js_array_get(promises, 0)), "startActive:rpc.ok")
  assert_eq(js_as_string(js_array_get(promises, 1)), "startActive:rpc.fail")
  assert_eq(js_as_string(js_array_get(promises, 2)), "enter:rpc.enter")

  let spans = js_object_get(tr_raw, "spans")
  assert_eq(js_array_length(spans), 3)
  assert_eq(js_as_bool(js_object_get(js_array_get(spans, 0), "ended")), true)
  assert_eq(js_as_int(js_object_get(js_array_get(spans, 0), "endCount")), 1)
  assert_eq(
    js_as_string(
      js_object_get(js_object_get(js_array_get(spans, 0), "attrs"), "k"),
    ),
    "v",
  )
  assert_eq(js_as_bool(js_object_get(js_array_get(spans, 1), "ended")), true)
  assert_eq(js_as_int(js_object_get(js_array_get(spans, 1), "endCount")), 1)
  assert_eq(js_as_bool(js_object_get(js_array_get(spans, 2), "ended")), true)
  assert_eq(js_as_int(js_object_get(js_array_get(spans, 2), "endCount")), 1)
}

///|
extern "js" fn test_mutate_buffer(buf : JsValue) -> Unit =
  #| (buf) => { if (buf && buf.length > 0) buf[0] = 0xff; }

///|
async test "Wave 2A-1: WebCrypto BufferSource, timing_safe_equal, random_bytes, and typed params" {
  let c = crypto()
  let subtle = c.subtle()

  // BufferSource copies Bytes/BytesView so JS mutation never alters immutable Bytes
  let src : Bytes = b"hello-world"
  let js_copy = BufferSource::to_js_buffer(src)
  test_mutate_buffer(js_copy)
  assert_eq(src[0], b'h')
  let view : BytesView = src[0:5]
  let view_copy = BufferSource::to_js_buffer(view)
  test_mutate_buffer(view_copy)
  assert_eq(src[0], b'h')

  // Bytes & BytesView accepted directly on digest, import_key, sign, verify
  let d_bytes = subtle.digest("SHA-256", src)
  let d_view = subtle.digest("SHA-256", src[:])
  assert_eq(d_bytes, d_view)

  let hmac_key = subtle.import_key(
    "raw",
    b"super-secret-key",
    ({ "name": "HMAC", "hash": "SHA-256" } : Json),
    false,
    ["sign", "verify"],
  )
  let sig = subtle.sign("HMAC", hmac_key, src)
  assert_eq(subtle.verify("HMAC", hmac_key, sig, src[:]), true)

  // timing_safe_equal returns false on differing lengths instead of throwing RangeError
  // (Install Node-compatible mock only if runtime SubtleCrypto lacks timingSafeEqual)
  let tse_mock = test_make_timing_safe_equal_mock()
  assert_eq(tse_mock.timing_safe_equal(b"abc", b"abc"), true)
  assert_eq(tse_mock.timing_safe_equal(b"abc", b"abd"), false)
  assert_eq(tse_mock.timing_safe_equal(b"abc", b"abcd"), false)
  assert_eq(tse_mock.timing_safe_equal(b"short", b"longer-slice"[0:5]), false)
  assert_eq(tse_mock.timing_safe_equal(b"longe", b"longer-slice"[0:5]), true)

  // Crypto::random_bytes (including 0 and > 65536 chunking)
  assert_eq(c.random_bytes(0).length(), 0)
  assert_eq(c.random_bytes(32).length(), 32)
  assert_eq(c.random_bytes(70000).length(), 70000)
  let neg_res : Result[Bytes, CfError] = Ok(c.random_bytes(-1)) catch {
    e => Err(e)
  }
  assert_true(neg_res is Err(_))

  // Typed AesGcmParams round-trip (encrypt / decrypt)
  let aes_key = CryptoKey::from_js_value(
    subtle.generate_key(({ "name": "AES-GCM", "length": 256 } : Json), false, [
      "encrypt", "decrypt",
    ]),
  )
  let iv = c.random_bytes(12)
  let aes_params = AesGcmParams::new(
    iv~,
    additional_data=b"aad-v1",
    tag_length=128,
  )
  let ct = subtle.encrypt(aes_params, aes_key, b"secret-message")
  let pt = subtle.decrypt(aes_params, aes_key, ct)
  assert_eq(pt, b"secret-message")

  // Typed Pbkdf2Params
  let pbkdf2_key = subtle.import_key("raw", b"password", "PBKDF2", false, [
    "deriveBits",
  ])
  let pbkdf2_bits = subtle.derive_bits(
    Pbkdf2Params::new(salt=b"salt-1234", iterations=1000, hash="SHA-256"),
    pbkdf2_key,
    length=256,
  )
  assert_eq(pbkdf2_bits.length(), 32)

  // Typed HkdfParams
  let hkdf_key = subtle.import_key("raw", b"ikm-material", "HKDF", false, [
    "deriveBits",
  ])
  let hkdf_bits = subtle.derive_bits(
    HkdfParams::new(hash="SHA-256", salt=b"hkdf-salt", info=b"ctx"),
    hkdf_key,
    length=256,
  )
  assert_eq(hkdf_bits.length(), 32)
}

///|
extern "js" fn test_make_timing_safe_equal_mock() -> SubtleCrypto =
  #| () => ({
  #|   timingSafeEqual(a, b) {
  #|     const ua = a instanceof Uint8Array ? a : new Uint8Array(a);
  #|     const ub = b instanceof Uint8Array ? b : new Uint8Array(b);
  #|     if (ua.byteLength !== ub.byteLength) {
  #|       throw new RangeError("Input buffers must have the same byte length");
  #|     }
  #|     let diff = 0;
  #|     for (let i = 0; i < ua.byteLength; i++) diff |= ua[i] ^ ub[i];
  #|     return diff === 0;
  #|   },
  #| })

///|
test "Wave 2A-1: hex, base64, base64url, parse_int64, and Utf8StreamDecoder" {
  let raw : Bytes = b"\x00\x0f\xde\xad\xbe\xef\xfb\xff"
  assert_eq(encode_hex(b""), "")
  assert_eq(encode_hex(raw), "000fdeadbeeffbff")
  assert_eq(decode_hex(""), Some(b""))
  assert_eq(decode_hex("000FDEADBEEFFBFF"), Some(raw))
  assert_eq(decode_hex("abc"), None)
  assert_eq(decode_hex("zz"), None)

  assert_eq(encode_base64(b""), "")
  let b64 = encode_base64(raw)
  assert_eq(decode_base64(b64), raw)
  assert_eq(decode_base64(""), b"")
  let bad_b64 : Result[Bytes, CfError] = Ok(decode_base64("!!!")) catch {
    e => Err(e)
  }
  assert_true(bad_b64 is Err(_))

  let b64u = encode_base64url(raw)
  assert_false(b64u.contains("="))
  assert_false(b64u.contains("+"))
  assert_false(b64u.contains("/"))
  assert_eq(decode_base64url(b64u), raw)
  assert_eq(decode_base64url(b64u + "="), raw)
  let bad_b64u_char : Result[Bytes, CfError] = Ok(decode_base64url("ab+c")) catch {
    e => Err(e)
  }
  assert_true(bad_b64u_char is Err(_))
  let bad_b64u_len : Result[Bytes, CfError] = Ok(decode_base64url("a")) catch {
    e => Err(e)
  }
  assert_true(bad_b64u_len is Err(_))

  assert_eq(parse_int64("  42  "), Some(42L))
  assert_eq(parse_int64("-9223372036854775808"), Some(-9223372036854775808L))
  assert_eq(parse_int64("9223372036854775807"), Some(9223372036854775807L))
  assert_eq(parse_int64("9223372036854775808"), None)
  assert_eq(parse_int64(""), None)
  assert_eq(parse_int64("12x"), None)

  // Streaming UTF-8 decoder handles multi-byte emoji split across chunk boundaries
  let emoji_bytes = encode_utf8("hi 🚀!")
  let dec = Utf8StreamDecoder::new()
  let part1 = dec.decode(emoji_bytes[0:5].to_owned())
  let part2 = dec.decode(emoji_bytes[5:].to_owned())
  let tail = dec.flush()
  assert_eq(part1 + part2 + tail, "hi 🚀!")
}

///|
test "Wave 2A-1: SqlValue Bool/Json and PG-aware SqlQuery::scan_sql" {
  let b_val = SqlValue::Bool(true)
  assert_eq(b_val.as_bool(), Some(true))
  assert_eq(SqlValue::Int(1L).as_bool(), None)
  assert_eq(b_val.to_json(), Json::boolean(true))
  assert_eq(js_as_double(sql_value_to_js(SqlValue::Bool(true))), 1.0)
  assert_eq(js_as_double(sql_value_to_js(SqlValue::Bool(false))), 0.0)

  let j_obj : Json = { "ok": true, "n": 3 }
  let j_val = SqlValue::Json(j_obj)
  assert_eq(j_val.as_json(), Some(j_obj))
  assert_eq(SqlValue::Text("{}").as_json(), None)
  assert_eq(j_val.to_json(), j_obj)
  assert_eq(js_as_string(sql_value_to_js(j_val)), j_obj.stringify())

  // PG E'...' backslash escapes and $$...$$ / $tag$...$tag$ dollar quotes
  let q_ok = SqlQuery::new()
  q_ok <+
    $|SELECT E'it\\'s fine \\\\', 'can''t break', $$has 'quote' inside$$, $tag$nested $$ 'x' $tag$, $1
    $|/* outer /* nested */ still comment */
    $|WHERE id = \{42}
  q_ok.validate()
  assert_eq(q_ok.params(), [SqlValue::Int(42L)])

  // Interpolation inside E'...' is rejected
  let q_bad_e = SqlQuery::new()
  q_bad_e <+ "SELECT E'bad \\' \{1}'"
  let e_err : Result[Unit, CfError] = Ok(q_bad_e.validate()) catch {
    e => Err(e)
  }
  assert_true(e_err is Err(_))

  // Interpolation inside $$...$$ is rejected
  let q_bad_dollar = SqlQuery::new()
  q_bad_dollar <+ "SELECT $$bad \{1}$$"
  let d_err : Result[Unit, CfError] = Ok(q_bad_dollar.validate()) catch {
    e => Err(e)
  }
  assert_true(d_err is Err(_))

  // Identifier ending in 'e' followed by normal quote must NOT enter E'...' escape mode
  let q_ident = SqlQuery::new()
  q_ident <+ "SELECT name'\\' WHERE id = \{7}"
  q_ident.validate()
  assert_eq(q_ident.params(), [SqlValue::Int(7L)])

  // Standalone E'...' MUST enter escape mode so \' does not close the literal
  let q_escape = SqlQuery::new()
  q_escape <+ "SELECT E'\\' WHERE id = \{7}"
  let esc_err : Result[Unit, CfError] = Ok(q_escape.validate()) catch {
    e => Err(e)
  }
  assert_true(esc_err is Err(_))
}

///|
extern "js" fn test_with_no_cf_workers(run : () -> Unit) -> Unit =
  #| (run) => {
  #|   const prev = globalThis.__mf_cf_workers;
  #|   delete globalThis.__mf_cf_workers;
  #|   try { run(); }
  #|   finally { if (prev !== undefined) globalThis.__mf_cf_workers = prev; }
  #| }

///|
extern "js" fn test_make_throwing_span() -> Span =
  #| () => ({
  #|   get isTraced() { return true; },
  #|   setAttribute() { throw new Error("attr boom"); },
  #|   setAttributes() { throw new Error("attrs boom"); },
  #|   setStatus() { throw new Error("status boom"); },
  #|   recordException() { throw new Error("exc boom"); },
  #|   addEvent() { throw new Error("event boom"); },
  #|   end() { throw new Error("end boom"); },
  #| })

///|
test "Wave 2A-1: infallible no-op tracing() and error-swallowing Span methods" {
  let err_ref : Ref[Error?] = { val: None, }
  test_with_no_cf_workers(fn() {
    let inner : Result[Unit, Error] = Ok(
      {
        let tr = tracing() catch { _ => abort("tracing() must not throw") }
        assert_true(tr.get_active_span() is None)
        let span = tr.start_span("noop")
        assert_eq(span.is_traced(), false)
        span.set_attr("k", "v") catch {
          _ => ()
        }
        span.set_attributes({ "a": 1 }) catch {
          _ => ()
        }
        span.set_status({ code: Ok, message: None, }) catch {
          _ => ()
        }
        span.record_exception("err") catch {
          _ => ()
        }
        span.add_event("evt", attributes={ "x": true })
        span.end() catch {
          _ => ()
        }
        let out = tr.enter_span("op", fn(s) raise {
          s.set_attr("hello", "world")
          42
        }) catch {
          _ => abort("no-op enter_span must not throw")
        }
        assert_eq(out, 42)
      },
    ) catch {
      e => Err(e)
    }
    match inner {
      Ok(_) => ()
      Err(e) => err_ref.val = Some(e)
    }
  })
  match err_ref.val {
    Some(e) => raise e
    None => ()
  }

  // Even a throwing JS Span must never propagate errors from telemetry mutators
  let bad = test_make_throwing_span()
  bad.set_attr("k", "v")
  bad.set_attributes({ "a": 1 })
  bad.set_status({ code: Error, message: Some("x"), })
  bad.record_exception("boom")
  bad.add_event("evt", attributes={ "y": 2 })
  bad.end()
}

///|
test "Wave 2A-1: StructuredValue typed accessors and to_json" {
  let obj : StructuredValue = StructuredValue::Object(
    Map([
      ("s", StructuredValue::String("hi")),
      ("n", StructuredValue::Number(3.5)),
      ("safe", StructuredValue::Number(42.0)),
      ("unsafe", StructuredValue::Number(9007199254740993.0)),
      ("bi", StructuredValue::BigInt(BigInt::from_int64(1234567890123456789L))),
      ("b", StructuredValue::Bool(true)),
      ("d", StructuredValue::Date(1700000000000L)),
      ("raw", StructuredValue::Bytes(b"\x01\x02")),
      ("arr", StructuredValue::Array([StructuredValue::Number(1.0)])),
    ]),
  )
  assert_eq(obj.get_string("s"), Some("hi"))
  assert_eq(obj.get_number("n"), Some(3.5))
  assert_eq(obj.get_int64("safe"), Some(42L))
  assert_eq(obj.get_int64("unsafe"), None)
  assert_eq(obj.get_int64("bi"), Some(1234567890123456789L))
  assert_eq(obj.get_int64("d"), Some(1700000000000L))
  assert_eq(obj.get_bool("b"), Some(true))
  assert_eq(obj.get_date("d"), Some(1700000000000L))
  assert_eq(obj.get_bytes("raw"), Some(b"\x01\x02"))
  assert_true(obj.get("arr").bind(fn(v) { v.as_array() }) is Some(_))
  assert_true(obj.as_object() is Some(_))
  assert_eq(StructuredValue::String("x").as_string(), Some("x"))
  assert_eq(StructuredValue::Number(2.0).as_number(), Some(2.0))
  assert_eq(StructuredValue::Bool(false).as_bool(), Some(false))
  assert_eq(StructuredValue::Bytes(b"z").as_bytes(), Some(b"z"))
  assert_eq(StructuredValue::Number(1.0 / 0.0).to_json(), Json::null())
  let j = obj.to_json()
  guard j is Object(m) else { fail("expected object json") }
  assert_eq(m.get("s"), Some(Json::string("hi")))
  assert_eq(m.get("bi"), Some(Json::string("1234567890123456789")))
  assert_eq(
    m.get("raw"),
    Some(Json::array([Json::number(1.0), Json::number(2.0)])),
  )
}

///|
#derive(FromJson, Eq, Debug)
struct Wave2Meta {
  tag : String
  score : Int32
}

///|
extern "js" fn test_make_wave2_mocks() -> JsValue =
  #| () => {
  #|   const last = {};
  #|   const makeStmt = (sql) => ({
  #|     sql,
  #|     params: [],
  #|     bind(...vals) { this.params = vals; return this; },
  #|     async all() {
  #|       last.sessionAll = { sql, params: this.params };
  #|       return {
  #|         results: [{ id: 1, name: "ada" }],
  #|         success: true,
  #|         meta: { duration: 1, size_after: 0, rows_read: 1, rows_written: 0, last_row_id: 0, changed_db: false, changes: 0 },
  #|       };
  #|     },
  #|     async first() { last.sessionFirst = { sql, params: this.params }; return { id: 1, name: "ada" }; },
  #|     async run() {
  #|       last.sessionRun = { sql, params: this.params };
  #|       return {
  #|         results: [],
  #|         success: true,
  #|         meta: { duration: 1, size_after: 0, rows_read: 0, rows_written: 1, last_row_id: 1, changed_db: true, changes: 1 },
  #|       };
  #|     },
  #|   });
  #|   return {
  #|     last,
  #|     r2Obj: { size: 4294967296 },
  #|     kv: {
  #|       async get(key, opts) { last.kvGet = { key, opts }; return "val"; },
  #|     },
  #|     ai: {
  #|       async run(model, inputs, options) {
  #|         last.aiRun = { model, inputs, options };
  #|         return new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode("ok")); c.close(); } });
  #|       },
  #|     },
  #|     aiSearch: {
  #|       async search(body) { last.aiSearch = body; return { hits: [] }; },
  #|     },
  #|     session: {
  #|       prepare(sql) { return makeStmt(sql); },
  #|     },
  #|     analyticsSql: {
  #|       async query(q) {
  #|         last.analyticsSql = q;
  #|         return { data: [{ tag: "a", score: 10 }], rows: 1, statistics: { elapsed_ms: 1, rows_read: 1, bytes_read: 1 } };
  #|       },
  #|     },
  #|     browser: {
  #|       async quickAction(action, payload) {
  #|         last.quickAction = { action, payload };
  #|         return new Response("ok", { status: 200 });
  #|       },
  #|     },
  #|     loader: {
  #|       get(name, cb) {
  #|         last.loaderName = name;
  #|         last.loaderPromise = cb();
  #|         return { getEntrypoint() { return {}; } };
  #|       },
  #|     },
  #|   };
  #| }

///|
#derive(FromJson, Eq, Debug)
struct Wave2SessionRow {
  id : Int32
  name : String
}

///|
async test "Wave 2A-1: R2/KV/Vectorize/AI/AiSearch/D1Session/Analytics/Email/Browser/WorkerLoader" {
  // R2Range, R2Include, R2Object::size_i64, ToJson derives
  let r1 = R2Range::OffsetLength(offset=10L, length=Some(20L))
  assert_eq(R2Range::from_js_value(r1.to_js_value()), r1)
  let r2 = R2Range::OffsetLength(offset=5L, length=None)
  assert_eq(R2Range::from_js_value(r2.to_js_value()), r2)
  let r3 = R2Range::Suffix(64L)
  assert_eq(R2Range::from_js_value(r3.to_js_value()), r3)
  assert_eq(
    R2Include::from_js_value(R2Include::HttpMetadata.to_js_value()),
    R2Include::HttpMetadata,
  )
  assert_eq(
    R2Include::from_js_value(R2Include::CustomMetadata.to_js_value()),
    R2Include::CustomMetadata,
  )
  let part : R2UploadedPart = { part_number: 2, etag: "abc", }
  assert_eq(ToJson::to_json(part), ({ "part_number": 2, "etag": "abc" } : Json))
  let token_info : ArtifactsTokenInfo = {
    id: "tok1",
    scope: ArtifactsTokenScope::Read,
    state: ArtifactsTokenState::Active,
    created_at: "2026-01-01",
    expires_at: "2026-02-01",
  }
  guard ToJson::to_json(token_info) is Object(tm) else {
    fail("expected object json for ArtifactsTokenInfo")
  }
  assert_eq(tm.get("scope"), Some(Json::string("read")))

  // AiSearchInstanceInfoSyncInterval Unknown(Int) fallback
  assert_eq(
    AiSearchInstanceInfoSyncInterval::from_js_value(js_from_int(1800)),
    AiSearchInstanceInfoSyncInterval::Unknown(1800),
  )

  // KVNamespaceListKey::metadata_as & VectorizeMatch::metadata_as
  let kv_key : KVNamespaceListKey = {
    name: "k1",
    expiration: None,
    metadata: Some(json_to_js_value({ "tag": "kv", "score": 5 })),
  }
  let km : Wave2Meta? = kv_key.metadata_as()
  assert_eq(km, Some({ tag: "kv", score: 5, }))

  let vec_match : VectorizeMatch = {
    values: None,
    id: "v1",
    namespace_: None,
    metadata: Some(json_to_js_value({ "tag": "vec", "score": 9 })),
    score: 0.9,
  }
  let vm : Wave2Meta? = vec_match.metadata_as()
  assert_eq(vm, Some({ tag: "vec", score: 9, }))

  let mocks = test_make_wave2_mocks()
  let last = js_object_get(mocks, "last")

  let r2_obj = R2Object::from_js_value(js_object_get(mocks, "r2Obj"))
  assert_eq(r2_obj.size_i64(), 4294967296L)

  // KV cache_ttl
  let kv = KVNamespace::from_js_value(js_object_get(mocks, "kv"))
  let _ = kv.get_text("foo", cache_ttl=120)
  let kv_opts = js_object_get(js_object_get(last, "kvGet"), "opts")
  assert_eq(js_as_int(js_object_get(kv_opts, "cacheTtl")), 120)

  // Ai::run_stream
  let ai = Ai::from_js_value(js_object_get(mocks, "ai"))
  let stream = ai.run_stream("@cf/meta/llama", inputs={ "prompt": "hi" })
  assert_eq(decode_utf8_lossy(stream.read_all()), "ok")
  assert_eq(
    js_as_bool(
      js_object_get(
        js_object_get(js_object_get(last, "aiRun"), "inputs"),
        "stream",
      ),
    ),
    true,
  )

  // AiSearchInstance::search_query with filters
  let ais = AiSearchInstance::from_js_value(js_object_get(mocks, "aiSearch"))
  let _ = ais.search_query(
    "moonbit",
    filters={ "lang": "mbt" },
    max_num_results=5,
    rewrite_query=true,
  )
  let ais_body = js_object_get(last, "aiSearch")
  assert_eq(js_as_string(js_object_get(ais_body, "query")), "moonbit")
  assert_eq(js_as_int(js_object_get(ais_body, "max_num_results")), 5)
  assert_eq(js_as_bool(js_object_get(ais_body, "rewrite_query")), true)

  // D1DatabaseSession SqlQuery parity
  let session = D1DatabaseSession::from_js_value(
    js_object_get(mocks, "session"),
  )
  let sq = SqlQuery::new()
  sq <+ "SELECT id, name FROM users WHERE id = \{1}"
  let rows : Array[Wave2SessionRow] = session.query_as(sq)
  assert_eq(rows, [{ id: 1, name: "ada", }])
  let first : Wave2SessionRow? = session.first_as(sq)
  assert_eq(first, Some({ id: 1, name: "ada", }))
  let run_res = session.run_query(sq)
  assert_eq(run_res.success, true)

  // AnalyticsSQLBinding::query_as
  let asql = AnalyticsSQLBinding::from_js_value(
    js_object_get(mocks, "analyticsSql"),
  )
  let arows : Array[Wave2Meta] = asql.query_as("SELECT tag, score FROM events")
  assert_eq(arows, [{ tag: "a", score: 10, }])

  // EmailMessage::compose MIME formatting & CRLF injection guard
  let mime = compose_mime_message(
    from="a@example.com",
    to="b@example.com",
    subject="Hello",
    text="plain",
    html="<b>hi</b>",
    reply_to="r@example.com",
    headers=[("X-Custom", "1")],
  )
  assert_true(mime.contains("From: a@example.com\r\n"))
  assert_true(mime.contains("Reply-To: r@example.com\r\n"))
  assert_true(mime.contains("X-Custom: 1\r\n"))
  assert_true(mime.contains("multipart/alternative"))
  let crlf_res : Result[String, CfError] = Ok(
    compose_mime_message(
      from="a@example.com",
      to="b@example.com",
      subject="bad\r\nBcc: evil@example.com",
      text="hi",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(crlf_res is Err(_))

  // BrowserRun::quick_action_json
  let browser = BrowserRun::from_js_value(js_object_get(mocks, "browser"))
  let qa_resp = browser.quick_action_json("pdf", {
    "url": "https://example.com",
  })
  assert_eq(qa_resp.status(), 200)

  // WorkerLoader::get_async
  let loader = WorkerLoader::from_js_value(js_object_get(mocks, "loader"))
  let _ = loader.get_async(Some("dyn"), async fn() {
    let _ = await_promise(test_resolve_next_tick())
    let o = js_object_new()
    js_object_set(o, "mainModule", js_from_string("index.js"))
    o
  })
  let resolved_code = await_promise(
    JsPromise::from_js_value(js_object_get(last, "loaderPromise")),
  )
  assert_eq(
    js_as_string(js_object_get(resolved_code, "mainModule")),
    "index.js",
  )
}
