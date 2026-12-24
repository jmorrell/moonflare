///|
/// A WebSocket reference bridged to Wasm/WasmGC via the host handle table.
pub struct WebSocket {
  priv handle : Int
}

///|
fn WebSocket::from_handle(handle : Int) -> WebSocket {
  { handle, }
}

///|
fn WebSocket::handle_id(self : WebSocket) -> Int {
  self.handle
}

///|
pub async fn WebSocketPair::new() -> (WebSocket, WebSocket) raise @runtime.HostError {
  let _marker = WebSocketPair::{}
  let resp = host_call("ws.pair", Json::empty_object())
  let obj = parse_meta_object(resp.meta)
  let client = obj_get_int_or(obj, "clientHandle", 0)
  let server = obj_get_int_or(obj, "serverHandle", 0)
  (WebSocket::from_handle(client), WebSocket::from_handle(server))
}

///|
pub async fn WebSocket::accept(
  self : WebSocket,
) -> Unit raise @runtime.HostError {
  let _ = host_call("ws.accept", { "handle": self.handle })
  ()
}

///|
pub async fn WebSocket::send_text(
  self : WebSocket,
  text : String,
) -> Unit raise @runtime.HostError {
  let _ = host_call("ws.send_text", { "handle": self.handle, "text": text })
  ()
}

///|
pub async fn WebSocket::send_bytes(
  self : WebSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = host_call("ws.send_bytes", { "handle": self.handle }, body=data)
  ()
}

///|
pub async fn WebSocket::close(
  self : WebSocket,
  code~ : Int = 1000,
  reason~ : String = "",
) -> Unit raise @runtime.HostError {
  let _ = host_call("ws.close", {
    "handle": self.handle,
    "code": code,
    "reason": reason,
  })
  ()
}

///|
pub async fn WebSocket::serialize_attachment(
  self : WebSocket,
  value : Json,
) -> Unit raise @runtime.HostError {
  let _ = host_call("ws.serialize_attachment", {
    "handle": self.handle,
    "value": value,
  })
  ()
}

///|
pub async fn WebSocket::deserialize_attachment(
  self : WebSocket,
) -> Json? raise @runtime.HostError {
  let resp = host_call("ws.deserialize_attachment", { "handle": self.handle })
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", false) {
    None
  } else {
    Some(obj.get("value").unwrap_or(Json::null()))
  }
}

///|
fn websocket_upgrade_response_impl(
  client : WebSocket,
  headers : @http.Headers,
) -> @http.Response {
  @http.Response::from_websocket_handle(client.handle_id(), headers~)
}
