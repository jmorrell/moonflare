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
