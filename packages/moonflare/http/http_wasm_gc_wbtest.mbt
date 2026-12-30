///|
test "ReadableStream from_bytes read, read_all, and cancel on wasm" {
  let first_out : Ref[Bytes?] = { val: None }
  let eof_out : Ref[Bool] = { val: false }
  let all_out : Ref[Bytes] = { val: b"" }
  let after_cancel_eof : Ref[Bool] = { val: false }
  @transport.run_async(async fn() noraise {
    let s1 = ReadableStream::from_bytes(@runtime.encode_utf8("chunk"))
    first_out.val = s1.read() catch { _ => None }
    let second = s1.read() catch { _ => None }
    eof_out.val = second is None
    let s2 = ReadableStream::from_bytes(@runtime.encode_utf8("streamed"))
    all_out.val = s2.read_all() catch { _ => b"" }
    let s3 = ReadableStream::from_bytes(@runtime.encode_utf8("cancelled"))
    s3.cancel() catch { _ => () }
    let after = s3.read() catch { _ => None }
    after_cancel_eof.val = after is None
  })
  match first_out.val {
    Some(bytes) => assert_eq(@runtime.decode_utf8_lossy(bytes), "chunk")
    None => assert_true(false)
  }
  assert_true(eof_out.val)
  assert_eq(@runtime.decode_utf8_lossy(all_out.val), "streamed")
  assert_true(after_cancel_eof.val)
}

///|
test "stream pair and SseWriter operate via host stream ops on wasm" {
  @transport.reset_for_test()
  let next_id : Ref[Int] = { val: 100 }
  let buffers : Map[Int, Array[Bytes]] = Map([])
  let closed : Map[Int, Bool] = Map([])
  let writer_to_reader : Map[Int, Int] = Map([])
  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      let parsed = @runtime.parse_json(meta) catch { _ => @json.Json::null() }
      let m = match parsed {
        @json.Json::Object(obj) => obj
        _ => Map([])
      }
      let handle = match m.get("handle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      if op == "stream.create" {
        let r = next_id.val
        let w = next_id.val + 1
        next_id.val = next_id.val + 2
        let arr : Array[Bytes] = []
        buffers.set(r, arr)
        closed.set(r, false)
        writer_to_reader.set(w, r)
        Ok({
          meta: @runtime.stringify_json({
            "readableHandle": r,
            "writerHandle": w,
          }),
          body: b"",
        })
      } else if op == "stream.write" {
        match writer_to_reader.get(handle) {
          Some(r) =>
            match buffers.get(r) {
              Some(arr) => arr.push(body)
              None => ()
            }
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.close" || op == "stream.abort" {
        match writer_to_reader.get(handle) {
          Some(r) => closed.set(r, true)
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.read_all" {
        let arr = buffers.get(handle).unwrap_or([])
        let buf = StringBuilder()
        for chunk in arr {
          buf.write_string(@runtime.decode_utf8_lossy(chunk))
        }
        Ok({
          meta: "{\"ok\":true}",
          body: @runtime.encode_utf8(buf.to_string()),
        })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let all_out : Ref[Bytes] = { val: b"" }
  @transport.run_async(async fn() noraise {
    let (stream, writer) = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse = SseWriter::new(writer)
    let _ = sse.send("hello", event="greeting", id="7", retry=5000) catch {
      _ => ()
    }
    let _ = sse.send("line1\nline2") catch { _ => () }
    let _ = sse.comment("ping") catch { _ => () }
    let _ = sse.close() catch { _ => () }
    all_out.val = stream.read_all() catch { _ => b"" }
  })
  assert_eq(
    @runtime.decode_utf8_lossy(all_out.val),
    "event: greeting\nid: 7\nretry: 5000\ndata: hello\n\ndata: line1\ndata: line2\n\n: ping\n\n",
  )
  @transport.reset_for_test()
}

///|
test "Response::sse sets SSE headers and streams producer output on wasm" {
  @transport.reset_for_test()
  let next_id : Ref[Int] = { val: 200 }
  let buffers : Map[Int, Array[Bytes]] = Map([])
  let writer_to_reader : Map[Int, Int] = Map([])
  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      let parsed = @runtime.parse_json(meta) catch { _ => @json.Json::null() }
      let m = match parsed {
        @json.Json::Object(obj) => obj
        _ => Map([])
      }
      let handle = match m.get("handle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      if op == "stream.create" {
        let r = next_id.val
        let w = next_id.val + 1
        next_id.val = next_id.val + 2
        let arr : Array[Bytes] = []
        buffers.set(r, arr)
        writer_to_reader.set(w, r)
        Ok({
          meta: @runtime.stringify_json({
            "readableHandle": r,
            "writerHandle": w,
          }),
          body: b"",
        })
      } else if op == "stream.write" {
        match writer_to_reader.get(handle) {
          Some(r) =>
            match buffers.get(r) {
              Some(arr) => arr.push(body)
              None => ()
            }
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.close" || op == "stream.abort" {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.read_all" {
        let arr = buffers.get(handle).unwrap_or([])
        let buf = StringBuilder()
        for chunk in arr {
          buf.write_string(@runtime.decode_utf8_lossy(chunk))
        }
        Ok({
          meta: "{\"ok\":true}",
          body: @runtime.encode_utf8(buf.to_string()),
        })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let resp_out : Ref[(Int, String?, String?)] = { val: (0, None, None) }
  let stream_out : Ref[Bytes] = { val: b"" }
  @transport.run_async(async fn() noraise {
    let resp = Response::sse(async fn(sse) {
      sse.send("hello", event="greeting")
      sse.send("world")
    }) catch {
      _ => Response::error("sse failed")
    }
    resp_out.val = (
      resp.status,
      resp.header("content-type"),
      resp.header("cache-control"),
    )
    let stream = ReadableStream::from_handle(resp.stream_handle_id)
    stream_out.val = stream.read_all() catch { _ => b"" }
  })
  let (status, content_type, cache_control) = resp_out.val
  assert_eq(status, 200)
  assert_eq(content_type, Some("text/event-stream; charset=utf-8"))
  assert_eq(cache_control, Some("no-cache"))
  assert_eq(
    @runtime.decode_utf8_lossy(stream_out.val),
    "event: greeting\ndata: hello\n\ndata: world\n\n",
  )
  @transport.reset_for_test()
}

///|
test "Request::body_stream and bytes drain bodyStreamHandle on wasm" {
  @transport.reset_for_test()
  @transport.set_mock_host(
    Some(fn(op, meta, _body) {
      let parsed = @runtime.parse_json(meta) catch { _ => @json.Json::null() }
      let handle = match parsed {
        @json.Json::Object(obj) =>
          match obj.get("handle") {
            Some(@json.Json::Number(n, ..)) => n.to_int()
            _ => 0
          }
        _ => 0
      }
      if op == "stream.read_all" && handle == 77 {
        Ok({ meta: "{\"ok\":true}", body: @runtime.encode_utf8("drained") })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let meta = "{\"method\":\"POST\",\"url\":\"https://example.com/body\",\"bodyStreamHandle\":77}"
  let payload : @runtime.EventPayload = { meta, body: b"" }
  let req = Request::from_event(payload)
  let drained_ref : Ref[Bytes] = { val: b"" }
  @transport.run_async(async fn() noraise {
    drained_ref.val = req.bytes() catch { _ => b"" }
  })
  assert_eq(@runtime.decode_utf8_lossy(drained_ref.val), "drained")
  assert_eq(@runtime.decode_utf8_lossy(req.body), "drained")
  let stream_meta = "{\"method\":\"POST\",\"url\":\"https://example.com/body\",\"bodyStreamHandle\":88}"
  let payload2 : @runtime.EventPayload = { meta: stream_meta, body: b"" }
  let req2 = Request::from_event(payload2)
  match req2.body_stream() {
    Some(s) => assert_eq(s.handle, 88)
    None => assert_true(false)
  }
  @transport.reset_for_test()
}

///|
test "buffered Response::stream preserves bytes on wasm" {
  let bytes = @runtime.encode_utf8("hello buffered")
  let resp = Response::stream(ReadableStream::from_bytes(bytes))
  assert_eq(resp.body_bytes(), bytes)
  let meta = @runtime.parse_json(resp.to_event_result().meta)
  match meta {
    @json.Json::Object(obj) => assert_false(obj.contains("streamHandle"))
    _ => assert_true(false)
  }
}

///|
test "SseWriter normalizes CR/LF and rejects injection on wasm" {
  @transport.reset_for_test()
  let next_id : Ref[Int] = { val: 400 }
  let buffers : Map[Int, Array[Bytes]] = Map([])
  let writer_to_reader : Map[Int, Int] = Map([])
  @transport.set_mock_host(
    Some(fn(op, meta, body) {
      let parsed = @runtime.parse_json(meta) catch { _ => @json.Json::null() }
      let m = match parsed {
        @json.Json::Object(obj) => obj
        _ => Map([])
      }
      let handle = match m.get("handle") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => 0
      }
      if op == "stream.create" {
        let r = next_id.val
        let w = next_id.val + 1
        next_id.val = next_id.val + 2
        let arr : Array[Bytes] = []
        buffers.set(r, arr)
        writer_to_reader.set(w, r)
        Ok({
          meta: @runtime.stringify_json({
            "readableHandle": r,
            "writerHandle": w,
          }),
          body: b"",
        })
      } else if op == "stream.write" {
        match writer_to_reader.get(handle) {
          Some(r) =>
            match buffers.get(r) {
              Some(arr) => arr.push(body)
              None => ()
            }
          None => ()
        }
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.close" || op == "stream.abort" {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      } else if op == "stream.read_all" {
        let arr = buffers.get(handle).unwrap_or([])
        let buf = StringBuilder()
        for chunk in arr {
          buf.write_string(@runtime.decode_utf8_lossy(chunk))
        }
        Ok({
          meta: "{\"ok\":true}",
          body: @runtime.encode_utf8(buf.to_string()),
        })
      } else {
        Ok({ meta: "{\"ok\":true}", body: b"" })
      }
    }),
  )
  let all_out : Ref[Bytes] = { val: b"" }
  let nul_rejected : Ref[Bool] = { val: false }
  let neg_rejected : Ref[Bool] = { val: false }
  @transport.run_async(async fn() noraise {
    let (stream, writer) = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse = SseWriter::new(writer)
    let _ = sse.send("a\r\nb\rc", event="ev\rt", id="id\rx", retry=5) catch {
      _ => ()
    }
    let _ = sse.close() catch { _ => () }
    all_out.val = stream.read_all() catch { _ => b"" }

    let pair2 = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse2 = SseWriter::new(pair2.1)
    nul_rejected.val = try {
      sse2.send("x", id="a\u{0}b")
      false
    } catch {
      _ => true
    }
    let pair3 = create_stream_pair() catch {
      _ => (ReadableStream::from_bytes(b""), { handle: 0, closed: false })
    }
    let sse3 = SseWriter::new(pair3.1)
    neg_rejected.val = try {
      sse3.send("x", retry=-1)
      false
    } catch {
      _ => true
    }
  })
  assert_eq(
    @runtime.decode_utf8_lossy(all_out.val),
    "event: evt\nid: idx\nretry: 5\ndata: a\ndata: b\ndata: c\n\n",
  )
  assert_true(nul_rejected.val)
  assert_true(neg_rejected.val)
  @transport.reset_for_test()
}

///|
test "Request bytes then body_stream replays buffered body on wasm" {
  let replayed : Ref[String] = { val: "" }
  @transport.run_async(async fn() noraise {
    let req = Request::new(
      Method::Post,
      Url::parse("https://example.com/"),
      body=@runtime.encode_utf8("replay me"),
    )
    let _ = req.bytes() catch { _ => b"" }
    let stream_opt = req.body_stream() catch { _ => None }
    match stream_opt {
      Some(s) =>
        replayed.val = @runtime.decode_utf8_lossy(
          s.read_all() catch { _ => b"" },
        )
      None => ()
    }
  })
  assert_eq(replayed.val, "replay me")
}

///|
test "Request from_event and Url preserve repeated headers and query params on wasm" {
  let meta = "{\"method\":\"GET\",\"url\":\"https://example.com/?tag=a&tag=b&tag=c&k%201=v%201&k+1=v+2\",\"headers\":[[\"X-Foo\",\"a\"],[\"x-foo\",\"b\"],[\"Cookie\",\"a=1\"],[\"cookie\",\"b=2\"],[\"Set-Cookie\",\"s1=1; Path=/\"],[\"set-cookie\",\"s2=2; HttpOnly\"]]}"
  let payload : @runtime.EventPayload = { meta, body: b"" }
  let req = Request::from_event(payload)
  assert_eq(req.header("x-foo"), Some("a, b"))
  assert_eq(req.headers_all("x-foo"), ["a", "b"])
  assert_eq(req.header("cookie"), Some("a=1; b=2"))
  assert_eq(req.headers_all("cookie"), ["a=1", "b=2"])
  assert_eq(req.cookie("a"), Some("1"))
  assert_eq(req.cookie("b"), Some("2"))
  assert_eq(req.header("set-cookie"), Some("s1=1; Path=/, s2=2; HttpOnly"))
  assert_eq(req.headers_all("set-cookie"), ["s1=1; Path=/", "s2=2; HttpOnly"])
  assert_eq(req.headers().get_all("set-cookie"), ["s1=1; Path=/", "s2=2; HttpOnly"])
  assert_eq(req.query("tag"), Some("a"))
  assert_eq(req.query_all("tag"), ["a", "b", "c"])
  assert_eq(req.url.query_entries(), [
    ("tag", "a"),
    ("tag", "b"),
    ("tag", "c"),
    ("k 1", "v 1"),
    ("k 1", "v 2"),
  ])
}
