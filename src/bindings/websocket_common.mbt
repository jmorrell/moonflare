///|
/// A message received on a Durable Object WebSocket.
pub(all) enum WebSocketMessage {
  Text(String)
  Binary(Bytes)
}

///|
/// Constructor namespace for Cloudflare Workers `WebSocketPair`.
pub struct WebSocketPair {}

///|
/// Build the HTTP 101 Switching Protocols response that upgrades a connection
/// to the given server-side WebSocket.
pub fn websocket_upgrade_response(
  client : WebSocket,
  headers~ : @http.Headers = @http.Headers::new(),
) -> @http.Response {
  websocket_upgrade_response_impl(client, headers)
}

///|
/// Internal marker header used to carry a pending WebSocket upgrade out of a
/// `DurableObjectResponse` without changing its public record shape.
fn ws_upgrade_header_name() -> String {
  "x-moonflare-websocket-handle"
}

///|
/// Remove the internal WebSocket upgrade marker header, returning the cleaned
/// header list and the upgrade token (if any).
fn split_ws_upgrade_headers(
  headers : Array[(String, String)],
) -> (Array[(String, String)], String?) {
  let out : Array[(String, String)] = []
  let mut token : String? = None
  let marker = ws_upgrade_header_name()
  for pair in headers {
    if pair.0.equal_ignore_ascii_case(marker) {
      token = Some(pair.1)
    } else {
      out.push(pair)
    }
  }
  (out, token)
}
