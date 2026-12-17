///|
/// Server-Sent Events writer backed by a streaming `StreamWriter`.
pub struct SseWriter {
  priv writer : StreamWriter
}

///|
fn SseWriter::new(writer : StreamWriter) -> SseWriter {
  { writer, }
}

///|
/// Write a single SSE event. Multi-line data is split into multiple `data:`
/// fields; the event terminates with a blank line.
pub async fn SseWriter::send(
  self : SseWriter,
  data : String,
  event? : String,
  id? : String,
  retry? : Int32,
) -> Unit raise @runtime.HostError {
  let buf = StringBuilder()
  match event {
    Some(event_name) => {
      buf.write_string("event: ")
      buf.write_string(event_name)
      buf.write_string("\n")
    }
    None => ()
  }
  match id {
    Some(id_value) => {
      buf.write_string("id: ")
      buf.write_string(id_value)
      buf.write_string("\n")
    }
    None => ()
  }
  match retry {
    Some(retry_ms) => {
      buf.write_string("retry: ")
      buf.write_string(retry_ms.to_string())
      buf.write_string("\n")
    }
    None => ()
  }
  for raw_line in data.split("\n") {
    buf.write_string("data: ")
    buf.write_string(raw_line.to_owned())
    buf.write_string("\n")
  }
  buf.write_string("\n")
  self.writer.write_text(buf.to_string())
}

///|
/// Write an SSE comment line (commonly used for keep-alives).
pub async fn SseWriter::comment(
  self : SseWriter,
  text : String,
) -> Unit raise @runtime.HostError {
  let buf = StringBuilder()
  for raw_line in text.split("\n") {
    buf.write_string(": ")
    buf.write_string(raw_line.to_owned())
    buf.write_string("\n")
  }
  buf.write_string("\n")
  self.writer.write_text(buf.to_string())
}

///|
/// Close the underlying event stream.
pub async fn SseWriter::close(self : SseWriter) -> Unit raise @runtime.HostError {
  self.writer.close()
}

///|
fn copy_headers_for_stream(headers : Headers) -> Headers {
  let out = Headers::new()
  for pair in headers.items {
    out.append(pair.0, pair.1)
  }
  out
}

///|
/// Create an SSE streaming response. The producer runs asynchronously and the
/// writer is closed when it finishes (or aborted if it raises).
pub async fn Response::sse(
  producer : async (SseWriter) -> Unit raise Error,
  status~ : Int32 = 200,
  headers~ : Headers = Headers::new(),
) -> Response raise @runtime.HostError {
  let (stream, writer) = create_stream_pair()
  let sse = SseWriter::new(writer)
  let response_headers = copy_headers_for_stream(headers)
  response_headers.set("cache-control", "no-cache")
  let response = Response::stream(
    stream,
    status~,
    headers=response_headers,
    content_type="text/event-stream; charset=utf-8",
  )
  @runtime.run_async_for_test(async fn() noraise {
    let failed = try {
      producer(sse)
      sse.close()
      false
    } catch {
      _ => true
    }
    if failed {
      let _ = writer.abort(reason="sse producer failed") catch { _ => () }
    }
  })
  response
}
