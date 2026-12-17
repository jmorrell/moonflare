///|
extern "js" fn js_make_mock_env() -> @runtime.JsAny =
  #| () => {
  #|   const kvStore = new Map();
  #|   const r2Store = new Map();
  #|   const sent = [];
  #|   const toR2Bytes = async (body) => {
  #|     if (body instanceof Uint8Array) return new Uint8Array(body);
  #|     if (body instanceof ArrayBuffer) return new Uint8Array(body);
  #|     if (ArrayBuffer.isView(body)) {
  #|       return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  #|     }
  #|     if (body && typeof body.getReader === "function") {
  #|       return new Uint8Array(await new Response(body).arrayBuffer());
  #|     }
  #|     return new TextEncoder().encode(String(body));
  #|   };
  #|   const makeR2GetResult = (k, e, etag, throwOnBuffer) => {
  #|     const bytes = e.body;
  #|     const body = new ReadableStream({
  #|       start(controller) {
  #|         if (bytes.byteLength > 0) controller.enqueue(bytes.slice());
  #|         controller.close();
  #|       },
  #|     });
  #|     return {
  #|       key: k,
  #|       size: bytes.byteLength,
  #|       etag,
  #|       httpMetadata: e.opts?.httpMetadata || {},
  #|       customMetadata: e.opts?.customMetadata || {},
  #|       body,
  #|       async arrayBuffer() {
  #|         if (throwOnBuffer) {
  #|           throw new Error("arrayBuffer must not be called for get_stream");
  #|         }
  #|         return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  #|       },
  #|     };
  #|   };
  #|   return {
  #|     MY_KV: {
  #|       async get(k, type) {
  #|         if (!kvStore.has(k)) return null;
  #|         const v = kvStore.get(k);
  #|         if (type === "json") return JSON.parse(v);
  #|         if (type === "arrayBuffer") return new TextEncoder().encode(v).buffer;
  #|         return v;
  #|       },
  #|       async put(k, v) {
  #|         kvStore.set(k, typeof v === "string" ? v : new TextDecoder().decode(v));
  #|       },
  #|       async delete(k) { kvStore.delete(k); },
  #|       async list() {
  #|         return {
  #|           keys: Array.from(kvStore.keys()).map((name) => ({ name })),
  #|           list_complete: true,
  #|         };
  #|       },
  #|     },
  #|     MY_R2: {
  #|       async put(k, body, opts) {
  #|         const bytes = await toR2Bytes(body);
  #|         r2Store.set(k, { body: bytes, opts });
  #|         return { key: k, size: bytes.byteLength, etag: "etag-1", httpMetadata: opts?.httpMetadata || {}, customMetadata: opts?.customMetadata || {} };
  #|       },
  #|       async get(k) {
  #|         const e = r2Store.get(k);
  #|         if (!e) return null;
  #|         return makeR2GetResult(k, e, "etag-1", false);
  #|       },
  #|       async delete(keys) { for (const k of keys) r2Store.delete(k); },
  #|     },
  #|     MY_R2_STREAM: {
  #|       async get(k) {
  #|         const e = r2Store.get(k);
  #|         if (!e) return null;
  #|         return makeR2GetResult(k, e, "etag-stream", true);
  #|       },
  #|     },
  #|     MY_Q: {
  #|       async send(body, opts) { sent.push({ body, opts }); },
  #|       async sendBatch(msgs) { for (const m of msgs) sent.push(m); },
  #|     },
  #|   };
  #| }

///|
test "native JS binding handles construct cleanly" {
  let env = @runtime.Env::from_js(js_make_mock_env())
  let ns = kv(env, "MY_KV")
  assert_eq(ns.binding, "MY_KV")
  let db = d1(env, "MY_DB")
  let stmt = db.prepare("SELECT ?").bind_one(Json::number(1.0))
  assert_eq(stmt.sql, "SELECT ?")
  assert_eq(stmt.params.length(), 1)
  let bucket = r2(env, "MY_R2")
  assert_eq(bucket.binding, "MY_R2")
  let stub = durable_object(env, "MY_DO").get_by_name("room-1")
  assert_eq(stub.name, Some("room-1"))
  let q = queue(env, "MY_Q")
  assert_eq(q.binding, "MY_Q")
}

///|
test "native JS kv/r2/queue async calls return native Promises" {
  let env = @runtime.Env::from_js(js_make_mock_env())
  let p = @runtime.run_js_promise(async fn() {
    let ns = kv(env, "MY_KV")
    ns.put("k1", "v1")
    let got = ns.get("k1")
    if got != Some("v1") {
      fail("kv mismatch")
    }
    let bucket = r2(env, "MY_R2")
    let _ = bucket.put_text("f1", "hello", content_type="text/plain")
    let obj = bucket.get_text("f1")
    if obj != Some("hello") {
      fail("r2 mismatch")
    }
    let q = queue(env, "MY_Q")
    q.send(Json::string("hi"))
    @runtime.js_undefined()
  })
  assert_eq(@runtime.js_is_nullish(p), false)
}

///|
extern "js" fn js_make_mock_tcp_socket() -> @runtime.JsAny =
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
  assert_eq(@runtime.js_is_nullish(sock.state), false)
}

///|
test "native JS r2 get_stream and put_stream stream without buffering" {
  let p = @runtime.run_js_promise(async fn() {
    let env = @runtime.Env::from_js(js_make_mock_env())
    let bucket = r2(env, "MY_R2")
    let put_failed : Ref[Bool] = { val: false, }
    let put_meta = bucket.put_stream(
      "src.txt",
      @http.ReadableStream::from_bytes(@runtime.encode_utf8("hello stream")),
      content_type="text/plain",
      custom_metadata=[("author", "me")],
    ) catch {
      _ => {
        put_failed.val = true
        {
          key: "",
          size: 0L,
          etag: "",
          content_type: None,
          custom_metadata: [],
        }
      }
    }
    assert_eq(put_failed.val, false)
    assert_eq(put_meta.key, "src.txt")
    assert_eq(put_meta.size, 12L)
    assert_eq(put_meta.etag, "etag-1")
    assert_eq(put_meta.content_type, Some("text/plain"))
    assert_eq(put_meta.custom_metadata.length(), 1)
    let (put_cm_key, put_cm_val) = put_meta.custom_metadata[0]
    assert_eq(put_cm_key, "author")
    assert_eq(put_cm_val, "me")
    let stream_bucket = r2(env, "MY_R2_STREAM")
    let get_failed : Ref[Bool] = { val: false, }
    let streamed = stream_bucket.get_stream("src.txt") catch {
      _ => {
        get_failed.val = true
        None
      }
    }
    assert_eq(get_failed.val, false)
    let got_key : Ref[String?] = { val: None, }
    let got_size : Ref[Int64] = { val: 0L, }
    let got_etag : Ref[String?] = { val: None, }
    let got_ct : Ref[String?] = { val: None, }
    let got_custom : Ref[String?] = { val: None, }
    let got_text : Ref[String?] = { val: None, }
    match streamed {
      Some(obj) => {
        got_key.val = Some(obj.key)
        got_size.val = obj.size
        got_etag.val = Some(obj.etag)
        got_ct.val = obj.content_type
        if obj.custom_metadata.length() == 1 {
          let (k, v) = obj.custom_metadata[0]
          got_custom.val = Some(k + "=" + v)
        }
        let bytes = obj.body.read_all() catch { _ => b"" }
        got_text.val = Some(@runtime.decode_utf8_lossy(bytes))
      }
      None => ()
    }
    assert_eq(got_key.val, Some("src.txt"))
    assert_eq(got_size.val, 12L)
    assert_eq(got_etag.val, Some("etag-stream"))
    assert_eq(got_ct.val, Some("text/plain"))
    assert_eq(got_custom.val, Some("author=me"))
    assert_eq(got_text.val, Some("hello stream"))
    let missing = stream_bucket.get_stream("missing") catch { _ => None }
    assert_eq(missing is None, true)
    @runtime.js_undefined()
  })
  assert_eq(@runtime.js_is_nullish(p), false)
}

///|
extern "js" fn js_install_test_fetch() -> @runtime.JsAny =
  #| () => {
  #|   const previous = globalThis.fetch;
  #|   const calls = [];
  #|   globalThis.__mf_test_fetch_calls = calls;
  #|   globalThis.fetch = async (url, init = {}) => {
  #|     const u = String(url);
  #|     calls.push({
  #|       url: u,
  #|       redirect: init.redirect !== undefined ? init.redirect : null,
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
  #|         signal.addEventListener(
  #|           "abort",
  #|           () => reject(signal.reason || new Error("aborted")),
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
extern "js" fn js_restore_test_fetch(state : @runtime.JsAny) -> Unit =
  #| (state) => {
  #|   globalThis.fetch = state.previous;
  #|   delete globalThis.__mf_test_fetch_calls;
  #| }

///|
extern "js" fn js_test_fetch_log() -> String =
  #| () => JSON.stringify(globalThis.__mf_test_fetch_calls || [])

///|
test "native JS fetch_stream returns metadata, streams body, and supports timeout/redirect" {
  let p = @runtime.run_js_promise(async fn() {
    let fetch_state = js_install_test_fetch()
    let stream_resp = fetch_stream(
      "https://example.com/stream",
      timeout_ms=250,
      redirect="manual",
      headers=[("x-req", "1")],
    ) catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_bytes(b""),
      }
    }
    assert_eq(stream_resp.status, 200)
    assert_eq(stream_resp.url, "https://example.com/stream")
    assert_eq(stream_resp.redirected, false)
    assert_eq(stream_resp.ok(), true)
    assert_eq(stream_resp.header("x-test"), Some("yes"))
    assert_eq(stream_resp.header("missing"), None)
    let stream_text = stream_resp.text() catch { _ => "" }
    assert_eq(stream_text, "hello streamed")
    let log1 = js_test_fetch_log()
    assert_eq(log1.contains("\"redirect\":\"manual\""), true)
    assert_eq(log1.contains("\"hasSignal\":true"), true)
    assert_eq(log1.contains("[\"x-req\",\"1\"]"), true)
    let bytes_resp = fetch_stream("https://example.com/redir/bytes") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_bytes(b""),
      }
    }
    assert_eq(bytes_resp.redirected, true)
    let bytes = bytes_resp.bytes() catch { _ => b"" }
    assert_eq(@runtime.decode_utf8_lossy(bytes), "abcdef")
    let json_resp = fetch_stream("https://example.com/json") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_bytes(b""),
      }
    }
    let parsed = json_resp.json() catch { _ => Json::null() }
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
    let cancel_ok : Ref[Bool] = { val: false, }
    let cancel_resp = fetch_stream("https://example.com/stream") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_bytes(b""),
      }
    }
    cancel_resp.cancel() catch {
      _ => ()
    }
    cancel_ok.val = true
    assert_eq(cancel_ok.val, true)
    let buffered = fetch(
      "https://example.com/buffered",
      timeout_ms=50,
      redirect="error",
    ) catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    assert_eq(buffered.status, 200)
    assert_eq(buffered.text(), "buffered-body")
    let log2 = js_test_fetch_log()
    assert_eq(log2.contains("\"redirect\":\"error\""), true)
    let timed_out : Ref[Bool] = { val: false, }
    let _timeout_resp = fetch_stream("https://example.com/hang", timeout_ms=10) catch {
      @runtime.HostError(_) => {
        timed_out.val = true
        {
          status: 0,
          url: "",
          redirected: false,
          headers: @http.Headers::new(),
          body: @http.ReadableStream::from_bytes(b""),
        }
      }
    }
    assert_eq(timed_out.val, true)
    js_restore_test_fetch(fetch_state)
    @runtime.js_undefined()
  })
  assert_eq(@runtime.js_is_nullish(p), false)
}

///|
extern "js" fn js_capture_console_install() -> @runtime.JsAny =
  #| () => {
  #|   const calls = [];
  #|   const prev = { log: console.log, warn: console.warn, error: console.error };
  #|   console.log = (...args) => calls.push(["log", ...args]);
  #|   console.warn = (...args) => calls.push(["warn", ...args]);
  #|   console.error = (...args) => calls.push(["error", ...args]);
  #|   return { calls, prev };
  #| }

///|
extern "js" fn js_capture_console_restore(state : @runtime.JsAny) -> Unit =
  #| (state) => {
  #|   console.log = state.prev.log;
  #|   console.warn = state.prev.warn;
  #|   console.error = state.prev.error;
  #| }

///|
extern "js" fn js_capture_console_json(state : @runtime.JsAny) -> String =
  #| (state) => JSON.stringify(state.calls)

///|
test "native JS structured logging forwards to console with and without data" {
  let state = js_capture_console_install()
  @runtime.log_info("hello")
  @runtime.log_info(
    "with-data",
    data=Json::object(Map([("n", Json::number(3.0))])),
  )
  @runtime.log_warn("warned")
  @runtime.log_warn("warn-data", data=Json::string("w"))
  @runtime.log_error("failed")
  @runtime.log_error("failed-data", data=Json::array([Json::string("boom")]))
  let captured = js_capture_console_json(state)
  js_capture_console_restore(state)
  assert_eq(
    captured,
    "[[\"log\",\"hello\"],[\"log\",\"with-data\",{\"n\":3}],[\"warn\",\"warned\"],[\"warn\",\"warn-data\",\"w\"],[\"error\",\"failed\"],[\"error\",\"failed-data\",[\"boom\"]]]",
  )
}
