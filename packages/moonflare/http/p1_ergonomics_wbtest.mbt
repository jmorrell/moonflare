///|
#derive(ToJson, FromJson, Eq, Debug)
struct P1Event {
  kind : String
  seq : Int32
}

///|
extern "js" fn js_make_mock_request(
  url : String,
  http_method : String,
  header_pairs : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (url, method, pairs) => {
  #|   const headers = new Headers();
  #|   for (const [k, v] of pairs) headers.append(k, v);
  #|   return new Request(url, { method, headers });
  #| }

///|
extern "js" fn js_make_native_response(
  body : String,
  status : Int32,
  content_type : String,
) -> @cf_sys.JsValue =
  #| (body, status, ct) => new Response(body, { status, headers: { "content-type": ct } })

///|
extern "js" fn js_make_stream_only_response(
  body : String,
  status : Int32,
  content_type : String,
) -> @cf_sys.JsValue =
  #| (body, status, ct) => {
  #|   const data = new TextEncoder().encode(body);
  #|   const stream = new ReadableStream({
  #|     start(c) {
  #|       c.enqueue(data);
  #|       c.close();
  #|     },
  #|   });
  #|   return { status, headers: new Headers({ "content-type": ct }), body: stream, bodyUsed: false };
  #| }

///|
extern "js" fn js_make_p1_mock_ws() -> @cf_sys.JsValue =
  #| () => {
  #|   const ws = {
  #|     sent: [],
  #|     closed: [],
  #|     throwOnClose: false,
  #|     send(msg) { this.sent.push(msg); },
  #|     close(code, reason) {
  #|       if (this.throwOnClose) throw new Error("already closed");
  #|       this.closed.push({ code, reason });
  #|     },
  #|   };
  #|   return ws;
  #| }

///|
extern "js" fn js_ws_sent_count(ws : @cf_sys.JsValue) -> Int32 =
  #| (ws) => ws.sent.length

///|
extern "js" fn js_ws_sent_at(ws : @cf_sys.JsValue, idx : Int32) -> String =
  #| (ws, idx) => String(ws.sent[idx])

///|
extern "js" fn js_ws_set_throw_on_close(
  ws : @cf_sys.JsValue,
  flag : Bool,
) -> Unit =
  #| (ws, flag) => { ws.throwOnClose = flag; }

///|
extern "js" fn js_ws_closed_codes(ws : @cf_sys.JsValue) -> FixedArray[Int32] =
  #| (ws) => ws.closed.map((c) => c.code)

///|
extern "js" fn js_ws_closed_reason_at(
  ws : @cf_sys.JsValue,
  idx : Int32,
) -> String =
  #| (ws, idx) => String(ws.closed[idx].reason ?? "")

///|
extern "js" fn js_make_mock_r2_bucket() -> @cf_sys.JsValue =
  #| () => {
  #|   const store = new Map();
  #|   const state = { cancelled: 0, lastOptions: null };
  #|   const putItem = (key, text, contentType, etag, cacheControl) => {
  #|     store.set(key, {
  #|       bytes: new TextEncoder().encode(text),
  #|       contentType,
  #|       etag,
  #|       httpEtag: `"${etag}"`,
  #|       cacheControl,
  #|     });
  #|   };
  #|   putItem("hello.txt", "hello r2 world", "text/plain; charset=utf-8", "abc123", "max-age=60");
  #|   putItem("no-ct.bin", "rawdata", undefined, "raw999", undefined);
  #|   const bucket = {
  #|     __state: state,
  #|     async get(key, options) {
  #|       state.lastOptions = options ?? null;
  #|       const item = store.get(key);
  #|       if (!item) return null;
  #|       const onlyIf = options && options.onlyIf;
  #|       if (onlyIf) {
  #|         if (typeof onlyIf.etagDoesNotMatch === "string") {
  #|           if (onlyIf.etagDoesNotMatch === item.etag || onlyIf.etagDoesNotMatch === "*") {
  #|             return {
  #|               key,
  #|               etag: item.etag,
  #|               httpEtag: item.httpEtag,
  #|               size: item.bytes.byteLength,
  #|               writeHttpMetadata(h) {
  #|                 if (item.contentType) h.set("content-type", item.contentType);
  #|                 if (item.cacheControl) h.set("cache-control", item.cacheControl);
  #|               },
  #|             };
  #|           }
  #|         } else if (typeof onlyIf.get === "function") {
  #|           const inm = onlyIf.get("if-none-match");
  #|           if (inm && inm.includes(item.httpEtag)) {
  #|             return {
  #|               key,
  #|               etag: item.etag,
  #|               httpEtag: item.httpEtag,
  #|               size: item.bytes.byteLength,
  #|               writeHttpMetadata(h) {
  #|                 if (item.cacheControl) h.set("cache-control", item.cacheControl);
  #|               },
  #|             };
  #|           }
  #|         }
  #|       }
  #|       let slice = item.bytes;
  #|       let rangeObj = undefined;
  #|       if (options && options.range && typeof options.range.get === "function") {
  #|         const r = options.range.get("range");
  #|         const m = r && /^bytes=(\d+)-(\d+)$/.exec(r);
  #|         if (m) {
  #|           const start = Number(m[1]);
  #|           const end = Number(m[2]);
  #|           slice = item.bytes.slice(start, end + 1);
  #|           rangeObj = { offset: start, length: slice.byteLength };
  #|         }
  #|       }
  #|       const body = new ReadableStream({
  #|         start(c) {
  #|           c.enqueue(slice);
  #|           c.close();
  #|         },
  #|         cancel() {
  #|           state.cancelled += 1;
  #|         },
  #|       });
  #|       return {
  #|         key,
  #|         etag: item.etag,
  #|         httpEtag: item.httpEtag,
  #|         size: item.bytes.byteLength,
  #|         range: rangeObj,
  #|         body,
  #|         writeHttpMetadata(h) {
  #|           if (item.contentType) h.set("content-type", item.contentType);
  #|           if (item.cacheControl) h.set("cache-control", item.cacheControl);
  #|         },
  #|       };
  #|     },
  #|   };
  #|   return bucket;
  #| }

///|
extern "js" fn js_r2_cancelled_count(bucket : @cf_sys.JsValue) -> Int32 =
  #| (b) => b.__state.cancelled

///|
extern "js" fn js_make_mock_fetcher() -> @cf_sys.JsValue =
  #| () => {
  #|   return {
  #|     tag: "svc-binding",
  #|     async fetch(input, init) {
  #|       const req = input instanceof Request ? input : new Request(String(input), init);
  #|       const body = req.method === "GET" || req.method === "HEAD" ? "" : await req.text();
  #|       const payload = {
  #|         tag: this.tag,
  #|         method: req.method,
  #|         url: req.url,
  #|         xTest: req.headers.get("x-test"),
  #|         body,
  #|       };
  #|       return new Response(JSON.stringify(payload), {
  #|         status: 200,
  #|         headers: { "content-type": "application/json" },
  #|       });
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_make_mock_cache() -> @cf_sys.JsValue =
  #| () => {
  #|   const entries = new Map();
  #|   const keyOf = (input) => (input instanceof Request ? `${input.method}:${input.url}` : `GET:${String(input)}`);
  #|   return {
  #|     async match(input, opts) {
  #|       if (opts && opts.ignoreMethod) {
  #|         const url = input instanceof Request ? input.url : String(input);
  #|         for (const [k, v] of entries.entries()) {
  #|           if (k.endsWith(`:${url}`)) return v.clone();
  #|         }
  #|         return undefined;
  #|       }
  #|       const hit = entries.get(keyOf(input));
  #|       return hit ? hit.clone() : undefined;
  #|     },
  #|     async put(input, resp) {
  #|       entries.set(keyOf(input), resp.clone());
  #|     },
  #|   };
  #| }

///|
async test "p1 Request::json_or_400 on js" {
  let ok_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/"),
    body=@cf_sys.encode_utf8("{\"kind\":\"ping\",\"seq\":7}"),
  )
  let ev : P1Event = ok_req.json_or_400() catch {
    _ => fail("expected valid json_or_400")
  }
  assert_eq(ev, { kind: "ping", seq: 7, })

  let bad_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/"),
    body=@cf_sys.encode_utf8("not-json"),
  )
  let err1 : HttpError? = try {
    let _ : P1Event = bad_req.json_or_400()
    None
  } catch {
    HttpError::HttpError(..) as e => Some(e)
    _ => None
  }
  match err1 {
    Some(e) => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"invalid_json\""))
    }
    None => fail("expected invalid_json HttpError")
  }

  let val_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/"),
    body=@cf_sys.encode_utf8("{\"kind\":\"ping\"}"),
  )
  let err2 : HttpError? = try {
    let _ : P1Event = val_req.json_or_400()
    None
  } catch {
    HttpError::HttpError(..) as e => Some(e)
    _ => None
  }
  match err2 {
    Some(e) => {
      assert_eq(e.status(), 400)
      assert_true(e.to_response().body_text().contains("\"validation_error\""))
    }
    None => fail("expected validation_error HttpError")
  }
}

///|
async test "p1 Request::with_header and with_query on native Request propagate to to_js_request" {
  let raw = js_make_mock_request(
    "https://example.com/api?a=1",
    "GET",
    @cf_sys.headers_init_to_js([("x-orig", "v1"), ("x-over", "old")]),
  )
  let req = Request::from_js(raw)
  let updated = req
    .with_header("x-over", "new")
    .with_header("x-extra", "yes")
    .with_query([("b", "two words")])
  assert_eq(req.header("x-over"), Some("old"))
  assert_eq(req.query("a"), Some("1"))
  assert_eq(updated.header("x-orig"), Some("v1"))
  assert_eq(updated.header("x-over"), Some("new"))
  assert_eq(updated.header("x-extra"), Some("yes"))
  assert_eq(updated.query("a"), None)
  assert_eq(updated.query("b"), Some("two words"))

  let js_out = updated.to_js_request()
  let wrapped = Request::from_js(js_out)
  assert_eq(wrapped.url.pathname, "/api")
  assert_eq(wrapped.query("b"), Some("two words"))
  assert_eq(wrapped.header("x-orig"), Some("v1"))
  assert_eq(wrapped.header("x-over"), Some("new"))
  assert_eq(wrapped.header("x-extra"), Some("yes"))
}

///|
async test "p1 SseWriter::send_json and send_value on js" {
  let (stream, writer) = create_stream_pair()
  @cf_sys.run_async(async fn() noraise {
    let sse = SseWriter::new(writer)
    let _ = sse.send_json({ "ok": true }, event="status", id="1", retry=1000) catch {
      _ => ()
    }
    let ev : P1Event = { kind: "tick", seq: 2, }
    let _ = sse.send_value(ev, event="ev") catch { _ => () }
    let _ = sse.close() catch { _ => () }
  })
  let out = @cf_sys.decode_utf8_lossy(stream.read_all())
  assert_eq(
    out, "event: status\nid: 1\nretry: 1000\ndata: {\"ok\":true}\n\nevent: ev\ndata: {\"kind\":\"tick\",\"seq\":2}\n\n",
  )
}

///|
async test "p1 serve_r2 handles 200, fallback ct, 404, 304, multi-etag, 206, HEAD, and 405" {
  let raw_bucket = js_make_mock_r2_bucket()
  let bucket = @cf_sys.R2Bucket::from_js_value(raw_bucket)

  // 200 with metadata + cache-control + caller header override
  let r_ok = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/hello.txt")),
    bucket,
    "hello.txt",
    cache_control="public, max-age=3600",
    fallback_content_type="application/octet-stream",
    headers=[("x-served", "1")],
  )
  assert_eq(r_ok.status(), 200)
  assert_eq(r_ok.header("content-type"), Some("text/plain; charset=utf-8"))
  assert_eq(r_ok.header("etag"), Some("\"abc123\""))
  assert_eq(r_ok.header("cache-control"), Some("public, max-age=3600"))
  assert_eq(r_ok.header("x-served"), Some("1"))
  assert_eq(r_ok.read_text(), "hello r2 world")

  // Fallback content-type used when metadata has none
  let r_fb = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/no-ct.bin")),
    bucket,
    "no-ct.bin",
    fallback_content_type="application/custom",
  )
  assert_eq(r_fb.status(), 200)
  assert_eq(r_fb.header("content-type"), Some("application/custom"))
  assert_eq(r_fb.read_text(), "rawdata")

  // 404 on missing key (preserves caller headers)
  let r_404 = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/missing")),
    bucket,
    "missing",
    headers=[("access-control-allow-origin", "*")],
  )
  assert_eq(r_404.status(), 404)
  assert_eq(r_404.header("access-control-allow-origin"), Some("*"))

  // 304 on weak If-None-Match
  let r_304 = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/hello.txt"), headers=[
      ("If-None-Match", "W/\"abc123\""),
    ]),
    bucket,
    "hello.txt",
    cache_control="public, max-age=300",
    headers=[("x-cond", "hit")],
  )
  assert_eq(r_304.status(), 304)
  assert_eq(r_304.header("etag"), Some("\"abc123\""))
  assert_eq(r_304.header("cache-control"), Some("public, max-age=300"))
  assert_eq(r_304.header("x-cond"), Some("hit"))
  assert_eq(r_304.read_bytes(), b"")

  // 304 on multi-etag If-None-Match (falls back to req.headers())
  let r_304_multi = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/hello.txt"), headers=[
      ("If-None-Match", "\"other\", \"abc123\""),
    ]),
    bucket,
    "hello.txt",
  )
  assert_eq(r_304_multi.status(), 304)

  // 200 on mismatched If-None-Match
  let r_miss_etag = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/hello.txt"), headers=[
      ("If-None-Match", "\"nope\""),
    ]),
    bucket,
    "hello.txt",
  )
  assert_eq(r_miss_etag.status(), 200)
  assert_eq(r_miss_etag.read_text(), "hello r2 world")

  // 206 on Range header
  let r_206 = serve_r2(
    Request::new(Method::Get, Url::parse("https://example.com/hello.txt"), headers=[
      ("Range", "bytes=6-7"),
    ]),
    bucket,
    "hello.txt",
  )
  assert_eq(r_206.status(), 206)
  assert_eq(r_206.header("content-range"), Some("bytes 6-7/14"))
  assert_eq(r_206.read_text(), "r2")

  // HEAD strips and cancels body
  let cancelled_before = js_r2_cancelled_count(raw_bucket)
  let r_head = serve_r2(
    Request::new(Method::Head, Url::parse("https://example.com/hello.txt")),
    bucket,
    "hello.txt",
  )
  assert_eq(r_head.status(), 200)
  assert_eq(r_head.header("etag"), Some("\"abc123\""))
  assert_eq(r_head.read_bytes(), b"")
  assert_eq(js_r2_cancelled_count(raw_bucket), cancelled_before + 1)

  // 405 on POST
  let r_405 = serve_r2(
    Request::new(Method::Post, Url::parse("https://example.com/hello.txt")),
    bucket,
    "hello.txt",
  )
  assert_eq(r_405.status(), 405)
  assert_eq(r_405.header("allow"), Some("GET, HEAD"))
}

///|
async test "p1 fetch_via, cache_match, cache_put on js" {
  let fetcher = @cf_sys.Fetcher::from_js_value(js_make_mock_fetcher())
  let r1 = fetch_via(fetcher, "https://internal.local/ping", headers=[
    ("x-test", "str"),
  ])
  let j1 = r1.read_json()
  assert_eq(j1, {
    "tag": "svc-binding",
    "method": "GET",
    "url": "https://internal.local/ping",
    "xTest": "str",
    "body": "",
  })

  let r2 = fetch_via(
    fetcher,
    Url::parse("https://internal.local/items"),
    http_method=Method::Post,
    headers=[("x-test", "url")],
    body=@cf_sys.encode_utf8("payload"),
  )
  let j2 = r2.read_json()
  assert_eq(j2, {
    "tag": "svc-binding",
    "method": "POST",
    "url": "https://internal.local/items",
    "xTest": "url",
    "body": "payload",
  })

  let req_in = Request::new(
    Method::Put,
    Url::parse("https://internal.local/obj"),
    headers=[("x-test", "req")],
    body=@cf_sys.encode_utf8("reqbody"),
  )
  let r3 = fetch_via(fetcher, req_in)
  let j3 = r3.read_json()
  assert_eq(j3, {
    "tag": "svc-binding",
    "method": "PUT",
    "url": "https://internal.local/obj",
    "xTest": "req",
    "body": "reqbody",
  })

  let cache = @cf_sys.Cache::from_js_value(js_make_mock_cache())
  assert_true(cache_match(cache, "https://example.com/page") is None)
  let resp = Response::text("cached-body", headers=[("x-c", "1")])
  cache_put(cache, "https://example.com/page", resp)

  let hit1 = match cache_match(cache, Url::parse("https://example.com/page")) {
    Some(r) => r
    None => fail("expected cache hit")
  }
  assert_eq(hit1.read_text(), "cached-body")
  assert_eq(hit1.header("x-c"), Some("1"))

  let post_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/page"),
  )
  assert_true(cache_match(cache, post_req) is None)
  let hit2 = match
    cache_match(
      cache,
      post_req,
      options=@cf_sys.CacheQueryOptions::new(ignore_method=true),
    ) {
    Some(r) => r
    None => fail("expected cache hit with ignore_method")
  }
  assert_eq(hit2.read_text(), "cached-body")
}

///|
async test "p1 Response::clone on stream and native responses" {
  // Stream teeing
  let streamed = Response::stream(
    ReadableStream::from_bytes(@cf_sys.encode_utf8("stream-clone")),
    content_type="text/plain",
  )
  let streamed_copy = streamed.clone()
  assert_eq(streamed.read_text(), "stream-clone")
  assert_eq(streamed_copy.read_text(), "stream-clone")
  assert_eq(streamed_copy.header("content-type"), Some("text/plain"))

  // Native V8 Response clone + header override
  let native = Response::from_js(
    js_make_native_response("native-clone", 200, "text/plain"),
  ).with_header("x-clone", "ok")
  let native_copy = native.clone()
  assert_eq(native.read_text(), "native-clone")
  assert_eq(native_copy.read_text(), "native-clone")
  assert_eq(native_copy.header("x-clone"), Some("ok"))

  // Already-consumed native Response fails cleanly
  let consumed_err = try {
    let _ = native.clone()
    false
  } catch {
    _ => true
  }
  assert_true(consumed_err)

  // Native mock without .clone() falls back to stream teeing
  let mock_native = Response::from_js(
    js_make_stream_only_response("tee-fallback", 200, "text/plain"),
  )
  let mock_copy = mock_native.clone()
  assert_eq(mock_native.read_text(), "tee-fallback")
  assert_eq(mock_copy.read_text(), "tee-fallback")
  assert_eq(mock_copy.header("content-type"), Some("text/plain"))

  // WebSocket upgrade response cannot be cloned
  let ws_raw = js_make_p1_mock_ws()
  let ws_resp = Response::from_websocket_js(ws_raw)
  let ws_err = try {
    let _ = ws_resp.clone()
    false
  } catch {
    _ => true
  }
  assert_true(ws_err)
}

///|
test "p1 WebSocket Eq, send_json, send_value, and acknowledge_close" {
  let raw1 = js_make_p1_mock_ws()
  let raw2 = js_make_p1_mock_ws()
  let ws1 = WebSocket::from_js(raw1)
  let ws1_alias = WebSocket::from_js(raw1)
  let ws2 = WebSocket::from_js(raw2)

  assert_true(ws1 == ws1_alias)
  assert_true(ws1 != ws2)

  ws1.send_json({ "hello": "ws" }) catch {
    _ => fail("send_json failed")
  }
  let ev : P1Event = { kind: "ping", seq: 9, }
  ws1.send_value(ev) catch {
    _ => fail("send_value failed")
  }
  assert_eq(js_ws_sent_count(raw1), 2)
  assert_eq(js_ws_sent_at(raw1, 0), "{\"hello\":\"ws\"}")
  assert_eq(js_ws_sent_at(raw1, 1), "{\"kind\":\"ping\",\"seq\":9}")

  // Reserved and out-of-range close codes clamp to 1000; valid codes pass through
  for code in [1004, 1005, 1006, 1015, 999, 1016, 2999, 5000] {
    ws1.acknowledge_close(code~, reason="bye")
  }
  for code in [1000, 1001, 3000, 4999] {
    ws1.acknowledge_close(code~, reason="ok")
  }
  assert_eq(js_ws_closed_codes(raw1), [
    1000, 1000, 1000, 1000, 1000, 1000, 1000, 1000, 1000, 1001, 3000, 4999,
  ])
  assert_eq(js_ws_closed_reason_at(raw1, 0), "bye")
  assert_eq(js_ws_closed_reason_at(raw1, 11), "ok")

  // Swallows already-closed errors cleanly
  js_ws_set_throw_on_close(raw2, true)
  ws2.acknowledge_close(code=1000, reason="done")
  assert_eq(js_ws_closed_codes(raw2), [])
}
