///|
/// A WebSocket reference bridged to Wasm/WasmGC via the host handle table.
pub struct WebSocket {
  priv handle : Int32
}

///|
pub fn WebSocket::from_handle(handle : Int32) -> WebSocket {
  { handle, }
}

///|
pub fn WebSocket::handle_id(self : WebSocket) -> Int32 {
  self.handle
}

///|
pub async fn WebSocketPair::new() -> (WebSocket, WebSocket) raise @runtime.HostError {
  let _marker = WebSocketPair::{ }
  let resp = @runtime.host_call("ws.pair", Json::object(meta_map()))
  let obj = parse_meta_object(resp.meta)
  let client = obj_get_int_or(obj, "clientHandle", 0)
  let server = obj_get_int_or(obj, "serverHandle", 0)
  (WebSocket::from_handle(client), WebSocket::from_handle(server))
}

///|
pub async fn WebSocket::accept(
  self : WebSocket,
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  let _ = @runtime.host_call("ws.accept", Json::object(m))
  ()
}

///|
pub async fn WebSocket::send_text(
  self : WebSocket,
  text : String,
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  m.set("text", Json::string(text))
  let _ = @runtime.host_call("ws.send_text", Json::object(m))
  ()
}

///|
pub async fn WebSocket::send_bytes(
  self : WebSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  let _ = @runtime.host_call("ws.send_bytes", Json::object(m), body=data)
  ()
}

///|
pub async fn WebSocket::close(
  self : WebSocket,
  code~ : Int32 = 1000,
  reason~ : String = "",
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  m.set("code", Json::number(code.to_double()))
  m.set("reason", Json::string(reason))
  let _ = @runtime.host_call("ws.close", Json::object(m))
  ()
}

///|
pub async fn WebSocket::serialize_attachment(
  self : WebSocket,
  value : Json,
) -> Unit raise @runtime.HostError {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  m.set("value", value)
  let _ = @runtime.host_call("ws.serialize_attachment", Json::object(m))
  ()
}

///|
pub async fn WebSocket::deserialize_attachment(
  self : WebSocket,
) -> Json? raise @runtime.HostError {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  let resp = @runtime.host_call("ws.deserialize_attachment", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", false) {
    None
  } else {
    Some(
      match obj.get("value") {
        Some(v) => v
        None => Json::null()
      },
    )
  }
}

///|
fn websocket_upgrade_response_impl(
  client : WebSocket,
  headers : @http.Headers,
) -> @http.Response {
  @http.Response::from_websocket_handle(client.handle_id(), headers~)
}

///|
/// Build a `DurableObjectResponse` that upgrades the request to `client`.
pub fn DurableObjectResponse::websocket_upgrade(
  client : WebSocket,
  headers~ : @http.Headers = @http.Headers::new(),
) -> DurableObjectResponse {
  let pairs = headers.entries()
  pairs.push((ws_upgrade_header_name(), client.handle_id().to_string()))
  { status: 101, headers: pairs, body: b"" }
}
