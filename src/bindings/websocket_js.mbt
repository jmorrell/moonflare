///|
extern "js" fn js_ws_pair() -> @runtime.JsAny =
  #| () => Promise.resolve().then(() => new WebSocketPair())

///|
extern "js" fn js_ws_accept(ws : @runtime.JsAny) -> @runtime.JsAny =
  #| (ws) => Promise.resolve().then(() => { ws.accept(); })

///|
extern "js" fn js_ws_send_text(
  ws : @runtime.JsAny,
  text : String,
) -> @runtime.JsAny =
  #| (ws, text) => Promise.resolve().then(() => { ws.send(text); })

///|
extern "js" fn js_ws_send_bytes(
  ws : @runtime.JsAny,
  data : Bytes,
) -> @runtime.JsAny =
  #| (ws, data) => Promise.resolve().then(() => { ws.send(data); })

///|
extern "js" fn js_ws_close(
  ws : @runtime.JsAny,
  code : Int32,
  reason : String,
) -> @runtime.JsAny =
  #| (ws, code, reason) => Promise.resolve().then(() => { ws.close(code, reason); })

///|
extern "js" fn js_ws_serialize_attachment(
  ws : @runtime.JsAny,
  value : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ws, value) => Promise.resolve().then(() => { ws.serializeAttachment(value); })

///|
extern "js" fn js_ws_deserialize_attachment(
  ws : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ws) => Promise.resolve().then(() => ws.deserializeAttachment())

///|
extern "js" fn js_ws_msg_is_string(msg : @runtime.JsAny) -> Bool =
  #| (msg) => typeof msg === "string"

///|
/// A Cloudflare Workers WebSocket backed directly by the native JS object.
pub struct WebSocket {
  priv raw : @runtime.JsAny
}

///|
pub fn WebSocket::from_js(raw : @runtime.JsAny) -> WebSocket {
  { raw, }
}

///|
pub fn WebSocket::raw_js(self : WebSocket) -> @runtime.JsAny {
  self.raw
}

///|
pub async fn WebSocketPair::new() -> (WebSocket, WebSocket) raise @runtime.HostError {
  let _marker = WebSocketPair::{ }
  let pair = @runtime.await_js(js_ws_pair())
  (
    WebSocket::{ raw: js_array_get(pair, 0) },
    WebSocket::{ raw: js_array_get(pair, 1) },
  )
}

///|
pub async fn WebSocket::accept(
  self : WebSocket,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_ws_accept(self.raw))
  ()
}

///|
pub async fn WebSocket::send_text(
  self : WebSocket,
  text : String,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_ws_send_text(self.raw, text))
  ()
}

///|
pub async fn WebSocket::send_bytes(
  self : WebSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_ws_send_bytes(self.raw, data))
  ()
}

///|
pub async fn WebSocket::close(
  self : WebSocket,
  code~ : Int32 = 1000,
  reason~ : String = "",
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_ws_close(self.raw, code, reason))
  ()
}

///|
pub async fn WebSocket::serialize_attachment(
  self : WebSocket,
  value : Json,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_ws_serialize_attachment(self.raw, @runtime.json_to_js_val(value)),
  )
  ()
}

///|
pub async fn WebSocket::deserialize_attachment(
  self : WebSocket,
) -> Json? raise @runtime.HostError {
  let value = @runtime.await_js(js_ws_deserialize_attachment(self.raw))
  if @runtime.js_is_nullish(value) {
    None
  } else {
    Some(@runtime.js_val_to_json(value))
  }
}

///|
fn websocket_upgrade_response_impl(
  client : WebSocket,
  headers : @http.Headers,
) -> @http.Response {
  @http.Response::from_websocket_js(client.raw_js(), headers~)
}

///|
let next_ws_upgrade_token : Ref[Int32] = { val: 1, }

///|
let ws_upgrade_registry : Map[String, @runtime.JsAny] = Map([])

///|
fn register_ws_upgrade(raw : @runtime.JsAny) -> String {
  let n = next_ws_upgrade_token.val
  next_ws_upgrade_token.val = if n >= 2147483647 { 1 } else { n + 1 }
  let token = n.to_string()
  ws_upgrade_registry.set(token, raw)
  token
}

///|
fn take_ws_upgrade(token : String) -> @runtime.JsAny? {
  let value = ws_upgrade_registry.get(token)
  ws_upgrade_registry.remove(token)
  value
}

///|
/// Build a `DurableObjectResponse` that upgrades the request to `client`.
pub fn DurableObjectResponse::websocket_upgrade(
  client : WebSocket,
  headers~ : @http.Headers = @http.Headers::new(),
) -> DurableObjectResponse {
  let pairs = headers.entries()
  pairs.push((ws_upgrade_header_name(), register_ws_upgrade(client.raw_js())))
  { status: 101, headers: pairs, body: b"" }
}
