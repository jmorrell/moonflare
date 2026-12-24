///|
async fn stream_host_call(
  op : String,
  meta : @json.Json,
  body~ : Bytes = b"",
) -> @transport.TransportResponse raise @runtime.HostError {
  @transport.host_call(op, meta, body~) catch {
    @transport.TransportError(msg) => raise @runtime.HostError(msg)
  }
}

///|
fn stream_meta_handle(handle : Int32) -> @json.Json {
  let m : Map[String, @json.Json] = Map([])
  m.set("handle", @json.Json::number(handle.to_double()))
  @json.Json::object(m)
}

///|
fn stream_parse_meta_object(
  meta : String,
) -> Map[String, @json.Json] raise @runtime.HostError {
  match @runtime.parse_json(meta) {
    @json.Json::Object(obj) => obj
    _ => Map([])
  }
}

///|
fn stream_meta_int(
  obj : Map[String, @json.Json],
  key : String,
) -> Int32 {
  match obj.get(key) {
    Some(@json.Json::Number(n, ..)) => n.to_int()
    _ => 0
  }
}

///|
fn stream_meta_bool(
  obj : Map[String, @json.Json],
  key : String,
) -> Bool {
  match obj.get(key) {
    Some(@json.Json::True) => true
    Some(@json.Json::False) => false
    _ => false
  }
}

///|
/// Streaming readable body backed by a host handle or an in-memory buffer.
pub struct ReadableStream {
  priv mut handle : Int32
  priv mut buffered : Bytes?
}

///|
/// Wrap a host stream handle.
pub fn ReadableStream::from_handle(handle : Int32) -> ReadableStream {
  { handle, buffered: None }
}

///|
/// Return the underlying host stream handle (`0` for buffered streams).
pub fn ReadableStream::handle_id(self : ReadableStream) -> Int32 {
  self.handle
}

///|
/// Create an in-memory single-chunk readable stream.
pub fn ReadableStream::from_bytes(data : Bytes) -> ReadableStream {
  { handle: 0, buffered: Some(data) }
}

///|
/// Wrap a `@cf_sys.ReadableStream` (e.g. from `R2ObjectBody::body()` or
/// `@cf_sys.Response::body()`) for zero-copy streaming into `@http.Response::stream`.
pub fn ReadableStream::from_cf_sys(
  stream : @cf_sys.ReadableStream,
) -> ReadableStream raise @cf_sys.CfError {
  let id = @cf_sys.readable_stream_to_handle(stream)
  { handle: id, buffered: None }
}

///|
/// Unwrap this stream as a `@cf_sys.ReadableStream` (e.g. to pass directly to
/// `R2Bucket::put` or `@cf_sys.Response::new`).
pub fn ReadableStream::to_cf_sys(
  self : ReadableStream,
) -> @cf_sys.ReadableStream raise @cf_sys.CfError {
  if self.handle != 0 {
    @cf_sys.readable_stream_from_handle(self.handle)
  } else {
    let bytes = match self.buffered {
      Some(b) => b
      None => b""
    }
    @cf_sys.ReadableStream::from_bytes(bytes)
  }
}

///|
/// For buffered streams, return the remaining buffered bytes (empty for host
/// streams or already-drained buffered streams).
pub fn ReadableStream::buffered_bytes_remaining(self : ReadableStream) -> Bytes {
  match self.buffered {
    Some(data) => data
    None => b""
  }
}

///|
/// Read the next chunk from the stream, returning `None` on EOF.
pub async fn ReadableStream::read(
  self : ReadableStream,
) -> Bytes? raise @runtime.HostError {
  if self.handle != 0 {
    let resp = stream_host_call(
      "stream.read",
      stream_meta_handle(self.handle),
    )
    let obj = stream_parse_meta_object(resp.meta)
    if stream_meta_bool(obj, "done") {
      self.handle = 0
      None
    } else {
      Some(resp.body)
    }
  } else {
    match self.buffered {
      Some(data) => {
        self.buffered = None
        if data.length() > 0 {
          Some(data)
        } else {
          None
        }
      }
      None => None
    }
  }
}

///|
/// Drain the entire stream into a single `Bytes` buffer.
pub async fn ReadableStream::read_all(
  self : ReadableStream,
) -> Bytes raise @runtime.HostError {
  if self.handle != 0 {
    let resp = stream_host_call(
      "stream.read_all",
      stream_meta_handle(self.handle),
    )
    self.handle = 0
    resp.body
  } else {
    match self.buffered {
      Some(data) => {
        self.buffered = None
        data
      }
      None => b""
    }
  }
}

///|
/// Cancel the stream and release its host handle.
pub async fn ReadableStream::cancel(
  self : ReadableStream,
) -> Unit raise @runtime.HostError {
  if self.handle != 0 {
    let _ = stream_host_call(
      "stream.cancel",
      stream_meta_handle(self.handle),
    )
    self.handle = 0
  }
  self.buffered = None
  ()
}

///|
/// Streaming writable chunk sink backed by a host writer handle.
pub struct StreamWriter {
  priv mut handle : Int32
  priv mut closed : Bool
}

///|
/// Create a connected readable/writable stream pair via the host stream ops.
pub async fn create_stream_pair() -> (
  ReadableStream,
  StreamWriter,
) raise @runtime.HostError {
  let meta : Map[String, @json.Json] = Map([])
  let resp = stream_host_call("stream.create", @json.Json::object(meta))
  let obj = stream_parse_meta_object(resp.meta)
  let readable_handle = stream_meta_int(obj, "readableHandle")
  let writer_handle = stream_meta_int(obj, "writerHandle")
  if readable_handle == 0 || writer_handle == 0 {
    raise @runtime.HostError("stream.create returned invalid handles")
  }
  (
    ReadableStream::from_handle(readable_handle),
    { handle: writer_handle, closed: false },
  )
}

///|
/// Write raw bytes to the stream.
pub async fn StreamWriter::write_bytes(
  self : StreamWriter,
  chunk : Bytes,
) -> Unit raise @runtime.HostError {
  if self.closed || self.handle == 0 {
    raise @runtime.HostError("StreamWriter is closed")
  }
  let _ = stream_host_call(
    "stream.write",
    stream_meta_handle(self.handle),
    body=chunk,
  )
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
  if self.handle != 0 {
    let _ = stream_host_call(
      "stream.close",
      stream_meta_handle(self.handle),
    )
    self.handle = 0
  }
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
  if self.handle != 0 {
    let m : Map[String, @json.Json] = Map([])
    m.set("handle", @json.Json::number(self.handle.to_double()))
    m.set("reason", @json.Json::string(reason))
    let _ = stream_host_call("stream.abort", @json.Json::object(m))
    self.handle = 0
  }
  ()
}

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
      if self.body.length() > 0 {
        Some(ReadableStream::from_bytes(self.body))
      } else {
        None
      }
    Unread =>
      if self.body_stream_handle != 0 {
        self.body_state = Streaming
        Some(ReadableStream::from_handle(self.body_stream_handle))
      } else if self.body.length() > 0 {
        self.body_state = Streaming
        Some(ReadableStream::from_bytes(self.body))
      } else {
        None
      }
  }
}

///|
/// Build a streaming response from a `ReadableStream`.
pub fn Response::stream(
  stream : ReadableStream,
  status~ : Int = 200,
  headers~ : Headers = Headers::new(),
  content_type? : String,
) -> Response {
  let out_headers = copy_headers_for_stream(headers)
  match content_type {
    Some(ct) => out_headers.set("content-type", ct)
    None => ()
  }
  if stream.handle != 0 {
    Response::from_stream_handle(stream.handle, status~, headers=out_headers)
  } else {
    // Buffered stream: emit a plain body so the bytes are preserved rather
    // than serializing an empty `streamHandle == 0` response.
    Response::new(stream.buffered_bytes_remaining(), status~, headers=out_headers)
  }
}
