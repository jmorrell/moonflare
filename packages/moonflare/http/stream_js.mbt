///|
extern "js" fn js_stream_from_bytes(data : Bytes) -> @runtime.JsAny =
  #| (data) => {
  #|   const bytes = data instanceof Uint8Array ? data.slice() : new Uint8Array(data);
  #|   return new ReadableStream({
  #|     start(controller) {
  #|       if (bytes.length > 0) controller.enqueue(bytes);
  #|       controller.close();
  #|     },
  #|   });
  #| }

///|
extern "js" fn js_stream_pair_create() -> @runtime.JsAny =
  #| () => {
  #|   const ts = new TransformStream();
  #|   return { readable: ts.readable, writer: ts.writable.getWriter() };
  #| }

///|
extern "js" fn js_stream_pair_readable(pair : @runtime.JsAny) -> @runtime.JsAny =
  #| (pair) => pair.readable

///|
extern "js" fn js_stream_pair_writer(pair : @runtime.JsAny) -> @runtime.JsAny =
  #| (pair) => pair.writer

///|
extern "js" fn js_stream_get_reader(raw : @runtime.JsAny) -> @runtime.JsAny =
  #| (raw) => {
  #|   const reader = raw.getReader();
  #|   let map = globalThis.__mf_js_stream_readers;
  #|   if (!map) {
  #|     map = new WeakMap();
  #|     Object.defineProperty(globalThis, "__mf_js_stream_readers", {
  #|       value: map,
  #|       enumerable: false,
  #|       configurable: true,
  #|     });
  #|   }
  #|   if (raw && typeof raw === "object") map.set(raw, reader);
  #|   return reader;
  #| }

///|
extern "js" fn js_stream_read(reader : @runtime.JsAny) -> @runtime.JsAny =
  #| (reader) => reader.read()

///|
extern "js" fn js_stream_read_done(res : @runtime.JsAny) -> Bool =
  #| (res) => !!(res && res.done)

///|
extern "js" fn js_stream_read_value(res : @runtime.JsAny) -> @runtime.JsAny =
  #| (res) => (res ? res.value : undefined)

///|
extern "js" fn js_reader_release_lock(reader : @runtime.JsAny) -> Unit =
  #| (reader) => {
  #|   if (reader && typeof reader.releaseLock === "function") {
  #|     try { reader.releaseLock(); } catch (_) {}
  #|   }
  #| }

///|
/// Cancel a native JS ReadableStream immediately, first cancelling and
/// unlocking any reader tracked for it so locked/partially-read streams
/// still unblock their upstream producer.
pub extern "js" fn cancel_js_stream(stream : @runtime.JsAny) -> Unit =
  #| (stream) => {
  #|   try {
  #|     const map = globalThis.__mf_js_stream_readers;
  #|     const reader = map && stream && typeof stream === "object" ? map.get(stream) : undefined;
  #|     if (reader) {
  #|       map.delete(stream);
  #|       try { reader.cancel().catch(() => {}); } catch (_) {}
  #|       try { reader.releaseLock(); } catch (_) {}
  #|     } else if (stream && typeof stream.cancel === "function") {
  #|       stream.cancel().catch(() => {});
  #|     }
  #|   } catch (_) {}
  #| }

///|
extern "js" fn js_writer_write(
  writer : @runtime.JsAny,
  chunk : Bytes,
) -> @runtime.JsAny =
  #| (writer, chunk) => {
  #|   const bytes = chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk);
  #|   return writer.write(bytes);
  #| }

///|
extern "js" fn js_writer_close(writer : @runtime.JsAny) -> @runtime.JsAny =
  #| (writer) => writer.close()

///|
extern "js" fn js_writer_abort(
  writer : @runtime.JsAny,
  reason : String,
) -> @runtime.JsAny =
  #| (writer, reason) => writer.abort(new Error(reason))

///|
/// Streaming readable body wrapping a native V8 `ReadableStream`.
pub struct ReadableStream {
  priv raw : @runtime.JsAny
  priv mut reader : @runtime.JsAny?
}

///|
/// Wrap a native JS `ReadableStream`.
pub fn ReadableStream::from_js(raw : @runtime.JsAny) -> ReadableStream {
  { raw, reader: None }
}

///|
/// Return the underlying native JS `ReadableStream`.
pub fn ReadableStream::raw_js(self : ReadableStream) -> @runtime.JsAny {
  self.raw
}

///|
extern "js" fn js_cf_sys_stream_to_any(
  s : @cf_sys.ReadableStream,
) -> @runtime.JsAny = #| (s) => s

///|
extern "js" fn js_any_to_cf_sys_stream(
  raw : @runtime.JsAny,
) -> @cf_sys.ReadableStream = #| (raw) => raw

///|
/// Wrap a `@cf_sys.ReadableStream` (e.g. from `R2ObjectBody::body()` or
/// `@cf_sys.Response::body()`) for zero-copy streaming into `@http.Response::stream`.
pub fn ReadableStream::from_cf_sys(
  stream : @cf_sys.ReadableStream,
) -> ReadableStream raise @cf_sys.CfError {
  { raw: js_cf_sys_stream_to_any(stream), reader: None }
}

///|
/// Unwrap this stream as a `@cf_sys.ReadableStream` (e.g. to pass directly to
/// `R2Bucket::put` or `@cf_sys.Response::new`).
pub fn ReadableStream::to_cf_sys(
  self : ReadableStream,
) -> @cf_sys.ReadableStream raise @cf_sys.CfError {
  js_any_to_cf_sys_stream(self.raw)
}

///|
/// Create a single-chunk readable stream from bytes.
pub fn ReadableStream::from_bytes(data : Bytes) -> ReadableStream {
  { raw: js_stream_from_bytes(data), reader: None }
}

///|
/// Read the next chunk from the stream, returning `None` on EOF. The reader
/// lock is released on EOF, error, and cancellation so the underlying stream
/// is never left locked.
pub async fn ReadableStream::read(
  self : ReadableStream,
) -> Bytes? raise @runtime.HostError {
  let reader = match self.reader {
    Some(r) => r
    None => {
      let r = js_stream_get_reader(self.raw)
      self.reader = Some(r)
      r
    }
  }
  errdefer {
    js_reader_release_lock(reader)
    self.reader = None
  }
  let res = @runtime.await_js(js_stream_read(reader))
  if js_stream_read_done(res) {
    js_reader_release_lock(reader)
    self.reader = None
    None
  } else {
    Some(@runtime.js_as_bytes(js_stream_read_value(res)))
  }
}

///|
fn concat_bytes_chunks(chunks : Array[Bytes]) -> Bytes {
  let mut total = 0
  for chunk in chunks {
    total = total + chunk.length()
  }
  if total == 0 {
    return b""
  }
  let out = FixedArray::make(total, b'\x00')
  let mut offset = 0
  for chunk in chunks {
    let len = chunk.length()
    let mut i = 0
    while i < len {
      out[offset + i] = chunk[i]
      i = i + 1
    }
    offset = offset + len
  }
  Bytes::from_array(out[:])
}

///|
/// Drain the entire stream into a single `Bytes` buffer.
pub async fn ReadableStream::read_all(
  self : ReadableStream,
) -> Bytes raise @runtime.HostError {
  let chunks : Array[Bytes] = []
  while true {
    match self.read() {
      Some(chunk) => chunks.push(chunk)
      None => break
    }
  }
  concat_bytes_chunks(chunks)
}

///|
extern "js" fn js_stream_cancel_immediate(
  stream : @runtime.JsAny,
  reader : @runtime.JsAny,
) -> Unit =
  #| (stream, reader) => {
  #|   try {
  #|     if (reader && typeof reader.cancel === "function") {
  #|       reader.cancel().catch(() => {});
  #|       try { reader.releaseLock(); } catch (_) {}
  #|     } else if (stream && typeof stream.cancel === "function") {
  #|       stream.cancel().catch(() => {});
  #|     }
  #|   } catch (_) {}
  #| }

///|
/// Cancel the stream and release its reader immediately (without blocking on
/// cloned/teed sibling branches whose cancel promises may remain pending).
pub async fn ReadableStream::cancel(
  self : ReadableStream,
) -> Unit raise @runtime.HostError {
  let reader = match self.reader {
    Some(r) => r
    None => @runtime.js_undefined()
  }
  self.reader = None
  js_stream_cancel_immediate(self.raw, reader)
  ()
}

///|
/// Streaming writable chunk sink wrapping a V8 `TransformStream` writer.
pub struct StreamWriter {
  priv raw : @runtime.JsAny
  priv mut closed : Bool
}

///|
/// Create a connected readable/writable stream pair.
pub async fn create_stream_pair() -> (
  ReadableStream,
  StreamWriter,
) raise @runtime.HostError {
  let pair = js_stream_pair_create()
  let readable = ReadableStream::from_js(js_stream_pair_readable(pair))
  let writer : StreamWriter = {
    raw: js_stream_pair_writer(pair),
    closed: false,
  }
  (readable, writer)
}

///|
/// Write raw bytes to the stream.
pub async fn StreamWriter::write_bytes(
  self : StreamWriter,
  chunk : Bytes,
) -> Unit raise @runtime.HostError {
  if self.closed {
    raise @runtime.HostError("StreamWriter is closed")
  }
  let _ = @runtime.await_js(js_writer_write(self.raw, chunk))
  ()
}

///|
/// Write UTF-8 text to the stream.
pub async fn StreamWriter::write_text(
  self : StreamWriter,
  text : String,
) -> Unit raise @runtime.HostError {
  self.write_bytes(@runtime.encode_utf8(text))
}

///|
/// Close the stream writer.
pub async fn StreamWriter::close(
  self : StreamWriter,
) -> Unit raise @runtime.HostError {
  if self.closed {
    return
  }
  self.closed = true
  let _ = @runtime.await_js(js_writer_close(self.raw))
  ()
}

///|
/// Abort the stream writer with an error reason.
pub async fn StreamWriter::abort(
  self : StreamWriter,
  reason~ : String = "aborted",
) -> Unit raise @runtime.HostError {
  if self.closed {
    return
  }
  self.closed = true
  let _ = @runtime.await_js(js_writer_abort(self.raw, reason))
  ()
}

///|
extern "js" fn js_req_body(raw : @runtime.JsAny) -> @runtime.JsAny =
  #| (raw) => (raw && raw.body) ? raw.body : null

///|
/// Return the incoming request body as a streaming readable, if present.
pub fn Request::body_stream(
  self : Request,
) -> ReadableStream? raise @runtime.HostError {
  match self.body_state {
    Streaming => raise @runtime.HostError("Body already used")
    Reading => raise @runtime.HostError("Body already used")
    Failed => raise @runtime.HostError("Body read failed")
    Buffered =>
      match self.cached_bytes {
        Some(bytes) =>
          if bytes.length() > 0 {
            Some(ReadableStream::from_bytes(bytes))
          } else {
            None
          }
        None =>
          match self.cached_text {
            Some(s) =>
              if s.length() > 0 {
                Some(ReadableStream::from_bytes(@runtime.encode_utf8(s)))
              } else {
                None
              }
            None => None
          }
      }
    Unread =>
      match self.raw_req {
        Some(raw) => {
          let body = js_req_body(raw)
          if @runtime.js_is_nullish(body) {
            None
          } else {
            self.body_state = Streaming
            Some(ReadableStream::from_js(body))
          }
        }
        None =>
          match self.cached_bytes {
            Some(bytes) =>
              if bytes.length() > 0 {
                self.body_state = Streaming
                Some(ReadableStream::from_bytes(bytes))
              } else {
                None
              }
            None => None
          }
      }
  }
}

///|
/// Build a streaming response from a `ReadableStream`.
pub fn Response::stream(
  stream : ReadableStream,
  status~ : Int32 = 200,
  headers~ : Headers = Headers::new(),
  content_type? : String,
) -> Response {
  let out_headers = copy_headers_for_stream(headers)
  match content_type {
    Some(ct) => out_headers.set("content-type", ct)
    None => ()
  }
  Response::from_stream_js(stream.raw_js(), status~, headers=out_headers)
}
