///|
/// Streaming outbound fetch response exposing status, final URL, redirect
/// state, headers, and an unbuffered `ReadableStream` body.
pub(all) struct StreamingFetchResponse {
  status : Int32
  url : String
  redirected : Bool
  headers : @http.Headers
  body : @http.ReadableStream
}

///|
pub fn StreamingFetchResponse::ok(self : StreamingFetchResponse) -> Bool {
  self.status >= 200 && self.status < 300
}

///|
pub fn StreamingFetchResponse::header(
  self : StreamingFetchResponse,
  name : String,
) -> String? {
  self.headers.get(name)
}

///|
/// Drain the streaming response body as UTF-8 text.
pub async fn StreamingFetchResponse::text(
  self : StreamingFetchResponse,
) -> String raise @runtime.HostError {
  @runtime.decode_utf8_lossy(self.body.read_all())
}

///|
/// Drain the streaming response body as raw bytes.
pub async fn StreamingFetchResponse::bytes(
  self : StreamingFetchResponse,
) -> Bytes raise @runtime.HostError {
  self.body.read_all()
}

///|
/// Drain the streaming response body and parse it as JSON.
pub async fn StreamingFetchResponse::json(
  self : StreamingFetchResponse,
) -> Json raise @runtime.HostError {
  @runtime.parse_json(self.text())
}

///|
/// Cancel the streaming response body and release underlying resources.
pub async fn StreamingFetchResponse::cancel(
  self : StreamingFetchResponse,
) -> Unit raise @runtime.HostError {
  self.body.cancel()
}

///|
fn streaming_headers_from_pairs(
  pairs : Array[(String, String)],
) -> @http.Headers {
  let out = @http.Headers::new()
  for pair in pairs {
    out.append(pair.0, pair.1)
  }
  out
}
