///|
/// Re-export `@cf_sys.ReadableStream` directly so `@http.ReadableStream` and
/// `@cf.ReadableStream` are the exact same native V8 `ReadableStream` type.
pub using @cf_sys {type ReadableStream}

///|
extern "js" fn js_stream_pair_create() -> @cf_sys.JsValue =
  #| () => {
  #|   try {
  #|     const ts = new TransformStream();
  #|     return { ok: true, value: { readable: ts.readable, writer: ts.writable.getWriter() } };
  #|   } catch (err) {
  #|     return { ok: false, error: err };
  #|   }
  #| }

///|
extern "js" fn cancel_js_stream(stream : @cf_sys.JsValue) -> Unit =
  #| (stream) => {
  #|   try {
  #|     if (stream && typeof stream.cancel === "function") {
  #|       stream.cancel().catch(() => {});
  #|     }
  #|   } catch (_) {}
  #| }

///|
extern "js" fn js_writer_write(
  writer : @cf_sys.JsValue,
  chunk : Bytes,
) -> @cf_sys.JsPromise =
  #| (writer, chunk) => {
  #|   try {
  #|     const bytes = chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk);
  #|     return writer.write(bytes);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_writer_close(writer : @cf_sys.JsValue) -> @cf_sys.JsPromise =
  #| (writer) => {
  #|   try { return writer.close(); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_writer_abort(
  writer : @cf_sys.JsValue,
  reason : String,
) -> @cf_sys.JsPromise =
  #| (writer, reason) => {
  #|   try { return writer.abort(new Error(reason)); }
  #|   catch (err) { return Promise.reject(err); }
  #| }

///|
/// Streaming writable chunk sink wrapping a V8 `TransformStream` writer.
struct StreamWriter {
  raw : @cf_sys.JsValue
  mut closed : Bool
}

///|
/// Create a connected readable/writable stream pair.
#warnings("-67")
pub async fn create_stream_pair() -> (ReadableStream, StreamWriter) raise @cf_sys.CfError {
  let pair = unwrap_http_envelope(js_stream_pair_create())
  let readable = ReadableStream::from_js_value(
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
) -> Unit raise @cf_sys.CfError {
  if self.closed {
    raise @cf_sys.CfError::from_message("StreamWriter is closed")
  }
  let _ = @cf_sys.await_promise(js_writer_write(self.raw, chunk))
  ()
}

///|
/// Write UTF-8 text to the stream.
pub async fn StreamWriter::write_text(
  self : StreamWriter,
  text : String,
) -> Unit raise @cf_sys.CfError {
  self.write_bytes(@runtime.encode_utf8(text))
}

///|
/// Close the stream writer.
pub async fn StreamWriter::close(
  self : StreamWriter,
) -> Unit raise @cf_sys.CfError {
  if self.closed {
    return
  }
  self.closed = true
  let _ = @cf_sys.await_promise(js_writer_close(self.raw))
  ()
}

///|
/// Abort the stream writer with an error reason.
pub async fn StreamWriter::abort(
  self : StreamWriter,
  reason~ : String = "aborted",
) -> Unit raise @cf_sys.CfError {
  if self.closed {
    return
  }
  self.closed = true
  let _ = @cf_sys.await_promise(js_writer_abort(self.raw, reason))
  ()
}

///|
/// Return the incoming request body as a streaming readable, if present.
pub fn Request::body_stream(
  self : Request,
) -> ReadableStream? raise @cf_sys.CfError {
  match self.body_cell.state {
    Streaming => raise @cf_sys.CfError::from_message("Body already used")
    Reading => raise @cf_sys.CfError::from_message("Body already used")
    Failed => raise @cf_sys.CfError::from_message("Body read failed")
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
            Some(ReadableStream::from_js_value(body))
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
  Response::from_stream_js(stream.as_js_value(), status~, headers=out_headers)
}
