///|
extern "js" fn js_make_mock_env() -> @cf_sys.JsValue =
  #| () => ({})

///|
test "native JS binding handles construct cleanly" {
  let env = @runtime.Env::from_js(js_make_mock_env())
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
  // The JS target must never use the legacy globalThis.__mf_tcp_sockets map.
  assert_eq(js_has_mf_tcp_sockets(), false)
  let state = js_make_mock_tcp_socket()
  let sock : TcpSocket = { state, }
  assert_eq(@cf_sys.js_is_nullish(sock.state), false)
}

///|
extern "js" fn js_install_test_fetch() -> @cf_sys.JsValue =
  #| () => {
  #|   const previous = globalThis.fetch;
  #|   const calls = [];
  #|   globalThis.__mf_test_fetch_calls = calls;
  #|   globalThis.fetch = async (url, init = {}) => {
  #|     const u = String(url);
  #|     calls.push({
  #|       url: u,
  #|       redirect: init.redirect !== undefined ? init.redirect : null,
  #|       cf: init.cf !== undefined ? init.cf : null,
  #|       hasSignal: !!init.signal,
  #|       method: init.method || "GET",
  #|       headers: init.headers
  #|         ? Array.from(new Headers(init.headers).entries())
  #|         : [],
  #|     });
  #|     if (u.includes("/hang")) {
  #|       return await new Promise((_, reject) => {
  #|         const signal = init.signal;
  #|         if (!signal) return;
  #|         if (signal.aborted) {
  #|           reject(signal.reason || new Error("aborted"));
  #|           return;
  #|         }
  #|         const keepalive = setTimeout(() => {}, 1000);
  #|         signal.addEventListener(
  #|           "abort",
  #|           () => {
  #|             clearTimeout(keepalive);
  #|             reject(signal.reason || new Error("aborted"));
  #|           },
  #|           { once: true },
  #|         );
  #|       });
  #|     }
  #|     const textEncoder = new TextEncoder();
  #|     const chunks = u.includes("/stream")
  #|       ? ["hello ", "streamed"]
  #|       : u.includes("/bytes")
  #|         ? ["abc", "def"]
  #|         : u.includes("/json")
  #|           ? ["{\"ok\":true}"]
  #|           : ["buffered-body"];
  #|     const body = new ReadableStream({
  #|       start(controller) {
  #|         for (const chunk of chunks) {
  #|           controller.enqueue(textEncoder.encode(chunk));
  #|         }
  #|         controller.close();
  #|       },
  #|     });
  #|     const response = new Response(body, {
  #|       status: u.includes("/manual") ? 302 : 200,
  #|       headers: {
  #|         "content-type": "text/plain",
  #|         "x-test": "yes",
  #|         ...(u.includes("/manual") ? { location: "/next" } : {}),
  #|       },
  #|     });
  #|     Object.defineProperty(response, "url", { value: u });
  #|     Object.defineProperty(response, "redirected", { value: u.includes("/redir") });
  #|     return response;
  #|   };
  #|   return { previous, calls };
  #| }

///|
extern "js" fn js_restore_test_fetch(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   globalThis.fetch = state.previous;
  #|   delete globalThis.__mf_test_fetch_calls;
  #| }

///|
extern "js" fn js_test_fetch_log() -> String =
  #| () => JSON.stringify(globalThis.__mf_test_fetch_calls || [])

///|
async test "native JS fetch returns streaming @http.Response with metadata, body consumers, cancel, cf options, and timeout/redirect" {
  let fetch_state = js_install_test_fetch()
  defer js_restore_test_fetch(fetch_state)
  let stream_resp = fetch(
    "https://example.com/stream",
    timeout_ms=250,
    redirect="manual",
    headers=[("x-req", "1")],
  )
  assert_eq(stream_resp.status(), 200)
  assert_eq(stream_resp.url(), "https://example.com/stream")
  assert_eq(stream_resp.redirected(), false)
  assert_eq(stream_resp.ok(), true)
  assert_eq(stream_resp.header("x-test"), Some("yes"))
  assert_eq(stream_resp.header("missing"), None)
  assert_eq(stream_resp.headers().get("x-test"), Some("yes"))
  let stream_text = stream_resp.read_text()
  assert_eq(stream_text, "hello streamed")
  let log1 = js_test_fetch_log()
  assert_eq(log1.contains("\"redirect\":\"manual\""), true)
  assert_eq(log1.contains("\"hasSignal\":true"), true)
  assert_eq(log1.contains("[\"x-req\",\"1\"]"), true)

  let bytes_resp = fetch("https://example.com/redir/bytes", headers={
    "x-map": "2",
  })
  assert_eq(bytes_resp.redirected(), true)
  let bytes = bytes_resp.read_bytes()
  assert_eq(@runtime.decode_utf8_lossy(bytes), "abcdef")
  let log_map = js_test_fetch_log()
  assert_eq(log_map.contains("[\"x-map\",\"2\"]"), true)

  let json_resp = fetch("https://example.com/json")
  let parsed = json_resp.read_json()
  let json_ok : Ref[Bool] = { val: false, }
  match parsed {
    Object(obj) =>
      match obj.get("ok") {
        Some(True) => json_ok.val = true
        _ => ()
      }
    _ => ()
  }
  assert_eq(json_ok.val, true)

  let cancel_resp = fetch("https://example.com/stream")
  assert_true(cancel_resp.body() is Some(_))
  cancel_resp.cancel()

  let cf_opts = @cf_sys.RequestInitCfProperties::new(
    cache_everything=true,
    cache_ttl=120.0,
    polish=@cf_sys.RequestInitCfPropertiesPolish::Lossless,
  )
  let buffered = fetch(
    "https://example.com/buffered",
    timeout_ms=50,
    redirect="error",
    cf=cf_opts,
  )
  assert_eq(buffered.status(), 200)
  assert_eq(buffered.read_text(), "buffered-body")
  let log2 = js_test_fetch_log()
  assert_eq(log2.contains("\"redirect\":\"error\""), true)
  assert_true(log2.contains("\"cacheEverything\":true"))
  assert_true(log2.contains("\"cacheTtl\":120"))
  assert_true(log2.contains("\"polish\":\"lossless\""))

  let timed_out = try {
    let _ = fetch("https://example.com/hang", timeout_ms=10)
    false
  } catch {
    _ => true
  }
  assert_eq(timed_out, true)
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
  @runtime.log_info("hello")
  @runtime.log_info("with-data", data={ "n": 3 })
  @runtime.log_warn("warned")
  @runtime.log_warn("warn-data", data=Json::string("w"))
  @runtime.log_error("failed")
  @runtime.log_error("failed-data", data=Json::array([Json::string("boom")]))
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
  #|   const u8Slice = new Uint8Array(backing, 1, 3); // [10, 20, 30]
  #|   const dataView = new DataView(backing, 2, 3); // [20, 30, 40]
  #|   const i16Backing = new Uint8Array([0, 0, 0x01, 0x02, 0x03, 0x04, 0, 0]).buffer;
  #|   const i16View = new Int16Array(i16Backing, 2, 2); // bytes [1, 2, 3, 4]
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
    // Call retry BEFORE ack_all so native call order is preserved (H3).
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

  // Immediate execution also means earlier acks survive if the handler raises later.
  let sink_state2 = js_install_queue_sink()
  on_queue((batch, _env, _ctx) => {
    batch.ack("m-u8")
    raise @cf_sys.CfError::from_message("mid-batch boom")
  })
  let holder2 = js_make_queue_parity_batch()
  let failed : Ref[Bool] = { val: false }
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
extern "js" fn js_make_mock_ws() -> @cf_sys.JsValue =
  #| () => {
  #|   let att = null;
  #|   return {
  #|     serializeAttachment(v) { att = v; },
  #|     deserializeAttachment() { return att; },
  #|   };
  #| }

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
async test "lossless StructuredValue across WebSocket attachments, Workflows, and Workers RPC" {
  let payload = StructuredValue::Object({
    "big": StructuredValue::BigInt(9223372036854775807N),
    "bin": StructuredValue::Bytes(b"\x00\xde\xad\xff"),
    "when": StructuredValue::Date(1735689600000L),
  })

  // WebSocket attachments
  let ws = WebSocket::from_js(js_make_mock_ws())
  ws.serialize_attachment_structured(payload)
  assert_eq(ws.deserialize_attachment_structured(), Some(payload))

  // Workers RPC (Service + Durable Object)
  let env = @runtime.Env::from_js(js_make_mock_rpc_env())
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
  id : Int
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
    { id: 1, name: "alice", note: None },
    { id: 2, name: "bob", note: Some("present") },
  ])
  let first : NullableDoRow? = result.one_as()
  assert_eq(first, Some({ id: 1, name: "alice", note: None }))
}

///|
extern "js" fn js_make_counting_do_env() -> @cf_sys.JsValue =
  #| () => {
  #|   let getCount = 0;
  #|   let lastReq = null;
  #|   const env = {
  #|     MY_DO: {
  #|       idFromName(n) { return { name: n }; },
  #|       get(_id) {
  #|         getCount += 1;
  #|         const idNum = getCount;
  #|         return {
  #|           async echo(x) { return `${idNum}:${x}`; },
  #|           async fetch(req) {
  #|             lastReq = {
  #|               url: req.url,
  #|               method: req.method,
  #|               hdr: req.headers.get("x-fwd"),
  #|               body: await req.text(),
  #|             };
  #|             return new Response("forwarded-ok", { status: 201 });
  #|           },
  #|         };
  #|       },
  #|     },
  #|     SVC: {
  #|       async fetch(req) {
  #|         return new Response(`svc:${req.method}:${new URL(req.url).pathname}:${req.headers.get("x-fwd")}:${await req.text()}`);
  #|       },
  #|     },
  #|   };
  #|   return { env, getCount: () => getCount, getLastReq: () => JSON.stringify(lastReq) };
  #| }

///|
extern "js" fn js_call_int_fn(obj : @cf_sys.JsValue, name : String) -> Int32 =
  #| (obj, name) => obj[name]() | 0

///|
extern "js" fn js_call_str_fn(obj : @cf_sys.JsValue, name : String) -> String =
  #| (obj, name) => String(obj[name]())

///|
async test "M11 & Request forwarding: DurableObjectStub caches JS stub handle and forwards @http.Request" {
  let holder = js_make_counting_do_env()
  let env = @runtime.Env::from_js(@cf_sys.js_object_get(holder, "env"))
  let stub = durable_object(env, "MY_DO").get_by_name("room-1")
  assert_eq(stub.rpc("echo", args=[Json::string("a")]), Json::string("1:a"))
  assert_eq(stub.rpc("echo", args=[Json::string("b")]), Json::string("1:b"))
  // ns.get() must have been called exactly once for this stub!
  assert_eq(js_call_int_fn(holder, "getCount"), 1)

  let req = @http.Request::new(
    @http.Method::Post,
    @http.Url::parse("https://example.com/proxy/item"),
    headers=[("x-fwd", "yes")],
    body=@runtime.encode_utf8("payload-body"),
  )
  let do_resp = stub.fetch_request(req)
  assert_eq(do_resp.status(), 201)
  assert_eq(do_resp.read_text(), "forwarded-ok")
  assert_eq(js_call_int_fn(holder, "getCount"), 1)
  let req_json = js_call_str_fn(holder, "getLastReq")
  assert_true(req_json.contains("\"method\":\"POST\""))
  assert_true(req_json.contains("\"hdr\":\"yes\""))
  assert_true(req_json.contains("\"body\":\"payload-body\""))

  // ServiceFetcher::fetch_request with rewritten pathname
  let sub_req = req.with_pathname("/rewritten")
  let svc_resp = service(env, "SVC").fetch_request(sub_req)
  assert_eq(svc_resp.read_text(), "svc:POST:/rewritten:yes:payload-body")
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
impl Show for CustomInitBoom with output(self, logger) {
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

  // Failure inside block_concurrency_while must reject the JS promise AND re-raise original error
  let caught_custom : Ref[String?] = { val: None }
  let _ = try {
    let _ : Int = ctx1.block_concurrency_while(() => {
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

  // get_or_init caches per JS owner instance, and a new owner runs init fresh
  let init_calls : Ref[Int] = { val: 0 }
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
  // Boundary succeeds
  let _ = ctx.storage.sql.exec_raw("SELECT ?", params=[
    SqlValue::Int(9007199254740991L),
  ])
  // > 2^53-1 raises CfError mentioning Text
  let q = SqlQuery::new()
  q <+ "SELECT \{9007199254740992L}"
  let err1 : Ref[String?] = { val: None }
  let _ = try {
    let _ = ctx.storage.sql.exec_query(q)
    ()
  } catch {
    err => err1.val = Some(err.message())
  }
  assert_true(err1.val.unwrap_or("").contains("Text"))

  let err2 : Ref[String?] = { val: None }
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
extern "js" fn js_throw_in_wf(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }

///|
async test "H1: guarded export resolution and Workflow post-await JS throw reject cleanly" {
  let empty_ctx = @runtime.ExecutionContext::from_js(@cf_sys.js_object_new())
  let do_err : Ref[Bool] = { val: false }
  let _ = try {
    let _ = DurableObjectNamespace::from_exports(empty_ctx, "MissingDo").new_unique_id()
    ()
  } catch {
    err => do_err.val = err.message().contains("MissingDo")
  }
  assert_eq(do_err.val, true)

  let svc_err : Ref[Bool] = { val: false }
  let _ = try {
    let _ = ServiceFetcher::from_exports(empty_ctx, "MissingSvc").raw_fetcher()
    ()
  } catch {
    err => svc_err.val = err.message().contains("MissingSvc")
  }
  assert_eq(svc_err.val, true)

  // Workflow post-await raw JS throw settles as rejection instead of hanging
  let wf_p = run_workflow_promise(async fn() {
    let _ = await_workflow_promise(@cf_sys.js_from_int(1))
    js_throw_in_wf("wf-post-await-boom")
    @cf_sys.js_undefined()
  })
  let wf_err : Ref[String?] = { val: None }
  let _ = try {
    let _ = @cf_sys.await_promise(@cf_sys.JsPromise::from_js_value(wf_p))
    ()
  } catch {
    err => wf_err.val = Some(err.message())
  }
  assert_eq(wf_err.val, Some("wf-post-await-boom"))
}
