///|
async test "ReadableStream from_bytes read, read_all, and cancel on js" {
  let s1 = ReadableStream::from_bytes(@runtime.encode_utf8("chunk"))
  let first = s1.read() catch { _ => None }
  match first {
    Some(bytes) => assert_eq(@runtime.decode_utf8_lossy(bytes), "chunk")
    None => assert_true(false)
  }
  let eof = s1.read() catch { _ => None }
  assert_true(eof is None)
  let s2 = ReadableStream::from_bytes(@runtime.encode_utf8("streamed"))
  let all = s2.read_all() catch { _ => b"" }
  assert_eq(@runtime.decode_utf8_lossy(all), "streamed")
  let s3 = ReadableStream::from_bytes(@runtime.encode_utf8("cancelled"))
  s3.cancel() catch {
    _ => ()
  }
  let after_cancel = s3.read() catch { _ => None }
  assert_true(after_cancel is None)
}

///|
async test "stream pair and SseWriter stream SSE on js" {
  let (stream, writer) = create_stream_pair()
  @runtime.run_async(async fn() noraise {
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
    @runtime.decode_utf8_lossy(all),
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
      let stream = ReadableStream::from_js(raw)
      let all = stream.read_all() catch { _ => b"" }
      assert_eq(
        @runtime.decode_utf8_lossy(all),
        "event: greeting\ndata: hello\n\ndata: world\n\n",
      )
    }
    None => assert_true(false)
  }
}

///|
async test "buffered Response::stream preserves bytes on js" {
  let bytes = @runtime.encode_utf8("hello buffered")
  let resp = Response::stream(ReadableStream::from_bytes(bytes))
  match resp.stream_js() {
    Some(raw) => {
      let all = ReadableStream::from_js(raw).read_all() catch { _ => b"" }
      assert_eq(all, bytes)
    }
    None => assert_true(false)
  }
}

///|
async test "SseWriter normalizes CR/LF and rejects injection on js" {
  let (stream, writer) = create_stream_pair()
  @runtime.run_async(async fn() noraise {
    let sse = SseWriter::new(writer)
    let _ = sse.send("a\r\nb\rc", event="ev\rt", id="id\rx", retry=5) catch {
      _ => ()
    }
    let _ = sse.comment("c1\r\nc2\rc3") catch { _ => () }
    let _ = sse.close() catch { _ => () }
  })
  let all = stream.read_all() catch { _ => b"" }
  assert_eq(
    @runtime.decode_utf8_lossy(all),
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
    body=@runtime.encode_utf8("replay me"),
  )
  let _ = req.bytes() catch { _ => b"" }
  let stream_opt = req.body_stream() catch { _ => None }
  match stream_opt {
    Some(s) =>
      assert_eq(
        @runtime.decode_utf8_lossy(s.read_all() catch { _ => b"" }),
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
test "Request::cf decodes IncomingRequestCfProperties directly with zero JSON.stringify and Url uses @cf_sys.URL" {
  let req = Request::from_js(js_mock_request_with_full_cf())
  let cf = req.cf()
  assert_eq(cf.colo, Some("YVR"))
  assert_eq(cf.country, Some("CA"))
  assert_eq(cf.continent, Some("NA"))
  assert_eq(cf.asn, Some(852))
  assert_eq(cf.as_organization, Some("TELUS"))
  assert_eq(cf.http_protocol, Some("HTTP/2"))
  assert_eq(cf.tls_version, Some("TLSv1.3"))
  let incoming = cf.as_incoming()
  assert_eq(incoming.colo, Some("YVR"))
  assert_eq(incoming.continent, Some(@cf_sys.ContinentCode::NA))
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
test "CfProperties::as_incoming succeeds on minimal partial cf object without raising CfError" {
  let req = Request::from_js(js_mock_request_with_minimal_cf())
  let cf = req.cf()
  assert_eq(cf.colo, Some("SFO"))
  assert_eq(cf.http_protocol, None)
  assert_eq(cf.tls_version, None)
  let incoming = cf.as_incoming()
  assert_eq(incoming.colo, Some("SFO"))
  assert_eq(incoming.http_protocol, None)
  assert_eq(incoming.tls_version, None)
  assert_eq(incoming.bot_management is None, true)
  assert_eq(incoming.client_trust_score, None)
  assert_eq(incoming.tls_client_auth is None, true)
  assert_eq(incoming.edge_request_keep_alive_status, None)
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
  let chunked_err : Ref[String?] = { val: None }
  let _ = try {
    let _ = chunked_req.form_data()
    ()
  } catch {
    @runtime.HostError(msg) => chunked_err.val = Some(msg)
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
    body=@runtime.encode_utf8(buf.to_string()),
  )
  let parts_err : Ref[String?] = { val: None }
  let _ = try {
    let _ = many_parts_req.form_data()
    ()
  } catch {
    @runtime.HostError(msg) => parts_err.val = Some(msg)
  }
  assert_true(parts_err.val.unwrap_or("").contains("1000"))

  // 3. Oversized boundary (> 70 chars) rejected
  let long_boundary = "a".repeat(71)
  let bad_b_req = Request::new(
    Method::Post,
    Url::parse("https://example.com/upload"),
    headers=[
      ("content-type", "multipart/form-data; boundary=\{long_boundary}"),
    ],
    body=@runtime.encode_utf8("--\{long_boundary}--\r\n"),
  )
  let boundary_err : Ref[String?] = { val: None }
  let _ = try {
    let _ = bad_b_req.form_data()
    ()
  } catch {
    @runtime.HostError(msg) => boundary_err.val = Some(msg)
  }
  assert_true(boundary_err.val.unwrap_or("").contains("boundary"))
}

///|
extern "js" fn js_make_native_response_with_status_text() -> @cf_sys.JsValue =
  #| () => new Response("streamed-body", { status: 201, statusText: "Created Custom", headers: { "x-orig": "1" } })

///|
async test "H1/M5: Response::to_js_response guards invalid headers and consumed native bodies, preserves statusText" {
  // Invalid CRLF header raises HostError cleanly instead of raw JS throw
  let bad_redir = Response::redirect("https://a.com/\r\nbad")
  let bad_err : Ref[Bool] = { val: false }
  let _ = try {
    let _ = bad_redir.to_js_response()
    ()
  } catch {
    @runtime.HostError(_) => bad_err.val = true
  }
  assert_eq(bad_err.val, true)

  // Native response with_header preserves statusText and headers
  let native_resp = Response::from_js(js_make_native_response_with_status_text())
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
  let consumed_err : Ref[Bool] = { val: false }
  let _ = try {
    let _ = wrapped.to_js_response()
    ()
  } catch {
    @runtime.HostError(msg) => consumed_err.val = msg.contains("consumed")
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
  assert_eq(@runtime.decode_utf8_lossy(req.bytes()), "hello-mount")

  // Sub-router consumes stream -> parent sees Streaming and rejects double-read
  let req2 = Request::from_js(js_make_single_read_request())
  let sub2 = req2.with_pathname("/items")
  let stream_opt = sub2.body_stream()
  assert_true(stream_opt is Some(_))
  let reused_err : Ref[Bool] = { val: false }
  let _ = try {
    let _ = req2.text()
    ()
  } catch {
    @runtime.HostError(msg) => reused_err.val = msg.contains("Body already used")
  }
  assert_eq(reused_err.val, true)
}

///|
async test "H1: JS throw after await inside run_js_promise rejects cleanly instead of hanging" {
  let p = @runtime.run_js_promise(async fn() {
    let _ = @runtime.await_js(js_resolved_promise())
    js_throw_raw("post-await-boom")
    @cf_sys.js_undefined()
  })
  let err_msg : Ref[String?] = { val: None }
  let _ = try {
    let _ = @runtime.await_js(p)
    ()
  } catch {
    @runtime.HostError(msg) => err_msg.val = Some(msg)
  }
  assert_eq(err_msg.val, Some("post-await-boom"))
}

///|
extern "js" fn js_resolved_promise() -> @cf_sys.JsValue =
  #| () => Promise.resolve(1)

///|
extern "js" fn js_throw_raw(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }
