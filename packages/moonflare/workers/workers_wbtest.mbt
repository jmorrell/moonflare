///|
extern "js" fn js_make_test_env() -> @cf_sys.JsValue =
  #| () => ({
  #|   API_KEY: "secret-123",
  #|   PORT: 8080,
  #|   DEBUG: true,
  #|   FALSE_FLAG: false,
  #|   ZERO: 0,
  #|   KV_BINDING: { get() {} },
  #|   FN_BINDING: () => "hi",
  #|   NULL_VAL: null,
  #| })

///|
extern "js" fn js_make_resolved_promise(val : String) -> @cf_sys.JsPromise =
  #| (v) => Promise.resolve(v)

///|
extern "js" fn js_make_rejected_promise(msg : String) -> @cf_sys.JsPromise =
  #| (m) => Promise.reject(new Error(m))

///|
test "native JS Env::var_opt reads direct JS properties synchronously" {
  let env = Env::from_js(js_make_test_env())
  assert_eq(env.var_opt("API_KEY"), Some("secret-123"))
  assert_eq(env.var_opt("MISSING"), None)
  assert_eq(env.var_opt("PORT"), Some("8080"))
  assert_eq(env.var_opt("DEBUG"), Some("true"))
  assert_eq(env.var_opt("FALSE_FLAG"), Some("false"))
  assert_eq(env.var_opt("ZERO"), Some("0"))
  assert_eq(env.var_opt("KV_BINDING"), None)
  assert_eq(env.var_opt("FN_BINDING"), None)
  assert_eq(env.var_opt("NULL_VAL"), None)
  assert_eq(env.var_required("API_KEY"), "secret-123")
  let missing_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = env.var_required("MISSING")
    ()
  } catch {
    err => missing_err.val = Some(err.message())
  }
  assert_eq(missing_err.val, Some("Missing required env var: MISSING"))
}

///|
extern "js" fn js_make_rich_rejected_promise(
  msg : String,
  name : String,
  retryable : Bool,
  overloaded : Bool,
) -> @cf_sys.JsPromise =
  #| (msg, name, retryable, overloaded) => {
  #|   const err = new Error(msg);
  #|   err.name = name;
  #|   if (retryable) err.retryable = true;
  #|   if (overloaded) err.overloaded = true;
  #|   return Promise.reject(err);
  #| }

///|
test "native JS await_promise bridges resolved and rejected promises" {
  let p = run_js_promise(async fn() {
    let v = @cf_sys.await_promise(js_make_resolved_promise("ok"))
    let _ = try {
      let _ = @cf_sys.await_promise(js_make_rejected_promise("boom"))
      ""
    } catch {
      err => err.message()
    }
    v
  })
  assert_eq(@cf_sys.js_is_nullish(p), false)
}

///|
async test "native JS await_promise and run_js_promise preserve CfError metadata roundtrip" {
  let p = run_js_promise(async fn() {
    let _ = @cf_sys.await_promise(
      js_make_rich_rejected_promise(
        "do overloaded", "OverloadedError", true, true,
      ),
    )
    @cf_sys.js_undefined()
  })
  let caught : Ref[CfError?] = { val: None, }
  let _ = try {
    let _ = @cf_sys.await_promise(@cf_sys.JsPromise::from_js_value(p))
    ()
  } catch {
    err => caught.val = Some(err)
  }
  match caught.val {
    Some(err) => {
      assert_eq(err.message(), "do overloaded")
      assert_eq(err.name(), Some("OverloadedError"))
      assert_true(err.stack() is Some(_))
      assert_eq(err.is_retryable(), true)
      assert_eq(err.is_overloaded(), true)
      assert_true(err.raw() is Some(_))
    }
    None => fail("expected CfError from rejected run_js_promise")
  }
}

///|
test "now_ms returns positive Unix timestamp and sleep_ms resolves" {
  let t0 = now_ms()
  assert_true(t0 > 1_000_000_000_000L)
  let done : Ref[Bool] = { val: false, }
  let _ = run_js_promise(async fn() {
    sleep_ms(1)
    done.val = true
    @cf_sys.js_undefined()
  })
  assert_true(now_ms() >= t0)
}

///|
extern "js" fn js_install_mock_cf_workers() -> @cf_sys.JsValue =
  #| () => {
  #|   const prev = globalThis.__mf_cf_workers;
  #|   const log = { spans: [], waited: [] };
  #|   globalThis.__mf_cf_workers = {
  #|     tracing: {
  #|       enterSpan(name, cb) {
  #|         log.spans.push(name);
  #|         return cb({ setAttribute() { return this; } });
  #|       },
  #|     },
  #|     waitUntil(p) {
  #|       log.waited.push(p);
  #|     },
  #|   };
  #|   return { prev, log };
  #| }

///|
extern "js" fn js_restore_mock_cf_workers(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   if (state.prev === undefined) delete globalThis.__mf_cf_workers;
  #|   else globalThis.__mf_cf_workers = state.prev;
  #| }

///|
extern "js" fn js_await_mock_waited(
  state : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (state) => Promise.all(state.log.waited).then(() => JSON.stringify({ spans: state.log.spans, waitedCount: state.log.waited.length }))

///|
async test "workers re-exports tracing() and wait_until() directly from cloudflare:workers" {
  let state = js_install_mock_cf_workers()
  defer js_restore_mock_cf_workers(state)
  let ran : Ref[Bool] = { val: false, }
  let res = tracing().enter_span("workers.direct", fn(_span) { "traced-ok" })
  assert_eq(res, "traced-ok")
  wait_until(fn() noraise { ran.val = true })
  let summary = @cf_sys.js_as_string(
    @cf_sys.await_promise(js_await_mock_waited(state)),
  )
  assert_eq(ran.val, true)
  assert_true(summary.contains("\"workers.direct\""))
  assert_true(summary.contains("\"waitedCount\":1"))
}

///|
extern "js" fn js_make_mock_env() -> @cf_sys.JsValue =
  #| () => ({})

///|
test "native JS binding handles construct cleanly" {
  let env = Env::from_js(js_make_mock_env())
  let stub = durable_object(env, "MY_DO").get_by_name("room-1")
  assert_eq(stub.name, Some("room-1"))
}

///|
extern "js" fn js_make_mock_tcp_socket() -> @cf_sys.JsValue =
  #| () => ({
  #|   socket: {
  #|     readable: {},
  #|     writable: {},
  #|     closed: Promise.resolve(),
  #|     close: () => Promise.resolve(),
  #|   },
  #|   reader: null,
  #|   writer: null,
  #|   closed: false,
  #| })

///|
extern "js" fn js_has_mf_tcp_sockets() -> Bool =
  #| () => globalThis.__mf_tcp_sockets !== undefined

///|
test "native JS TcpSocket stores socket state locally (no global map)" {
  assert_eq(js_has_mf_tcp_sockets(), false)
  let state = js_make_mock_tcp_socket()
  let sock : TcpSocket = { state, }
  assert_eq(@cf_sys.js_is_nullish(sock.state), false)
}

///|
extern "js" fn js_capture_console_install() -> @cf_sys.JsValue =
  #| () => {
  #|   const calls = [];
  #|   const prev = { log: console.log, warn: console.warn, error: console.error };
  #|   console.log = (...args) => calls.push(["log", ...args]);
  #|   console.warn = (...args) => calls.push(["warn", ...args]);
  #|   console.error = (...args) => calls.push(["error", ...args]);
  #|   return { calls, prev };
  #| }

///|
extern "js" fn js_capture_console_restore(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   console.log = state.prev.log;
  #|   console.warn = state.prev.warn;
  #|   console.error = state.prev.error;
  #| }

///|
extern "js" fn js_capture_console_json(state : @cf_sys.JsValue) -> String =
  #| (state) => JSON.stringify(state.calls)

///|
test "native JS structured logging forwards to console with and without data" {
  let state = js_capture_console_install()
  log_info("hello")
  log_info("with-data", data={ "n": 3 })
  log_warn("warned")
  log_warn("warn-data", data=Json::string("w"))
  log_error("failed")
  log_error("failed-data", data=Json::array([Json::string("boom")]))
  let captured = js_capture_console_json(state)
  js_capture_console_restore(state)
  assert_eq(
    captured, "[[\"log\",\"hello\"],[\"log\",\"with-data\",{\"n\":3}],[\"warn\",\"warned\"],[\"warn\",\"warn-data\",\"w\"],[\"error\",\"failed\"],[\"error\",\"failed-data\",[\"boom\"]]]",
  )
}

///|
extern "js" fn js_make_mock_tcp_reader_socket() -> @cf_sys.JsValue =
  #| () => {
  #|   const backing = new Uint8Array([99, 10, 20, 30, 40, 88]).buffer;
  #|   const u8Slice = new Uint8Array(backing, 1, 3);
  #|   const dataView = new DataView(backing, 2, 3);
  #|   const i16Backing = new Uint8Array([0, 0, 0x01, 0x02, 0x03, 0x04, 0, 0]).buffer;
  #|   const i16View = new Int16Array(i16Backing, 2, 2);
  #|   const ab = new Uint8Array([0xfe, 0xff]).buffer;
  #|   const chunks = [u8Slice, dataView, i16View, ab];
  #|   let idx = 0;
  #|   return {
  #|     socket: {
  #|       readable: {
  #|         getReader() {
  #|           return {
  #|             async read() {
  #|               if (idx >= chunks.length) return { done: true, value: undefined };
  #|               return { done: false, value: chunks[idx++] };
  #|             },
  #|             cancel() { return Promise.resolve(); },
  #|           };
  #|         },
  #|       },
  #|       writable: {},
  #|       closed: Promise.resolve(),
  #|       close: () => Promise.resolve(),
  #|     },
  #|     reader: null,
  #|     writer: null,
  #|     closed: false,
  #|   };
  #| }

///|
async test "native JS TcpSocket::read preserves sliced Uint8Array, DataView, TypedArray, and ArrayBuffer" {
  let sock : TcpSocket = { state: js_make_mock_tcp_reader_socket(), }
  assert_eq(sock.read(), Some(b"\x0a\x14\x1e"))
  assert_eq(sock.read(), Some(b"\x14\x1e\x28"))
  assert_eq(sock.read(), Some(b"\x01\x02\x03\x04"))
  assert_eq(sock.read(), Some(b"\xfe\xff"))
  assert_eq(sock.read(), None)
}

///|
extern "js" fn js_make_mock_starttls_socket() -> @cf_sys.JsValue =
  #| () => {
  #|   const log = { releasedReader: false, releasedWriter: false, startTlsOpts: null, writes: [] };
  #|   let plainReadDone = false;
  #|   let tlsReadDone = false;
  #|   const tlsSocket = {
  #|     opened: Promise.resolve({}),
  #|     closed: Promise.resolve(),
  #|     readable: {
  #|       getReader() {
  #|         return {
  #|           async read() {
  #|             if (tlsReadDone) return { done: true, value: undefined };
  #|             tlsReadDone = true;
  #|             return { done: false, value: new Uint8Array([0x5a, 0x00, 0x00, 0x00, 0x05, 0x49]) };
  #|           },
  #|           cancel() { return Promise.resolve(); },
  #|         };
  #|       },
  #|     },
  #|     writable: {
  #|       getWriter() {
  #|         return {
  #|           async write(chunk) { log.writes.push(Array.from(chunk)); },
  #|           releaseLock() {},
  #|         };
  #|       },
  #|     },
  #|     close: () => Promise.resolve(),
  #|   };
  #|   const plainSocket = {
  #|     opened: Promise.resolve({}),
  #|     closed: Promise.resolve(),
  #|     readable: {
  #|       getReader() {
  #|         return {
  #|           async read() {
  #|             if (plainReadDone) return { done: true, value: undefined };
  #|             plainReadDone = true;
  #|             return { done: false, value: new Uint8Array([0x53]) };
  #|           },
  #|           releaseLock() { log.releasedReader = true; },
  #|           cancel() { return Promise.resolve(); },
  #|         };
  #|       },
  #|     },
  #|     writable: {
  #|       getWriter() {
  #|         return {
  #|           async write(chunk) { log.writes.push(Array.from(chunk)); },
  #|           releaseLock() { log.releasedWriter = true; },
  #|         };
  #|       },
  #|     },
  #|     startTls(opts) {
  #|       log.startTlsOpts = opts || null;
  #|       return tlsSocket;
  #|     },
  #|     close: () => Promise.resolve(),
  #|   };
  #|   return { state: { socket: plainSocket, reader: null, writer: null, closed: false }, log };
  #| }

///|
extern "js" fn js_starttls_log_json(bundle : @cf_sys.JsValue) -> String =
  #| (b) => JSON.stringify(b.log)

///|
async test "native JS TcpSocket::start_tls releases locks and switches to upgraded socket" {
  let bundle = js_make_mock_starttls_socket()
  let plain : TcpSocket = { state: @cf_sys.js_object_get(bundle, "state"), }
  plain.write(b"\x00\x00\x00\x08\x04\xd2\x16\x2f")
  assert_eq(plain.read(), Some(b"S"))
  let tls = plain.start_tls(expected_server_hostname="db.example.com")
  assert_eq(tls.read(), Some(b"Z\x00\x00\x00\x05I"))
  tls.close()
  // Old plaintext handle is retired after start_tls
  let old_closed = try {
    let _ = plain.read()
    false
  } catch {
    _ => true
  }
  assert_eq(old_closed, true)
  let log = @json.parse(js_starttls_log_json(bundle))
  match log {
    Object(m) => {
      assert_eq(m.get("releasedReader"), Some(Json::boolean(true)))
      assert_eq(m.get("releasedWriter"), Some(Json::boolean(true)))
      assert_eq(
        m.get("startTlsOpts"),
        Some({ "expectedServerHostname": "db.example.com" }),
      )
    }
    _ => fail("expected object log")
  }
}

///|
extern "js" fn js_make_queue_parity_batch() -> @cf_sys.JsValue =
  #| () => {
  #|   const events = [];
  #|   const backing = new Uint8Array([0xff, 0x10, 0x20, 0x30, 0xee]).buffer;
  #|   const makeMsg = (id, body, attempts) => ({
  #|     id,
  #|     timestamp: new Date(1700000000000),
  #|     attempts,
  #|     body,
  #|     ack() { events.push(["ack", id]); },
  #|     retry(opts) { events.push(["retry", id, opts || null]); },
  #|   });
  #|   const batch = {
  #|     queue: "bin-queue",
  #|     messages: [
  #|       makeMsg("m-u8", new Uint8Array([0, 1, 255]), 1),
  #|       makeMsg("m-ab", new Uint8Array([0xde, 0xad]).buffer, 2),
  #|       makeMsg("m-view", new DataView(backing, 1, 3), 1),
  #|       makeMsg("m-empty", new Uint8Array(0), 1),
  #|       makeMsg("m-json", { hello: "world" }, 3),
  #|     ],
  #|     ackAll() { events.push(["ackAll"]); },
  #|     retryAll() { events.push(["retryAll"]); },
  #|   };
  #|   return { batch, events };
  #| }

///|
extern "js" fn js_install_queue_sink() -> @cf_sys.JsValue =
  #| () => {
  #|   const prev = globalThis.__mf_js_sink;
  #|   const sink = {};
  #|   globalThis.__mf_js_sink = sink;
  #|   return { prev, sink };
  #| }

///|
extern "js" fn js_restore_queue_sink(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   if (state.prev === undefined) delete globalThis.__mf_js_sink;
  #|   else globalThis.__mf_js_sink = state.prev;
  #| }

///|
extern "js" fn js_invoke_registered_queue(
  state : @cf_sys.JsValue,
  batch : @cf_sys.JsValue,
  env : @cf_sys.JsValue,
  ctx : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, batch, env, ctx) => {
  #|   const entry = state.sink && state.sink.queue;
  #|   if (typeof entry !== "function") throw new Error("No JS queue handler registered");
  #|   return entry(batch, env, ctx);
  #| }

///|
extern "js" fn js_events_json(holder : @cf_sys.JsValue) -> String =
  #| (h) => JSON.stringify(h.events)

///|
async test "native JS on_queue handles binary bodies and executes ack/retry/ack_all/retry_all immediately in call order" {
  let sink_state = js_install_queue_sink()
  let seen_bodies : Ref[Array[(String, String, Bytes?)]] = { val: [], }
  on_queue((batch, _env, _ctx) => {
    assert_eq(batch.queue_name, "bin-queue")
    for m in batch.messages {
      seen_bodies.val.push((m.id, m.body.stringify(), m.body_bytes))
    }
    batch.retry("m-json", delay_seconds=30)
    batch.ack("m-u8")
    batch.ack_all()
    batch.retry_all()
  })
  let holder = js_make_queue_parity_batch()
  let _ = @cf_sys.await_promise(
    @cf_sys.JsPromise::from_js_value(
      js_invoke_registered_queue(
        sink_state,
        @cf_sys.js_object_get(holder, "batch"),
        js_make_mock_env(),
        @cf_sys.js_object_new(),
      ),
    ),
  )
  js_restore_queue_sink(sink_state)
  assert_eq(seen_bodies.val.length(), 5)
  assert_eq(seen_bodies.val[0], ("m-u8", "null", Some(b"\x00\x01\xff")))
  assert_eq(seen_bodies.val[1], ("m-ab", "null", Some(b"\xde\xad")))
  assert_eq(seen_bodies.val[2], ("m-view", "null", Some(b"\x10\x20\x30")))
  assert_eq(seen_bodies.val[3], ("m-empty", "null", Some(b"")))
  assert_eq(seen_bodies.val[4], ("m-json", "{\"hello\":\"world\"}", None))
  assert_eq(
    js_events_json(holder),
    "[[\"retry\",\"m-json\",{\"delaySeconds\":30}],[\"ack\",\"m-u8\"],[\"ackAll\"],[\"retryAll\"]]",
  )

  let sink_state2 = js_install_queue_sink()
  on_queue((batch, _env, _ctx) => {
    batch.ack("m-u8")
    raise @cf_sys.CfError::from_message("mid-batch boom")
  })
  let holder2 = js_make_queue_parity_batch()
  let failed : Ref[Bool] = { val: false, }
  let _ = try {
    let _ = @cf_sys.await_promise(
      @cf_sys.JsPromise::from_js_value(
        js_invoke_registered_queue(
          sink_state2,
          @cf_sys.js_object_get(holder2, "batch"),
          js_make_mock_env(),
          @cf_sys.js_object_new(),
        ),
      ),
    )
    ()
  } catch {
    err => failed.val = err.message().contains("mid-batch boom")
  }
  js_restore_queue_sink(sink_state2)
  assert_eq(failed.val, true)
  assert_eq(js_events_json(holder2), "[[\"ack\",\"m-u8\"]]")
}

///|
extern "js" fn js_invoke_registered_tail(
  state : @cf_sys.JsValue,
  events : @cf_sys.JsValue,
  env : @cf_sys.JsValue,
  ctx : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, events, env, ctx) => {
  #|   const entry = state.sink && state.sink.tail;
  #|   if (typeof entry !== "function") throw new Error("No JS tail handler registered");
  #|   return entry(events, env, ctx);
  #| }

///|
extern "js" fn js_make_tail_events() -> @cf_sys.JsValue =
  #| () => ([{
  #|   event: { request: { method: "GET", url: "https://example.com/", headers: {} } },
  #|   eventTimestamp: 1700000000000,
  #|   logs: [{ timestamp: 1700000000001, level: "warn", message: ["disk full"] }],
  #|   exceptions: [{ timestamp: 1700000000002, name: "RangeError", message: "bad", stack: "RangeError: bad" }],
  #|   diagnosticsChannelEvents: [],
  #|   scriptName: "tail-target",
  #|   outcome: "exception",
  #|   executionModel: "stateless",
  #|   truncated: false,
  #|   cpuTime: 1.0,
  #|   wallTime: 2.0,
  #| }])

///|
async test "on_tail delivers typed TraceLog, TraceException, and raw JsValue" {
  let sink_state = js_install_queue_sink()
  let captured : Ref[Array[TailEvent]] = { val: [], }
  on_tail((events, _env, _ctx) => captured.val = events)
  let _ = @cf_sys.await_promise(
    @cf_sys.JsPromise::from_js_value(
      js_invoke_registered_tail(
        sink_state,
        js_make_tail_events(),
        js_make_mock_env(),
        @cf_sys.js_object_new(),
      ),
    ),
  )
  js_restore_queue_sink(sink_state)
  assert_eq(captured.val.length(), 1)
  let ev = captured.val[0]
  assert_eq(ev.script_name, Some("tail-target"))
  assert_eq(ev.outcome, "exception")
  assert_eq(ev.event_timestamp, Some(1700000000000L))
  assert_eq(ev.cpu_time, Some(1))
  assert_eq(ev.wall_time, Some(2))
  assert_eq(ev.truncated, false)
  assert_eq(ev.entrypoint, None)
  assert_eq(ev.script_version is None, true)
  assert_eq(ev.logs.length(), 1)
  assert_eq(ev.logs[0].level, "warn")
  assert_eq(ev.exceptions.length(), 1)
  assert_eq(ev.exceptions[0].name, "RangeError")
  assert_eq(ev.exceptions[0].message, "bad")
  assert_eq(ev.exceptions[0].stack, Some("RangeError: bad"))
  let item = ev.as_trace_item()
  assert_eq(item.outcome, "exception")
}

///|
extern "js" fn js_make_mock_rpc_env() -> @cf_sys.JsValue =
  #| () => ({
  #|   SVC: {
  #|     async echo(x) { return x; },
  #|   },
  #|   MY_DO: {
  #|     idFromName(n) { return n; },
  #|     get() {
  #|       return {
  #|         async echo(x) { return x; },
  #|       };
  #|     },
  #|   },
  #| })

///|
extern "js" fn js_make_mock_wf_step() -> @cf_sys.JsValue =
  #| () => ({
  #|   async do(name, cb) {
  #|     return await cb({ step: { name, count: 1 }, attempt: 1 });
  #|   },
  #| })

///|
async test "lossless StructuredValue across Workflows and Workers RPC" {
  let payload = StructuredValue::Object({
    "big": StructuredValue::BigInt(9223372036854775807N),
    "bin": StructuredValue::Bytes(b"\x00\xde\xad\xff"),
    "when": StructuredValue::Date(1735689600000L),
  })

  // Workers RPC (Service + Durable Object)
  let env = Env::from_js(js_make_mock_rpc_env())
  let svc_res = service(env, "SVC").rpc_structured("echo", args=[payload])
  assert_eq(svc_res, payload)
  let do_res = durable_object(env, "MY_DO")
    .get_by_name("r1")
    .rpc_structured("echo", args=[payload])
  assert_eq(do_res, payload)

  // WorkflowStep::do_step_structured
  let step : WorkflowStep = { raw: js_make_mock_wf_step(), }
  let step_res = step.do_step_structured("lossless", fn(_ctx) { payload })
  assert_eq(step_res, payload)
}

///|
#derive(Eq, Debug, FromJson)
priv struct NullableDoRow {
  id : Int32
  name : String
  note : String?
}

///|
test "M3: SqlStorageResult::rows_as and one_as decode SQL NULL into Option fields identically to D1" {
  let result : SqlStorageResult = {
    rows: [
      { "id": 1, "name": "alice", "note": null },
      { "id": 2, "name": "bob", "note": "present" },
    ],
    column_names: ["id", "name", "note"],
    rows_read: 2L,
    rows_written: 0L,
  }
  let rows : Array[NullableDoRow] = result.rows_as()
  assert_eq(rows, [
    { id: 1, name: "alice", note: None, },
    { id: 2, name: "bob", note: Some("present"), },
  ])
  let first : NullableDoRow? = result.one_as()
  assert_eq(first, Some({ id: 1, name: "alice", note: None, }))
}

///|
extern "js" fn js_make_counting_do_env() -> @cf_sys.JsValue =
  #| () => {
  #|   let getCount = 0;
  #|   const doReqs = [];
  #|   const svcReqs = [];
  #|   const inspect = async (input, init) => {
  #|     const req = init !== undefined ? new Request(input, init) : (input instanceof Request ? input : new Request(input));
  #|     return {
  #|       url: req.url,
  #|       method: req.method,
  #|       hdr: req.headers.get("x-fwd"),
  #|       hdrNew: req.headers.get("x-new"),
  #|       body: await req.text(),
  #|     };
  #|   };
  #|   const env = {
  #|     MY_DO: {
  #|       idFromName(n) { return { name: n }; },
  #|       get(_id) {
  #|         getCount += 1;
  #|         const idNum = getCount;
  #|         return {
  #|           async echo(x) { return `${idNum}:${x}`; },
  #|           async fetch(input, init) {
  #|             const info = await inspect(input, init);
  #|             doReqs.push(info);
  #|             return new Response("forwarded-ok", { status: 201 });
  #|           },
  #|         };
  #|       },
  #|     },
  #|     SVC: {
  #|       async fetch(input, init) {
  #|         const info = await inspect(input, init);
  #|         svcReqs.push(info);
  #|         return new Response(`svc:${info.method}:${new URL(info.url).pathname}:${info.hdr ?? info.hdrNew ?? ""}:${info.body}`);
  #|       },
  #|     },
  #|   };
  #|   return {
  #|     env,
  #|     getCount: () => getCount,
  #|     getDoReqs: () => JSON.stringify(doReqs),
  #|     getSvcReqs: () => JSON.stringify(svcReqs),
  #|   };
  #| }

///|
extern "js" fn js_call_int_fn(obj : @cf_sys.JsValue, name : String) -> Int32 =
  #| (obj, name) => obj[name]() | 0

///|
extern "js" fn js_call_str_fn(obj : @cf_sys.JsValue, name : String) -> String =
  #| (obj, name) => String(obj[name]())

///|
async test "M11 & unified FetchInput: DurableObjectStub::fetch and ServiceFetcher::fetch accept String, Url, and Request with preservation and overrides" {
  let holder = js_make_counting_do_env()
  let env = Env::from_js(@cf_sys.js_object_get(holder, "env"))
  let stub = durable_object(env, "MY_DO").get_by_name("room-1")
  assert_eq(stub.rpc("echo", args=[Json::string("a")]), Json::string("1:a"))
  assert_eq(stub.rpc("echo", args=[Json::string("b")]), Json::string("1:b"))
  // ns.get() must have been called exactly once for this stub!
  assert_eq(js_call_int_fn(holder, "getCount"), 1)

  // 1. DurableObjectStub::fetch(req) preserves POST, headers, body
  let req = @http.Request::new(
    @http.Method::Post,
    @http.Url::parse("https://example.com/proxy/item"),
    headers=[("x-fwd", "yes")],
    body=encode_utf8("payload-body"),
  )
  let do_resp = stub.fetch(req)
  assert_eq(do_resp.status(), 201)
  assert_eq(do_resp.read_text(), "forwarded-ok")
  assert_eq(js_call_int_fn(holder, "getCount"), 1)

  // 2. DurableObjectStub::fetch(req, http_method=Patch, headers=..., body=...) overrides cleanly
  let req2 = @http.Request::new(
    @http.Method::Post,
    @http.Url::parse("https://example.com/proxy/override"),
    headers=[("x-fwd", "old")],
    body=encode_utf8("old-body"),
  )
  let _ = stub.fetch(
    req2,
    http_method=Patch,
    headers=[("x-new", "patched")],
    body=encode_utf8("new-body"),
  )

  // 3. DurableObjectStub::fetch(@http.Url) defaults to GET
  let _ = stub.fetch(@http.Url::parse("https://example.com/from-url?a=1"))

  let do_json = js_call_str_fn(holder, "getDoReqs")
  assert_true(do_json.contains("\"method\":\"POST\""))
  assert_true(do_json.contains("\"hdr\":\"yes\""))
  assert_true(do_json.contains("\"body\":\"payload-body\""))
  assert_true(do_json.contains("\"method\":\"PATCH\""))
  assert_true(do_json.contains("\"hdrNew\":\"patched\""))
  assert_true(do_json.contains("\"body\":\"new-body\""))
  assert_true(do_json.contains("\"url\":\"https://example.com/from-url?a=1\""))

  // 4. ServiceFetcher::fetch(req) with rewritten pathname preserves POST/headers/body
  let sub_req = req.with_pathname("/rewritten")
  let svc_resp = service(env, "SVC").fetch(sub_req)
  assert_eq(svc_resp.read_text(), "svc:POST:/rewritten:yes:payload-body")

  // 5. ServiceFetcher::fetch(String) defaults to GET, and overriding Request preserves url
  let svc_get = service(env, "SVC").fetch("https://example.com/ping")
  assert_eq(svc_get.read_text(), "svc:GET:/ping::")
  let svc_override = service(env, "SVC").fetch(
    req,
    http_method=Put,
    headers=[("x-new", "svc-put")],
    body=encode_utf8("svc-body"),
  )
  assert_eq(svc_override.read_text(), "svc:PUT:/proxy/item:svc-put:svc-body")
}

///|
extern "js" fn js_make_bcw_probe_state() -> @cf_sys.JsValue =
  #| () => {
  #|   const probe = { rejected: false, rejectionMsg: "" };
  #|   const state = {
  #|     id: { toString: () => "bcw-1", name: "bcw" },
  #|     storage: {},
  #|     async blockConcurrencyWhile(fn) {
  #|       try {
  #|         return await fn();
  #|       } catch (err) {
  #|         probe.rejected = true;
  #|         probe.rejectionMsg = err && err.message ? String(err.message) : String(err);
  #|         throw err;
  #|       }
  #|     },
  #|   };
  #|   return { state, probe };
  #| }

///|
suberror CustomInitBoom {
  CustomInitBoom(String)
}

///|
impl Show for CustomInitBoom with fn output(self, logger) {
  match self {
    CustomInitBoom(msg) => logger.write_string("CustomInitBoom(\{msg})")
  }
}

///|
async test "M2 & H5: block_concurrency_while rejects JS promise on failure and get_or_init scopes instance to owner" {
  let holder = js_make_bcw_probe_state()
  let state = @cf_sys.js_object_get(holder, "state")
  let probe = @cf_sys.js_object_get(holder, "probe")
  let owner1 = @cf_sys.js_object_new()
  let ctx1 = DurableObjectContext::from_js_state_owner("TestDo", state, owner1)

  let caught_custom : Ref[String?] = { val: None, }
  let _ = try {
    let _ : Int32 = ctx1.block_concurrency_while(() => {
      raise CustomInitBoom("init-broken")
    })
    ()
  } catch {
    CustomInitBoom(msg) => caught_custom.val = Some(msg)
    err => raise err
  }
  assert_eq(caught_custom.val, Some("init-broken"))
  assert_eq(@cf_sys.js_as_bool(@cf_sys.js_object_get(probe, "rejected")), true)
  assert_true(
    @cf_sys.js_as_string(@cf_sys.js_object_get(probe, "rejectionMsg")).contains(
      "init-broken",
    ),
  )

  let init_calls : Ref[Int32] = { val: 0, }
  let a = ctx1.get_or_init(fn() {
    init_calls.val = init_calls.val + 1
    init_calls.val
  })
  let b = ctx1.get_or_init(fn() {
    init_calls.val = init_calls.val + 1
    init_calls.val
  })
  assert_eq(a, 1)
  assert_eq(b, 1)
  assert_eq(init_calls.val, 1)

  let owner2 = @cf_sys.js_object_new()
  let ctx2 = DurableObjectContext::from_js_state_owner("TestDo", state, owner2)
  let c = ctx2.get_or_init(fn() {
    init_calls.val = init_calls.val + 1
    init_calls.val
  })
  assert_eq(c, 2)
}

///|
extern "js" fn js_make_sql_stub_state() -> @cf_sys.JsValue =
  #| () => ({
  #|   id: { toString: () => "sql-int64-do", name: null },
  #|   storage: {
  #|     sql: {
  #|       exec(_q, ..._params) {
  #|         return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: 0 };
  #|       },
  #|     },
  #|   },
  #| })

///|
test "H4: DO SqlStorage rejects Int64 > 2^53-1 across exec_raw, exec_query, exec_params" {
  let ctx = DurableObjectContext::from_js_state(
    "Int64Do",
    js_make_sql_stub_state(),
  )
  let _ = ctx.storage.sql.exec_raw("SELECT ?", params=[
    SqlValue::Int(9007199254740991L),
  ])
  let q = SqlQuery::new()
  q <+ "SELECT \{9007199254740992L}"
  let err1 : Ref[String?] = { val: None, }
  let _ = try {
    let _ = ctx.storage.sql.exec_query(q)
    ()
  } catch {
    err => err1.val = Some(err.message())
  }
  assert_true(err1.val.unwrap_or("").contains("Text"))

  let err2 : Ref[String?] = { val: None, }
  let _ = try {
    let _ = ctx.storage.sql.exec_raw("SELECT ?", params=[
      SqlValue::Int(-9007199254740992L),
    ])
    ()
  } catch {
    err => err2.val = Some(err.message())
  }
  assert_true(err2.val.unwrap_or("").contains("Text"))
}

///|
test "DO SqlStorage rejects SqlQuery interpolation in quotes and comments while allowing escaped quotes and comment apostrophes" {
  let ctx = DurableObjectContext::from_js_state(
    "SqlQuoteGuardDo",
    js_make_sql_stub_state(),
  )
  let term = "moon"
  let id = 42

  let q_like = SqlQuery::new()
  q_like <+ "SELECT * FROM items WHERE title LIKE '%\{term}%'"
  let err_exec : Ref[String?] = { val: None, }
  let _ = try {
    let _ = ctx.storage.sql.exec_query(q_like)
    ()
  } catch {
    err => err_exec.val = Some(err.message())
  }
  assert_true(err_exec.val.unwrap_or("").contains("single quotes"))

  let err_raw : Ref[String?] = { val: None, }
  let _ = try {
    let _ = ctx.storage.sql.exec_query_raw(q_like)
    ()
  } catch {
    err => err_raw.val = Some(err.message())
  }
  assert_true(err_raw.val.unwrap_or("").contains("single quotes"))

  let q_comment = SqlQuery::new()
  q_comment <+ "SELECT * FROM items -- \{id}"
  let err_comment : Ref[String?] = { val: None, }
  let _ = try {
    let _ = ctx.storage.sql.exec_query(q_comment)
    ()
  } catch {
    err => err_comment.val = Some(err.message())
  }
  assert_true(err_comment.val.unwrap_or("").contains("line comment"))

  let q_escaped = SqlQuery::new()
  q_escaped <+ "SELECT * FROM items WHERE name = 'O''Brien' AND id = \{id}"
  let _ = ctx.storage.sql.exec_query(q_escaped)

  let q_comment_ok = SqlQuery::new()
  q_comment_ok <+
    "SELECT * FROM items -- user's rows\n/* user's rows */ WHERE id = \{id}"
  let _ = ctx.storage.sql.exec_query_raw(q_comment_ok)
}

///|
extern "js" fn js_throw_in_wf(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }

///|
async test "H1: guarded export resolution and Workflow post-await JS throw reject cleanly" {
  let empty_ctx = ExecutionContext::from_js(@cf_sys.js_object_new())
  let do_err : Ref[Bool] = { val: false, }
  let _ = try {
    let _ = DurableObjectNamespace::from_exports(empty_ctx, "MissingDo").new_unique_id()
    ()
  } catch {
    err => do_err.val = err.message().contains("MissingDo")
  }
  assert_eq(do_err.val, true)

  let svc_err : Ref[Bool] = { val: false, }
  let _ = try {
    let _ = ServiceFetcher::from_exports(empty_ctx, "MissingSvc").raw_fetcher()
    ()
  } catch {
    err => svc_err.val = err.message().contains("MissingSvc")
  }
  assert_eq(svc_err.val, true)

  let wf_p = run_workflow_promise(async fn() {
    let _ = await_workflow_promise(@cf_sys.js_from_int(1))
    js_throw_in_wf("wf-post-await-boom")
    @cf_sys.js_undefined()
  })
  let wf_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = @cf_sys.await_promise(@cf_sys.JsPromise::from_js_value(wf_p))
    ()
  } catch {
    err => wf_err.val = Some(err.message())
  }
  assert_eq(wf_err.val, Some("wf-post-await-boom"))
}

///|
extern "js" fn js_make_tail_events_missing_ts_and_meta() -> @cf_sys.JsValue =
  #| () => ([{
  #|   eventTimestamp: null,
  #|   logs: [],
  #|   exceptions: [],
  #|   scriptName: "worker-b",
  #|   scriptVersion: { id: "v123", tag: "canary", message: "deploy" },
  #|   entrypoint: "ApiEntrypoint",
  #|   outcome: "ok",
  #|   truncated: true,
  #|   cpuTime: 12,
  #|   wallTime: 34,
  #| }])

///|
async test "P0 #12a: on_tail preserves null event_timestamp and TraceItem metadata" {
  let sink_state = js_install_queue_sink()
  let captured : Ref[Array[TailEvent]] = { val: [], }
  on_tail((events, _env, _ctx) => captured.val = events)
  let _ = @cf_sys.await_promise(
    @cf_sys.JsPromise::from_js_value(
      js_invoke_registered_tail(
        sink_state,
        js_make_tail_events_missing_ts_and_meta(),
        js_make_mock_env(),
        @cf_sys.js_object_new(),
      ),
    ),
  )
  js_restore_queue_sink(sink_state)
  assert_eq(captured.val.length(), 1)
  let ev = captured.val[0]
  assert_eq(ev.event_timestamp, None)
  assert_eq(ev.script_name, Some("worker-b"))
  assert_eq(ev.entrypoint, Some("ApiEntrypoint"))
  assert_eq(ev.cpu_time, Some(12))
  assert_eq(ev.wall_time, Some(34))
  assert_eq(ev.truncated, true)
  match ev.script_version {
    Some(sv) => {
      assert_eq(sv.id, Some("v123"))
      assert_eq(sv.tag, Some("canary"))
      assert_eq(sv.message, Some("deploy"))
    }
    None => assert_true(false)
  }
}

///|
extern "js" fn js_make_do_state_with_exports_and_container(
  with_container : Bool,
) -> @cf_sys.JsValue =
  #| (withContainer) => ({
  #|   id: { toString: () => "do-1" },
  #|   storage: {},
  #|   container: withContainer ? { running: true } : undefined,
  #|   exports: {
  #|     PeerDo: {
  #|       newUniqueId: () => "peer-id-1",
  #|     },
  #|     PeerSvc: {
  #|       async fetch() { return new Response("ok"); },
  #|     },
  #|   },
  #| })

///|
extern "js" fn js_install_ambient_exports() -> @cf_sys.JsValue =
  #| () => {
  #|   const prev = globalThis.__mf_cf_workers;
  #|   globalThis.__mf_cf_workers = {
  #|     exports: {
  #|       AmbientDo: { newUniqueId: () => "ambient-id-1" },
  #|       AmbientSvc: { async fetch() { return new Response("ambient"); } },
  #|     },
  #|   };
  #|   return prev;
  #| }

///|
extern "js" fn js_restore_ambient_exports(prev : @cf_sys.JsValue) -> Unit =
  #| (prev) => {
  #|   if (prev === undefined) delete globalThis.__mf_cf_workers;
  #|   else globalThis.__mf_cf_workers = prev;
  #| }

///|
extern "js" fn js_invoke_do_alarm_with_info(
  state : @cf_sys.JsValue,
  class_name : String,
  do_state : @cf_sys.JsValue,
  env : @cf_sys.JsValue,
  owner : @cf_sys.JsValue,
  alarm_info : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (state, cls, doState, env, owner, info) => {
  #|   const fn = state.sink && state.sink.doAlarm && state.sink.doAlarm[cls];
  #|   if (typeof fn !== "function") throw new Error("No doAlarm handler");
  #|   return fn(doState, env, owner, info);
  #| }

///|
extern "js" fn js_make_alarm_info(
  retry_count : Int32,
  is_retry : Bool,
) -> @cf_sys.JsValue =
  #| (retryCount, isRetry) => ({ retryCount, isRetry })

///|
async test "P0 #8/#11/#12a: DO container(), ExportsContext, ambient exports, and alarm_info()" {
  let no_container_ctx = DurableObjectContext::from_js_state(
    "MyDo",
    js_make_do_state_with_exports_and_container(false),
  )
  assert_eq(no_container_ctx.container() is None, true)
  assert_eq(no_container_ctx.alarm_info(), None)

  let with_container_ctx = DurableObjectContext::from_js_state(
    "MyDo",
    js_make_do_state_with_exports_and_container(true),
  )
  assert_eq(with_container_ctx.container() is Some(_), true)

  // DO-to-DO and DO-to-Service via ExportsContext trait on DurableObjectContext
  let peer_id = DurableObjectNamespace::from_exports(
    with_container_ctx, "PeerDo",
  ).new_unique_id()
  assert_eq(peer_id, "peer-id-1")
  let _ = ServiceFetcher::from_exports(with_container_ctx, "PeerSvc").raw_fetcher()

  // Ambient exports
  let prev = js_install_ambient_exports()
  let ambient_id = DurableObjectNamespace::from_ambient_exports("AmbientDo").new_unique_id()
  let _ = ServiceFetcher::from_ambient_exports("AmbientSvc").raw_fetcher()
  js_restore_ambient_exports(prev)
  assert_eq(ambient_id, "ambient-id-1")

  // alarm_info captured from doAlarm 4th argument
  let sink_state = js_install_queue_sink()
  let seen_info : Ref[AlarmInfo?] = { val: None, }
  on_durable_object_alarm("AlarmDo", fn(ctx) {
    seen_info.val = ctx.alarm_info()
  })
  let _ = @cf_sys.await_promise(
    @cf_sys.JsPromise::from_js_value(
      js_invoke_do_alarm_with_info(
        sink_state,
        "AlarmDo",
        js_make_do_state_with_exports_and_container(false),
        js_make_mock_env(),
        @cf_sys.js_object_new(),
        js_make_alarm_info(3, true),
      ),
    ),
  )
  assert_eq(seen_info.val, Some({ retry_count: 3, is_retry: true, }))

  let _ = @cf_sys.await_promise(
    @cf_sys.JsPromise::from_js_value(
      js_invoke_do_alarm_with_info(
        sink_state,
        "AlarmDo",
        js_make_do_state_with_exports_and_container(false),
        js_make_mock_env(),
        @cf_sys.js_object_new(),
        @cf_sys.js_undefined(),
      ),
    ),
  )
  assert_eq(seen_info.val, None)
  js_restore_queue_sink(sink_state)
}
