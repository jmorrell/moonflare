///|
/// Server-Sent Events writer backed by a streaming `StreamWriter`.
struct SseWriter {
  writer : StreamWriter
}

///|
fn SseWriter::new(writer : StreamWriter) -> SseWriter {
  { writer, }
}

///|
/// Strip CR and LF characters so they cannot be injected into single-line SSE
/// field names (`event`, `id`).
fn strip_crlf(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if c != '\r' && c != '\n' {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
fn contains_nul(s : String) -> Bool {
  s.contains_char('\u{0}')
}

///|
/// Normalize `\r\n` and standalone `\r` line endings to `\n` before emitting
/// SSE `data:` / comment lines.
fn normalize_newlines(s : String) -> String {
  s.replace_all(old="\r\n", new="\n").replace_all(old="\r", new="\n")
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
) -> Unit raise @cf_sys.CfError {
  let buf = StringBuilder()
  match event {
    Some(event_name) => {
      buf.write_string("event: ")
      buf.write_string(strip_crlf(event_name))
      buf.write_string("\n")
    }
    None => ()
  }
  match id {
    Some(id_value) => {
      if contains_nul(id_value) {
        raise @cf_sys.CfError::from_message("SSE id must not contain NUL")
      }
      buf.write_string("id: ")
      buf.write_string(strip_crlf(id_value))
      buf.write_string("\n")
    }
    None => ()
  }
  match retry {
    Some(retry_ms) => {
      if retry_ms < 0 {
        raise @cf_sys.CfError::from_message("SSE retry must be non-negative")
      }
      buf.write_string("retry: ")
      buf.write_string(retry_ms.to_string())
      buf.write_string("\n")
    }
    None => ()
  }
  for raw_line in normalize_newlines(data).split("\n") {
    buf.write_string("data: ")
    buf.write_string(raw_line.to_owned())
    buf.write_string("\n")
  }
  buf.write_string("\n")
  self.writer.write_text(buf.to_string())
}

///|
/// Write a single SSE event with a JSON-serialized `data:` payload.
pub async fn SseWriter::send_json(
  self : SseWriter,
  payload : @json.Json,
  event? : String,
  id? : String,
  retry? : Int32,
) -> Unit raise @cf_sys.CfError {
  self.send(@cf_sys.stringify_json(payload), event?, id?, retry?)
}

///|
/// Write a single SSE event with a typed value serialized via `ToJson`.
pub async fn[T : @json.ToJson] SseWriter::send_value(
  self : SseWriter,
  value : T,
  event? : String,
  id? : String,
  retry? : Int32,
) -> Unit raise @cf_sys.CfError {
  self.send_json(@json.ToJson::to_json(value), event?, id?, retry?)
}

///|
/// Write an SSE comment line (commonly used for keep-alives).
pub async fn SseWriter::comment(
  self : SseWriter,
  text : String,
) -> Unit raise @cf_sys.CfError {
  let buf = StringBuilder()
  for raw_line in normalize_newlines(text).split("\n") {
    buf.write_string(": ")
    buf.write_string(raw_line.to_owned())
    buf.write_string("\n")
  }
  buf.write_string("\n")
  self.writer.write_text(buf.to_string())
}

///|
/// Close the underlying event stream.
pub async fn SseWriter::close(
  self : SseWriter,
) -> Unit raise @cf_sys.CfError {
  self.writer.close()
}

///|
extern "js" fn js_console_error(message : String) -> Unit =
  #| (message) => { console.error(message); }

///|
/// Create an SSE streaming response. The producer runs as a detached
/// background task (so its host calls survive `fetch` returning) and the writer
/// is closed when it finishes. If the producer (or closing the writer) raises,
/// `on_error` is invoked when provided (otherwise the error is logged via
/// `console.error`) and the underlying writer is aborted with the error reason.
/// A caller-supplied `cache-control` header (case-insensitive) is preserved;
/// otherwise `cache-control: no-cache` is set by default.
pub async fn Response::sse(
  producer : async (SseWriter) -> Unit raise Error,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
  on_error? : (Error) -> Unit,
) -> Response raise @cf_sys.CfError {
  let (stream, writer) = create_stream_pair()
  let sse = SseWriter::new(writer)
  let response_headers = match headers {
    Some(h) => Headers::from(h)
    None => Headers::new()
  }
  if !response_headers.has("cache-control") {
    response_headers.set("cache-control", "no-cache")
  }
  let response = Response::stream(
    stream,
    status~,
    headers=response_headers,
    content_type="text/event-stream; charset=utf-8",
  )
  @cf_sys.spawn_background(async fn() {
    try {
      producer(sse)
      sse.close()
    } catch {
      err => {
        match on_error {
          Some(handler) => handler(err)
          None => js_console_error("Response::sse producer error: \{err}")
        }
        let _ = writer.abort(reason="\{err}") catch { _ => () }
      }
    }
  })
  response
}
