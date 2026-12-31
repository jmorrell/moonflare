///|
extern "js" fn js_stream_from_bytes(data : Bytes) -> @cf_sys.JsValue =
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
extern "js" fn js_stream_pair_create() -> @cf_sys.JsValue =
  #| () => {
  #|   try {
  #|     const ts = new TransformStream();
  #|     return { ok: true, value: { readable: ts.readable, writer: ts.writable.getWriter() } };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_stream_get_reader(raw : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (raw) => {
  #|   try {
  #|     const reader = raw.getReader();
  #|     let map = globalThis.__mf_js_stream_readers;
  #|     if (!map) {
  #|       map = new WeakMap();
  #|       Object.defineProperty(globalThis, "__mf_js_stream_readers", {
  #|         value: map,
  #|         enumerable: false,
  #|         configurable: true,
  #|       });
  #|     }
  #|     if (raw && typeof raw === "object") map.set(raw, reader);
  #|     return { ok: true, value: reader };
  #|   } catch (err) {
  #|     return { ok: false, error: err && err.message ? String(err.message) : String(err) };
  #|   }
  #| }

///|
extern "js" fn js_stream_read(reader : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (reader) => {
  #|   try { return reader.read(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_reader_release_lock(reader : @cf_sys.JsValue) -> Unit =
  #| (reader) => {
  #|   if (reader && typeof reader.releaseLock === "function") {
  #|     try { reader.releaseLock(); } catch (_) {}
  #|   }
  #| }

///|
extern "js" fn cancel_js_stream(stream : @cf_sys.JsValue) -> Unit =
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
  writer : @cf_sys.JsValue,
  chunk : Bytes,
) -> @cf_sys.JsValue =
  #| (writer, chunk) => {
  #|   try {
  #|     const bytes = chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk);
  #|     return writer.write(bytes);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_writer_close(writer : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (writer) => {
  #|   try { return writer.close(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_writer_abort(
  writer : @cf_sys.JsValue,
  reason : String,
) -> @cf_sys.JsValue =
  #| (writer, reason) => {
  #|   try { return writer.abort(new Error(reason)); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
/// Streaming readable body wrapping a native V8 `ReadableStream`.
struct ReadableStream {
  raw : @cf_sys.JsValue
  mut reader : @cf_sys.JsValue?
}

///|
/// Wrap a native JS `ReadableStream`.
pub fn ReadableStream::from_js(raw : @cf_sys.JsValue) -> ReadableStream {
  { raw, reader: None, }
}

///|
/// Return the underlying native JS `ReadableStream`.
fn ReadableStream::raw_js(self : ReadableStream) -> @cf_sys.JsValue {
  self.raw
}

///|
/// Wrap a `@cf_sys.ReadableStream` (e.g. from `R2ObjectBody::body()` or
/// `@cf_sys.Response::body()`) for zero-copy streaming into `@http.Response::stream`.
#warnings("-24")
pub fn ReadableStream::from_cf_sys(
  stream : @cf_sys.ReadableStream,
) -> ReadableStream raise @cf_sys.CfError {
  { raw: stream.as_js_value(), reader: None, }
}

///|
/// Unwrap this stream as a `@cf_sys.ReadableStream` (e.g. to pass directly to
/// `R2Bucket::put` or `@cf_sys.Response::new`).
#warnings("-24")
pub fn ReadableStream::to_cf_sys(
  self : ReadableStream,
) -> @cf_sys.ReadableStream raise @cf_sys.CfError {
  @cf_sys.ReadableStream::from_js_value(self.raw)
}

///|
/// Create a single-chunk readable stream from bytes.
pub fn ReadableStream::from_bytes(data : Bytes) -> ReadableStream {
  { raw: js_stream_from_bytes(data), reader: None, }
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
      let r = unwrap_http_envelope(js_stream_get_reader(self.raw))
      self.reader = Some(r)
      r
    }
  }
  errdefer {
    js_reader_release_lock(reader)
    self.reader = None
  }
  let res = @runtime.await_js(js_stream_read(reader))
  if @cf_sys.js_as_bool(@cf_sys.js_object_get(res, "done")) {
    js_reader_release_lock(reader)
    self.reader = None
    None
  } else {
    let bytes = @cf_sys.js_as_bytes(@cf_sys.js_object_get(res, "value")) catch {
      @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
    }
    Some(bytes)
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
  stream : @cf_sys.JsValue,
  reader : @cf_sys.JsValue,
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
#warnings("-67-24")
pub async fn ReadableStream::cancel(
  self : ReadableStream,
) -> Unit raise @runtime.HostError {
  let reader = self.reader.unwrap_or(@cf_sys.js_undefined())
  self.reader = None
  js_stream_cancel_immediate(self.raw, reader)
  ()
}

///|
/// Streaming writable chunk sink wrapping a V8 `TransformStream` writer.
struct StreamWriter {
  raw : @cf_sys.JsValue
  mut closed : Bool
}

///|
/// Create a connected readable/writable stream pair.
#warnings("-67")
pub async fn create_stream_pair() -> (ReadableStream, StreamWriter) raise @runtime.HostError {
  let pair = unwrap_http_envelope(js_stream_pair_create())
  let readable = ReadableStream::from_js(
    @cf_sys.js_object_get(pair, "readable"),
  )
  let writer : StreamWriter = {
    raw: @cf_sys.js_object_get(pair, "writer"),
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
/// Return the incoming request body as a streaming readable, if present.
pub fn Request::body_stream(
  self : Request,
) -> ReadableStream? raise @runtime.HostError {
  match self.body_cell.state {
    Streaming => raise @runtime.HostError("Body already used")
    Reading => raise @runtime.HostError("Body already used")
    Failed => raise @runtime.HostError("Body read failed")
    Buffered =>
      match self.body_cell.cached_bytes {
        Some(bytes) =>
          if bytes.length() > 0 {
            Some(ReadableStream::from_bytes(bytes))
          } else {
            None
          }
        None =>
          match self.body_cell.cached_text {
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
          let body = @cf_sys.js_object_get(raw, "body")
          if @cf_sys.js_is_nullish(body) {
            None
          } else {
            self.body_cell.state = Streaming
            Some(ReadableStream::from_js(body))
          }
        }
        None =>
          match self.body_cell.cached_bytes {
            Some(bytes) =>
              if bytes.length() > 0 {
                self.body_cell.state = Streaming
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
  headers? : &ToHeaders,
  content_type? : String,
) -> Response {
  let out_headers = match headers {
    Some(h) => Headers::from(h)
    None => Headers::new()
  }
  match content_type {
    Some(ct) => out_headers.set("content-type", ct)
    None => ()
  }
  Response::from_stream_js(stream.raw_js(), status~, headers=out_headers)
}
