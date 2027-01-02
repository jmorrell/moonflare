///|
async test "ReadableStream from_bytes read_bytes, read_all, and cancel on js" {
  let s1 = ReadableStream::from_bytes(@cf_sys.encode_utf8("chunk"))
  let reader = s1.default_reader()
  let first = reader.read_bytes() catch { _ => None }
  match first {
    Some(bytes) => assert_eq(@cf_sys.decode_utf8_lossy(bytes), "chunk")
    None => assert_true(false)
  }
  let eof = reader.read_bytes() catch { _ => None }
  assert_true(eof is None)
  reader.release_lock()
  let s2 = ReadableStream::from_bytes(@cf_sys.encode_utf8("streamed"))
  let all = s2.read_all() catch { _ => b"" }
  assert_eq(@cf_sys.decode_utf8_lossy(all), "streamed")
  let s3 = ReadableStream::from_bytes(@cf_sys.encode_utf8("cancelled"))
  s3.cancel() catch {
    _ => ()
  }
  let after_cancel = s3.read_all() catch { _ => b"" }
  assert_eq(after_cancel, b"")
}

///|
async test "stream pair and SseWriter stream SSE on js" {
  let (stream, writer) = create_stream_pair()
  @cf_sys.run_async(async fn() noraise {
    let sse = SseWriter::new(writer)
    let _ = sse.send("hello", event="greeting", id="7", retry=5000) catch {
      _ => ()
    }
    let _ = sse.send("line1\nline2") catch { _ => () }
    let _ = sse.comment("ping") catch { _ => () }
    let _ = sse.close() catch { _ => () }
  })
  let all = stream.read_all() catch { _ => b"" }
  assert_eq(
    @cf_sys.decode_utf8_lossy(all),
    "event: greeting\nid: 7\nretry: 5000\ndata: hello\n\ndata: line1\ndata: line2\n\n: ping\n\n",
  )
}

///|
async test "Response::sse sets SSE headers and streams producer output on js" {
  let resp = Response::sse(async fn(sse) {
    sse.send("hello", event="greeting")
    sse.send("world")
  })
  assert_eq(resp.status, 200)
  assert_eq(
    resp.header("content-type"),
    Some("text/event-stream; charset=utf-8"),
  )
  assert_eq(resp.header("cache-control"), Some("no-cache"))
  match resp.stream_js() {
    Some(raw) => {
      let stream = ReadableStream::from_js_value(raw)
      let all = stream.read_all() catch { _ => b"" }
      assert_eq(
        @cf_sys.decode_utf8_lossy(all),
        "event: greeting\ndata: hello\n\ndata: world\n\n",
      )
    }
    None => assert_true(false)
  }
}

///|
async test "buffered Response::stream preserves bytes on js" {
  let bytes = @cf_sys.encode_utf8("hello buffered")
  let resp = Response::stream(ReadableStream::from_bytes(bytes))
  match resp.stream_js() {
    Some(raw) => {
      let all = ReadableStream::from_js_value(raw).read_all() catch { _ => b"" }
      assert_eq(all, bytes)
    }
    None => assert_true(false)
  }
}

///|
async test "SseWriter normalizes CR/LF and rejects injection on js" {
  let (stream, writer) = create_stream_pair()
  @cf_sys.run_async(async fn() noraise {
    let sse = SseWriter::new(writer)
    let _ = sse.send("a\r\nb\rc", event="ev\rt", id="id\rx", retry=5) catch {
      _ => ()
    }
    let _ = sse.comment("c1\r\nc2\rc3") catch { _ => () }
    let _ = sse.close() catch { _ => () }
  })
  let all = stream.read_all() catch { _ => b"" }
  assert_eq(
    @cf_sys.decode_utf8_lossy(all),
    "event: evt\nid: idx\nretry: 5\ndata: a\ndata: b\ndata: c\n\n: c1\n: c2\n: c3\n\n",
  )

  let pair2 = create_stream_pair()
  let sse2 = SseWriter::new(pair2.1)
  let nul_rejected = try {
    sse2.send("x", id="a\u{0}b")
    false
  } catch {
    _ => true
  }
  assert_true(nul_rejected)

  let pair3 = create_stream_pair()
  let sse3 = SseWriter::new(pair3.1)
  let neg_rejected = try {
    sse3.send("x", retry=-1)
    false
  } catch {
    _ => true
  }
  assert_true(neg_rejected)
}

///|
async test "Request bytes then body_stream replays buffered body on js" {
  let req = Request::new(
    Method::Post,
    Url::parse("https://example.com/"),
    body=@cf_sys.encode_utf8("replay me"),
  )
  let _ = req.bytes() catch { _ => b"" }
  let stream_opt = req.body_stream() catch { _ => None }
  match stream_opt {
    Some(s) =>
      assert_eq(
        @cf_sys.decode_utf8_lossy(s.read_all() catch { _ => b"" }),
        "replay me",
      )
    None => assert_true(false)
  }
}

///|
extern "js" fn js_mock_raw_request(bytes : Bytes) -> @cf_sys.JsValue =
  #| (bytes) => ({
  #|   method: "POST",
  #|   url: "https://example.com/",
  #|   headers: new Headers(),
  #|   body: null,
  #|   cf: null,
  #|   arrayBuffer: () => Promise.resolve(
  #|     bytes instanceof Uint8Array
  #|       ? bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
  #|       : new ArrayBuffer(0)
  #|   ),
  #| })

///|
async test "Request from_js preserves raw bytes when text() precedes bytes()" {
  let raw_bytes = Bytes::from_array([b'a', b'\xFF', b'b'])
  let req = Request::from_js(js_mock_raw_request(raw_bytes))
  let text = req.text() catch { _ => "" }
  let bytes = req.bytes() catch { _ => b"" }
  assert_true(text.contains("\u{FFFD}"))
  assert_eq(bytes, raw_bytes)
}

///|
extern "js" fn js_mock_request_with_repeated_headers() -> @cf_sys.JsValue =
  #| () => {
  #|   const headers = new Headers();
  #|   headers.append("X-Foo", "a");
  #|   headers.append("X-Foo", "b");
  #|   headers.append("Cookie", "a=1");
  #|   headers.append("Cookie", "b=2");
  #|   headers.append("Set-Cookie", "s1=1; Path=/");
  #|   headers.append("Set-Cookie", "s2=2; HttpOnly");
  #|   headers.set("Date", "Wed, 21 Oct 2015 07:28:00 GMT");
  #|   return {
  #|     method: "GET",
  #|     url: "https://example.com/?tag=a&tag=b&tag=c",
  #|     headers,
  #|     body: null,
  #|     cf: null,
  #|   };
  #| }

///|
extern "js" fn js_mock_request_no_get_set_cookie() -> @cf_sys.JsValue =
  #| () => ({
  #|   method: "GET",
  #|   url: "https://example.com/",
  #|   headers: {
  #|     entries: () => [
  #|       ["X-Multi", "one"],
  #|       ["x-multi", "two"],
  #|       ["Set-Cookie", "c1=1"],
  #|       ["set-cookie", "c2=2"],
  #|     ][Symbol.iterator](),
  #|     get: (name) => {
  #|       const k = name.toLowerCase();
  #|       if (k === "x-multi") return "one, two";
  #|       if (k === "set-cookie") return "c1=1, c2=2";
  #|       return null;
  #|     },
  #|   },
  #|   body: null,
  #|   cf: null,
  #| })

///|
extern "js" fn js_mock_request_null_headers() -> @cf_sys.JsValue =
  #| () => ({
  #|   method: "GET",
  #|   url: "https://example.com/",
  #|   headers: null,
  #|   body: null,
  #|   cf: null,
  #| })

///|
test "Request from_js handles repeated headers, getSetCookie, and query_all" {
  let req = Request::from_js(js_mock_request_with_repeated_headers())
  assert_eq(req.header("x-foo"), Some("a, b"))
  assert_eq(req.header("cookie"), Some("a=1; b=2"))
  assert_eq(req.cookie("a"), Some("1"))
  assert_eq(req.cookie("b"), Some("2"))
  assert_eq(req.header("set-cookie"), Some("s1=1; Path=/, s2=2; HttpOnly"))
  assert_eq(req.headers_all("set-cookie"), ["s1=1; Path=/", "s2=2; HttpOnly"])
  assert_eq(req.headers_all("date"), ["Wed, 21 Oct 2015 07:28:00 GMT"])
  assert_eq(req.headers_all("missing"), [])
  let h = req.headers()
  assert_eq(h.get_all("set-cookie"), ["s1=1; Path=/", "s2=2; HttpOnly"])
  assert_eq(h.get("x-foo"), Some("a, b"))
  assert_eq(h.get("cookie"), Some("a=1; b=2"))
  assert_eq(h.get("date"), Some("Wed, 21 Oct 2015 07:28:00 GMT"))
  assert_eq(req.query("tag"), Some("a"))
  assert_eq(req.query_all("tag"), ["a", "b", "c"])
  assert_eq(req.url.query_entries(), [("tag", "a"), ("tag", "b"), ("tag", "c")])

  let fallback_req = Request::from_js(js_mock_request_no_get_set_cookie())
  assert_eq(fallback_req.headers_all("x-multi"), ["one", "two"])
  assert_eq(fallback_req.headers_all("set-cookie"), ["c1=1", "c2=2"])
  assert_eq(fallback_req.headers().get_all("set-cookie"), ["c1=1", "c2=2"])

  let null_req = Request::from_js(js_mock_request_null_headers())
  assert_eq(null_req.header("x-foo"), None)
  assert_eq(null_req.headers_all("x-foo"), [])
  assert_eq(null_req.headers().entries(), [])
}

///|
extern "js" fn js_mock_request_with_full_cf() -> @cf_sys.JsValue =
  #| () => ({
  #|   method: "GET",
  #|   url: "https://example.com/cf?k=1&k=2",
  #|   headers: new Headers(),
  #|   body: null,
  #|   cf: {
  #|     colo: "YVR",
  #|     country: "CA",
  #|     continent: "NA",
  #|     city: "Vancouver",
  #|     region: "British Columbia",
  #|     timezone: "America/Vancouver",
  #|     asn: 852,
  #|     asOrganization: "TELUS",
  #|     httpProtocol: "HTTP/2",
  #|     requestPriority: "",
  #|     edgeRequestKeepAliveStatus: 1,
  #|     tlsVersion: "TLSv1.3",
  #|     tlsCipher: "AEAD-AES256-GCM-SHA384",
  #|     botManagement: { score: 99 },
  #|     clientTrustScore: 99,
  #|     tlsClientAuth: { certPresented: "0" },
  #|   },
  #| })

///|
test "Request::cf returns IncomingRequestCfProperties directly with zero JSON.stringify and Url uses @cf_sys.URL" {
  let req = Request::from_js(js_mock_request_with_full_cf())
  let cf = req.cf()
  assert_eq(cf.colo, Some("YVR"))
  assert_eq(cf.country, Some("CA"))
  assert_eq(cf.continent, Some(@cf_sys.ContinentCode::NA))
  assert_eq(cf.asn, Some(852))
  assert_eq(cf.as_organization, Some("TELUS"))
  assert_eq(cf.http_protocol, Some("HTTP/2"))
  assert_eq(cf.tls_version, Some("TLSv1.3"))
  assert_eq(req.url.raw_url().pathname(), "/cf")
  assert_eq(req.query_all("k"), ["1", "2"])
}

///|
extern "js" fn js_mock_request_with_minimal_cf() -> @cf_sys.JsValue =
  #| () => ({
  #|   method: "GET",
  #|   url: "https://example.com/cf-minimal",
  #|   headers: new Headers(),
  #|   body: null,
  #|   cf: { colo: "SFO" },
  #| })

///|
test "Request::cf succeeds on minimal partial cf object and null cf without raising" {
  let req = Request::from_js(js_mock_request_with_minimal_cf())
  let cf = req.cf()
  assert_eq(cf.colo, Some("SFO"))
  assert_eq(cf.http_protocol, None)
  assert_eq(cf.tls_version, None)
  assert_eq(cf.bot_management is None, true)
  assert_eq(cf.client_trust_score, None)
  assert_eq(cf.tls_client_auth is None, true)
  assert_eq(cf.edge_request_keep_alive_status, None)

  let null_req = Request::from_js(js_mock_request_null_headers())
  let empty_cf = null_req.cf()
  assert_eq(empty_cf.colo, None)
  assert_eq(empty_cf.country, None)
}

///|
extern "js" fn js_make_native_multipart_request() -> @cf_sys.JsValue =
  #| () => {
  #|   const fd = new FormData();
  #|   fd.append("user", "alice");
  #|   fd.append("tag", "one");
  #|   fd.append("tag", "two");
  #|   fd.append("upload", new File([new Uint8Array([0x00, 0xde, 0xad, 0xff])], "bin.dat", { type: "application/octet-stream" }));
  #|   return new Request("https://example.com/upload", { method: "POST", body: fd });
  #| }

///|
async test "Request::form_data delegates to native V8 request.formData() for Request::from_js" {
  let req = Request::from_js(js_make_native_multipart_request())
  let form = req.form_data()
  assert_eq(form.get_text("user"), Some("alice"))
  assert_eq(form.get_all("tag"), [
    FormField::Text("one"),
    FormField::Text("two"),
  ])
  match form.get("upload") {
    Some(FormField::File(name~, content_type~, data~)) => {
      assert_eq(name, "bin.dat")
      assert_eq(content_type, "application/octet-stream")
      assert_eq(data, b"\x00\xde\xad\xff")
    }
    _ => assert_true(false)
  }
}

///|
extern "js" fn js_make_chunked_oversized_multipart_request(
  cancel_flag : @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (flag) => {
  #|   // Streaming ReadableStream with NO Content-Length header producing > 16 MiB.
  #|   let emitted = 0;
  #|   const chunk = new Uint8Array(1024 * 1024); // 1 MiB per pull
  #|   const stream = new ReadableStream({
  #|     pull(controller) {
  #|       if (emitted === 0) {
  #|         controller.enqueue(new TextEncoder().encode("--b123\r\nContent-Disposition: form-data; name=\"big\"; filename=\"big.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n"));
  #|       }
  #|       emitted += 1;
  #|       if (emitted <= 20) {
  #|         controller.enqueue(chunk);
  #|       } else {
  #|         controller.enqueue(new TextEncoder().encode("\r\n--b123--\r\n"));
  #|         controller.close();
  #|       }
  #|     },
  #|     cancel() {
  #|       flag.cancelled = true;
  #|     },
  #|   });
  #|   return {
  #|     method: "POST",
  #|     url: "https://example.com/upload",
  #|     headers: new Headers({ "content-type": "multipart/form-data; boundary=b123" }),
  #|     body: stream,
  #|     cf: null,
  #|   };
  #| }

///|
async test "M1: Request::form_data enforces 16 MiB cap on chunked multipart without Content-Length, 1000-part cap, and boundary cap" {
  // 1. Chunked multipart stream > 16 MiB without Content-Length
  let flag = @cf_sys.js_object_new()
  let chunked_req = Request::from_js(
    js_make_chunked_oversized_multipart_request(flag),
  )
  let chunked_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = chunked_req.form_data()
    ()
  } catch {
    err => chunked_err.val = Some(err.message())
  }
  assert_true(chunked_err.val.unwrap_or("").contains("too large"))
  assert_eq(@cf_sys.js_as_bool(@cf_sys.js_object_get(flag, "cancelled")), true)

  // 2. > 1000 parts rejected
  let buf = StringBuilder()
  for i = 0; i < 1001; i = i + 1 {
    buf.write_string(
      "--b\r\nContent-Disposition: form-data; name=\"f\{i}\"\r\n\r\nv\r\n",
    )
  }
  buf.write_string("--b--\r\n")
  let many_parts_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers=[("content-type", "multipart/form-data; boundary=b")],
    body=@cf_sys.encode_utf8(buf.to_string()),
  )
  let parts_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = many_parts_req.form_data()
    ()
  } catch {
    err => parts_err.val = Some(err.message())
  }
  assert_true(parts_err.val.unwrap_or("").contains("1000"))

  // 3. Oversized boundary (> 70 chars) rejected
  let long_boundary = "a".repeat(71)
  let bad_b_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers=[("content-type", "multipart/form-data; boundary=\{long_boundary}")],
    body=@cf_sys.encode_utf8("--\{long_boundary}--\r\n"),
  )
  let boundary_err : Ref[String?] = { val: None, }
  let _ = try {
    let _ = bad_b_req.form_data()
    ()
  } catch {
    err => boundary_err.val = Some(err.message())
  }
  assert_true(boundary_err.val.unwrap_or("").contains("boundary"))
}

///|
extern "js" fn js_make_native_response_with_status_text() -> @cf_sys.JsValue =
  #| () => new Response("streamed-body", { status: 201, statusText: "Created Custom", headers: { "x-orig": "1" } })

///|
async test "H1/M5: Response::to_js_response guards invalid headers and consumed native bodies, preserves statusText" {
  // Invalid CRLF header raises CfError cleanly instead of raw JS throw
  let bad_redir = Response::redirect("https://a.com/\r\nbad")
  let bad_err : Ref[Bool] = { val: false, }
  let _ = try {
    let _ = bad_redir.to_js_response()
    ()
  } catch {
    _ => bad_err.val = true
  }
  assert_eq(bad_err.val, true)

  // Native response with_header preserves statusText and headers
  let native_resp = Response::from_js(
    js_make_native_response_with_status_text(),
  )
  assert_eq(native_resp.is_buffered(), false)
  let modified = native_resp.with_header("x-added", "yes")
  let js_out = modified.to_js_response()
  assert_eq(
    @cf_sys.js_as_string(@cf_sys.js_object_get(js_out, "statusText")),
    "Created Custom",
  )

  // Consuming a fetched response then wrapping with_header fails cleanly on to_js_response
  let consumed_resp = Response::from_js(
    js_make_native_response_with_status_text(),
  )
  let txt = consumed_resp.read_text()
  assert_eq(txt, "streamed-body")
  let wrapped = consumed_resp.with_header("x-after", "1")
  let consumed_err : Ref[Bool] = { val: false, }
  let _ = try {
    let _ = wrapped.to_js_response()
    ()
  } catch {
    err => consumed_err.val = err.message().contains("consumed")
  }
  assert_eq(consumed_err.val, true)
}

///|
extern "js" fn js_make_single_read_request() -> @cf_sys.JsValue =
  #| () => new Request("https://example.com/api/items", { method: "POST", body: "hello-mount" })

///|
async test "M7: Request::with_pathname shares body_state and caches with parent" {
  let req = Request::from_js(js_make_single_read_request())
  let sub = req.with_pathname("/items")
  // Sub-router reads body -> parent sees cached body without re-reading consumed stream
  assert_eq(sub.text(), "hello-mount")
  assert_eq(req.text(), "hello-mount")
  assert_eq(@cf_sys.decode_utf8_lossy(req.bytes()), "hello-mount")

  // Sub-router consumes stream -> parent sees Streaming and rejects double-read
  let req2 = Request::from_js(js_make_single_read_request())
  let sub2 = req2.with_pathname("/items")
  let stream_opt = sub2.body_stream()
  assert_true(stream_opt is Some(_))
  let reused_err : Ref[Bool] = { val: false, }
  let _ = try {
    let _ = req2.text()
    ()
  } catch {
    err => reused_err.val = err.message().contains("Body already used")
  }
  assert_eq(reused_err.val, true)
}

///|
async test "H1: JS throw after await inside run_js_promise rejects cleanly instead of hanging" {
  let p = @cf_sys.run_js_promise(async fn() {
    let _ = @cf_sys.await_promise(js_resolved_promise())
    js_throw_raw("post-await-boom")
    @cf_sys.js_undefined()
  })
  let err_msg : Ref[String?] = { val: None, }
  let _ = try {
    let _ = @cf_sys.await_promise(@cf_sys.JsPromise::from_js_value(p))
    ()
  } catch {
    err => err_msg.val = Some(err.message())
  }
  assert_eq(err_msg.val, Some("post-await-boom"))
}

///|
extern "js" fn js_resolved_promise() -> @cf_sys.JsPromise =
  #| () => Promise.resolve(1)

///|
extern "js" fn js_throw_raw(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }

///|
extern "js" fn js_acquire_test_fetch_lock() -> @cf_sys.JsPromise =
  #| () => {
  #|   const prev = globalThis.__mf_test_fetch_lock || Promise.resolve();
  #|   let release;
  #|   const next = new Promise((r) => { release = r; });
  #|   globalThis.__mf_test_fetch_lock = prev.then(() => next);
  #|   return prev.then(() => ({ release }));
  #| }

///|
extern "js" fn js_install_test_fetch(lock : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (lock) => {
  #|   const previous = globalThis.fetch;
  #|   const calls = [];
  #|   globalThis.__mf_test_fetch_calls = calls;
  #|   globalThis.fetch = async (input, init) => {
  #|     const isReq = input !== null && input !== undefined && typeof input === "object" && typeof input.url === "string";
  #|     const opts = init || {};
  #|     const u = isReq ? String(input.url) : String(input);
  #|     const method = String(opts.method || (isReq && input.method) || "GET").toUpperCase();
  #|     const hdrSrc = opts.headers !== undefined ? opts.headers : (isReq ? input.headers : undefined);
  #|     const headers = hdrSrc ? Array.from(new Headers(hdrSrc).entries()) : [];
  #|     let bodyText = "";
  #|     if (opts.body !== undefined && opts.body !== null) {
  #|       bodyText = new TextDecoder().decode(opts.body instanceof Uint8Array ? opts.body : new Uint8Array(opts.body));
  #|     } else if (isReq && input.body != null && method !== "GET" && method !== "HEAD") {
  #|       bodyText = await input.clone().text();
  #|     }
  #|     calls.push({
  #|       url: u,
  #|       passedInit: init !== undefined,
  #|       isReq,
  #|       redirect: opts.redirect !== undefined ? opts.redirect : null,
  #|       cf: opts.cf !== undefined ? opts.cf : null,
  #|       hasSignal: !!opts.signal,
  #|       method,
  #|       headers,
  #|       body: bodyText,
  #|     });
  #|     if (u.includes("/hang")) {
  #|       return await new Promise((_, reject) => {
  #|         const signal = opts.signal;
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
  #|   return { previous, calls, release: lock.release };
  #| }

///|
extern "js" fn js_restore_test_fetch(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   globalThis.fetch = state.previous;
  #|   delete globalThis.__mf_test_fetch_calls;
  #|   if (state && typeof state.release === "function") state.release();
  #| }

///|
extern "js" fn js_test_fetch_log() -> String =
  #| () => JSON.stringify(globalThis.__mf_test_fetch_calls || [])

///|
async test "native JS fetch returns streaming Response with metadata, body consumers, cancel, cf options, and timeout/redirect" {
  let lock = @cf_sys.await_promise(js_acquire_test_fetch_lock())
  let fetch_state = js_install_test_fetch(lock)
  defer js_restore_test_fetch(fetch_state)
  let stream_resp = fetch(
    "https://example.com/stream",
    timeout_ms=250,
    redirect=Manual,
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
  assert_eq(@cf_sys.decode_utf8_lossy(bytes), "abcdef")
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
    cache_ttl=120,
    polish=@cf_sys.RequestInitCfPropertiesPolish::Lossless,
  )
  let buffered = fetch(
    "https://example.com/buffered",
    timeout_ms=50,
    redirect=Error,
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
async test "unified fetch(&FetchInput) supports String, Url, and Request with preservation and overrides" {
  let lock = @cf_sys.await_promise(js_acquire_test_fetch_lock())
  let fetch_state = js_install_test_fetch(lock)
  defer js_restore_test_fetch(fetch_state)

  // 1. String defaults http_method=None -> GET
  let r_str = fetch("https://example.com/str-url")
  assert_eq(r_str.status(), 200)

  // 2. Url defaults http_method=None -> GET and preserves query
  let parsed_url = Url::parse("https://example.com/from-url?k=v")
  let r_url = fetch(parsed_url, headers=[("x-url", "yes")])
  assert_eq(r_url.status(), 200)

  // 3. Request with omitted http_method/headers/body preserves POST, headers, body with zero init
  let post_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/forward"),
    headers=[("x-orig", "kept")],
    body=@cf_sys.encode_utf8("post-payload"),
  )
  let r_req = fetch(post_req)
  assert_eq(r_req.status(), 200)

  // 4. Request with explicit overrides replaces method/headers/body cleanly
  let post_req2 = Request::new(
    Method::Post,
    Url::parse("https://example.com/override"),
    headers=[("x-orig", "replaced")],
    body=@cf_sys.encode_utf8("old-payload"),
  )
  let r_override = fetch(
    post_req2,
    http_method=Put,
    headers=[("x-new", "override")],
    body=@cf_sys.encode_utf8("new-payload"),
  )
  assert_eq(r_override.status(), 200)

  // 5. Request with POST body overridden to GET strips body without throwing
  let post_req3 = Request::new(
    Method::Post,
    Url::parse("https://example.com/to-get"),
    headers=[("x-keep", "1")],
    body=@cf_sys.encode_utf8("dropped"),
  )
  let r_to_get = fetch(post_req3, http_method=Get)
  assert_eq(r_to_get.status(), 200)

  let log = @cf_sys.parse_json(js_test_fetch_log())
  match log {
    Array(calls) => {
      assert_eq(calls.length(), 5)
      // Call 0: String -> GET
      match calls[0] {
        Object(c) => {
          assert_eq(
            c.get("url"),
            Some(Json::string("https://example.com/str-url")),
          )
          assert_eq(c.get("method"), Some(Json::string("GET")))
        }
        _ => fail("expected call 0 object")
      }
      // Call 1: Url -> GET with query
      match calls[1] {
        Object(c) => {
          assert_eq(
            c.get("url"),
            Some(Json::string("https://example.com/from-url?k=v")),
          )
          assert_eq(c.get("method"), Some(Json::string("GET")))
          assert_eq(
            c.get("headers"),
            Some(
              Json::array([
                Json::array([Json::string("x-url"), Json::string("yes")]),
              ]),
            ),
          )
        }
        _ => fail("expected call 1 object")
      }
      // Call 2: Request -> POST preserved, no init passed, headers + body preserved
      match calls[2] {
        Object(c) => {
          assert_eq(
            c.get("url"),
            Some(Json::string("https://example.com/forward")),
          )
          assert_eq(c.get("passedInit"), Some(Json::boolean(false)))
          assert_eq(c.get("isReq"), Some(Json::boolean(true)))
          assert_eq(c.get("method"), Some(Json::string("POST")))
          assert_eq(c.get("body"), Some(Json::string("post-payload")))
          assert_eq(
            c.get("headers"),
            Some(
              Json::array([
                Json::array([Json::string("x-orig"), Json::string("kept")]),
              ]),
            ),
          )
        }
        _ => fail("expected call 2 object")
      }
      // Call 3: Request with overrides -> PUT, new headers, new body
      match calls[3] {
        Object(c) => {
          assert_eq(
            c.get("url"),
            Some(Json::string("https://example.com/override")),
          )
          assert_eq(c.get("method"), Some(Json::string("PUT")))
          assert_eq(c.get("body"), Some(Json::string("new-payload")))
          assert_eq(
            c.get("headers"),
            Some(
              Json::array([
                Json::array([Json::string("x-new"), Json::string("override")]),
              ]),
            ),
          )
        }
        _ => fail("expected call 3 object")
      }
      // Call 4: POST Request overridden to GET -> GET, headers preserved, body empty
      match calls[4] {
        Object(c) => {
          assert_eq(
            c.get("url"),
            Some(Json::string("https://example.com/to-get")),
          )
          assert_eq(c.get("method"), Some(Json::string("GET")))
          assert_eq(c.get("body"), Some(Json::string("")))
          assert_eq(
            c.get("headers"),
            Some(
              Json::array([
                Json::array([Json::string("x-keep"), Json::string("1")]),
              ]),
            ),
          )
        }
        _ => fail("expected call 4 object")
      }
    }
    _ => fail("expected calls array")
  }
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
test "WebSocket attachments and WebSocketMessage variants live in @http" {
  let text = WebSocketMessage::Text("hello")
  match text {
    WebSocketMessage::Text(value) => assert_eq(value, "hello")
    _ => fail("expected text message")
  }
  let binary = WebSocketMessage::Binary(b"\x01\x02")
  match binary {
    WebSocketMessage::Binary(value) => assert_eq(value.length(), 2)
    _ => fail("expected binary message")
  }
  let payload = @cf_sys.StructuredValue::Object({
    "big": @cf_sys.StructuredValue::BigInt(9223372036854775807N),
    "bin": @cf_sys.StructuredValue::Bytes(b"\x00\xde\xad\xff"),
    "when": @cf_sys.StructuredValue::Date(1735689600000L),
  })
  let ws = WebSocket::from_js(js_make_mock_ws())
  ws.serialize_attachment_structured(payload)
  assert_eq(ws.deserialize_attachment_structured(), Some(payload))
}

///|
extern "js" fn js_sse_capture_console_error_install() -> @cf_sys.JsValue =
  #| () => {
  #|   const calls = [];
  #|   const prev = console.error;
  #|   console.error = (...args) => {
  #|     const line = args.map(String).join(" ");
  #|     if (line.includes("Response::sse producer error")) {
  #|       calls.push(line);
  #|     } else {
  #|       prev.apply(console, args);
  #|     }
  #|   };
  #|   return { calls, prev };
  #| }

///|
extern "js" fn js_sse_capture_console_error_restore(
  state : @cf_sys.JsValue,
) -> Unit =
  #| (state) => {
  #|   console.error = state.prev;
  #| }

///|
extern "js" fn js_sse_capture_console_error_json(
  state : @cf_sys.JsValue,
) -> String =
  #| (state) => JSON.stringify(state.calls)

///|
extern "js" fn js_sse_flush_microtasks() -> @cf_sys.JsPromise =
  #| () => new Promise((resolve) => setTimeout(resolve, 0))

///|
extern "js" fn js_is_headers_instance(v : @cf_sys.JsValue) -> Bool =
  #| (v) => v instanceof Headers

///|
extern "js" fn js_headers_get_raw(v : @cf_sys.JsValue, name : String) -> String =
  #| (v, name) => v.get(name) ?? ""

///|
async test "Response::sse preserves caller cache-control header case-insensitively" {
  let resp_mixed = Response::sse(async fn(sse) { sse.send("ok") }, headers=[
    ("Cache-Control", "no-store, no-transform"),
  ])
  assert_eq(resp_mixed.header("cache-control"), Some("no-store, no-transform"))
  assert_eq(resp_mixed.headers_all("cache-control"), ["no-store, no-transform"])
  match resp_mixed.stream_js() {
    Some(raw) => {
      let _ = ReadableStream::from_js_value(raw).read_all()
    }
    None => fail("expected stream")
  }

  let resp_upper = Response::sse(async fn(sse) { sse.send("ok") }, headers=[
    ("CACHE-CONTROL", "public, max-age=5"),
  ])
  assert_eq(resp_upper.header("cache-control"), Some("public, max-age=5"))
  match resp_upper.stream_js() {
    Some(raw) => {
      let _ = ReadableStream::from_js_value(raw).read_all()
    }
    None => fail("expected stream")
  }

  let resp_default = Response::sse(async fn(sse) { sse.send("ok") }, headers=[
    ("x-custom", "1"),
  ])
  assert_eq(resp_default.header("cache-control"), Some("no-cache"))
  assert_eq(resp_default.header("x-custom"), Some("1"))
  match resp_default.stream_js() {
    Some(raw) => {
      let _ = ReadableStream::from_js_value(raw).read_all()
    }
    None => fail("expected stream")
  }
}

///|
#warnings("-67")
async test "Response::sse invokes on_error, aborts stream, and closes cleanly on success" {
  let seen_error : Ref[String] = { val: "", }
  let resp = Response::sse(
    async fn(sse) {
      sse.send("first")
      raise @cf_sys.CfError::from_message("boom")
    },
    on_error=fn(err) { seen_error.val = "\{err}" },
  )
  let read_err : Ref[String] = { val: "", }
  match resp.stream_js() {
    Some(raw) => {
      let stream = ReadableStream::from_js_value(raw)
      try {
        let _ = stream.read_all()
      } catch {
        err => read_err.val = "\{err}"
      }
    }
    None => fail("expected stream")
  }
  assert_true(seen_error.val.contains("boom"))
  assert_true(read_err.val.contains("boom"))

  let immediate_err : Ref[String] = { val: "", }
  let resp_imm = Response::sse(
    async fn(_sse) { raise @cf_sys.CfError::from_message("immediate-fail") },
    on_error=fn(err) { immediate_err.val = "\{err}" },
  )
  let read_imm_err : Ref[String] = { val: "", }
  match resp_imm.stream_js() {
    Some(raw) => {
      let stream = ReadableStream::from_js_value(raw)
      try {
        let _ = stream.read_all()
      } catch {
        err => read_imm_err.val = "\{err}"
      }
    }
    None => fail("expected stream")
  }
  assert_true(immediate_err.val.contains("immediate-fail"))
  assert_true(read_imm_err.val.contains("immediate-fail"))

  let after_close_err : Ref[String] = { val: "", }
  let resp_after_close = Response::sse(
    async fn(sse) {
      sse.send("done")
      sse.close()
      raise @cf_sys.CfError::from_message("after-close")
    },
    on_error=fn(err) { after_close_err.val = "\{err}" },
  )
  match resp_after_close.stream_js() {
    Some(raw) => {
      let all = ReadableStream::from_js_value(raw).read_all()
      assert_eq(@cf_sys.decode_utf8_lossy(all), "data: done\n\n")
    }
    None => fail("expected stream")
  }
  let _ = @cf_sys.await_promise(js_sse_flush_microtasks())
  assert_true(after_close_err.val.contains("after-close"))

  let ok_error_called : Ref[Bool] = { val: false, }
  let resp_ok = Response::sse(
    async fn(sse) {
      sse.send("alpha")
      sse.send("beta")
    },
    on_error=fn(_err) { ok_error_called.val = true },
  )
  match resp_ok.stream_js() {
    Some(raw) => {
      let all = ReadableStream::from_js_value(raw).read_all()
      assert_eq(@cf_sys.decode_utf8_lossy(all), "data: alpha\n\ndata: beta\n\n")
    }
    None => fail("expected stream")
  }
  assert_false(ok_error_called.val)
}

///|
#warnings("-67")
async test "Response::sse logs to console.error and aborts when on_error is omitted" {
  let state = js_sse_capture_console_error_install()
  errdefer js_sse_capture_console_error_restore(state)
  let read_err : Ref[String] = { val: "", }
  let resp = Response::sse(async fn(_sse) {
    raise @cf_sys.CfError::from_message("no-handler-boom")
  })
  match resp.stream_js() {
    Some(raw) => {
      let stream = ReadableStream::from_js_value(raw)
      try {
        let _ = stream.read_all()
      } catch {
        err => read_err.val = "\{err}"
      }
    }
    None => fail("expected stream")
  }
  let logged = js_sse_capture_console_error_json(state)
  js_sse_capture_console_error_restore(state)
  assert_true(read_err.val.contains("no-handler-boom"))
  assert_true(logged.contains("Response::sse producer error"))
  assert_true(logged.contains("no-handler-boom"))
}

///|
test "Headers implements @cf_sys.R2ConditionalInput as native JS Headers" {
  let req = Request::new(
    Method::Get,
    Url::parse("https://example.com/object.bin"),
    headers=[
      ("If-None-Match", "\"etag-1\""),
      ("If-Modified-Since", "Wed, 21 Oct 2015 07:28:00 GMT"),
    ],
  )
  let get_opts = @cf_sys.R2GetOptions::new(only_if=req.headers())
  let get_js = get_opts.to_js_value()
  let get_only_if = @cf_sys.js_object_get(get_js, "onlyIf")
  assert_true(js_is_headers_instance(get_only_if))
  assert_eq(js_headers_get_raw(get_only_if, "if-none-match"), "\"etag-1\"")
  assert_eq(
    js_headers_get_raw(get_only_if, "if-modified-since"),
    "Wed, 21 Oct 2015 07:28:00 GMT",
  )

  let put_opts = @cf_sys.R2PutOptions::new(only_if=req.headers())
  let put_js = put_opts.to_js_value()
  let put_only_if = @cf_sys.js_object_get(put_js, "onlyIf")
  assert_true(js_is_headers_instance(put_only_if))
  assert_eq(js_headers_get_raw(put_only_if, "if-none-match"), "\"etag-1\"")
}
