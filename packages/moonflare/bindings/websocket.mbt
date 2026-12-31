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
extern "js" fn js_ws_pair() -> @cf_sys.JsValue =
  #| () => {
  #|   try { return { ok: true, value: new WebSocketPair() }; }
  #|   catch (err) { return { ok: false, error: err && err.message ? String(err.message) : String(err) }; }
  #| }

///|
extern "js" fn js_ws_msg_is_string(msg : @cf_sys.JsValue) -> Bool =
  #| (msg) => typeof msg === "string"

///|
/// A Cloudflare Workers WebSocket backed directly by `@cf_sys.WebSocket`.
struct WebSocket {
  raw : @cf_sys.WebSocket
}

///|
fn WebSocket::from_js(raw : @cf_sys.JsValue) -> WebSocket {
  { raw: @cf_sys.WebSocket::from_js_value(raw), }
}

///|
/// Return the underlying `@cf_sys.WebSocket` handle.
pub fn WebSocket::raw(self : WebSocket) -> @cf_sys.WebSocket {
  self.raw
}

///|
fn WebSocket::raw_js(self : WebSocket) -> @cf_sys.JsValue {
  self.raw.as_js_value()
}

///|
pub fn WebSocketPair::new() -> (WebSocket, WebSocket) raise @runtime.HostError {
  let _marker = WebSocketPair::{ }
  let pair = unwrap_sync_envelope(js_ws_pair())
  (
    WebSocket::from_js(@cf_sys.js_array_get(pair, 0)),
    WebSocket::from_js(@cf_sys.js_array_get(pair, 1)),
  )
}

///|
pub fn WebSocket::accept(self : WebSocket) -> Unit raise @runtime.HostError {
  self.raw.accept() catch {
    err => raise to_host_err(err)
  }
}

///|
pub fn WebSocket::send_text(
  self : WebSocket,
  text : String,
) -> Unit raise @runtime.HostError {
  self.raw.send(@cf_sys.js_from_string(text)) catch {
    err => raise to_host_err(err)
  }
}

///|
pub fn WebSocket::send_bytes(
  self : WebSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  self.raw.send(@cf_sys.js_from_bytes(data)) catch {
    err => raise to_host_err(err)
  }
}

///|
pub fn WebSocket::close(
  self : WebSocket,
  code~ : Int32 = 1000,
  reason~ : String = "",
) -> Unit raise @runtime.HostError {
  self.raw.close(code=code.to_double(), reason~) catch {
    err => raise to_host_err(err)
  }
}

///|
/// Attach an arbitrary lossless `@cf_sys.JsValue` (structured-cloneable on V8)
/// to this hibernatable WebSocket (`ws.serializeAttachment(value)`).
pub fn WebSocket::serialize_attachment_js(
  self : WebSocket,
  value : @cf_sys.JsValue,
) -> Unit raise @runtime.HostError {
  self.raw.serialize_attachment(value) catch {
    err => raise to_host_err(err)
  }
}

///|
/// Read the raw `@cf_sys.JsValue` attachment previously stored on this
/// WebSocket (`ws.deserializeAttachment()`), returning `None` if absent.
pub fn WebSocket::deserialize_attachment_js(
  self : WebSocket,
) -> @cf_sys.JsValue? raise @runtime.HostError {
  let value = self.raw.deserialize_attachment() catch {
    err => raise to_host_err(err)
  }
  if @cf_sys.js_is_nullish(value) {
    None
  } else {
    Some(value)
  }
}

///|
/// Attach a lossless `StructuredValue` (`BigInt`, `Bytes`, `Date`, `Map`,
/// `Set`, etc.) to this hibernatable WebSocket.
pub fn WebSocket::serialize_attachment_structured(
  self : WebSocket,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  self.serialize_attachment_js(value.to_js_value())
}

///|
/// Read a lossless `StructuredValue` attachment from this hibernatable WebSocket.
pub fn WebSocket::deserialize_attachment_structured(
  self : WebSocket,
) -> StructuredValue? raise @runtime.HostError {
  match self.deserialize_attachment_js() {
    Some(v) => Some(StructuredValue::from_js_value(v))
    None => None
  }
}

///|
pub fn WebSocket::serialize_attachment(
  self : WebSocket,
  value : Json,
) -> Unit raise @runtime.HostError {
  self.serialize_attachment_js(@runtime.json_to_js_val(value))
}

///|
pub fn WebSocket::deserialize_attachment(
  self : WebSocket,
) -> Json? raise @runtime.HostError {
  match self.deserialize_attachment_js() {
    Some(value) => Some(@runtime.js_val_to_json_checked(value))
    None => None
  }
}

///|
/// Encode a typed value as JSON and attach it to this hibernatable WebSocket.
pub fn[T : ToJson] WebSocket::serialize_attachment_value(
  self : WebSocket,
  value : T,
) -> Unit raise @runtime.HostError {
  self.serialize_attachment(ToJson::to_json(value))
}

///|
/// Read and decode a typed JSON attachment from this hibernatable WebSocket.
pub fn[T : FromJson] WebSocket::deserialize_attachment_as(
  self : WebSocket,
) -> T? raise Error {
  match self.deserialize_attachment() {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
/// Build the HTTP 101 Switching Protocols response that upgrades a connection
/// to the given client-side WebSocket.
pub fn websocket_upgrade_response(
  client : WebSocket,
  headers? : &@http.ToHeaders,
) -> @http.Response {
  @http.Response::from_websocket_js(client.raw_js(), headers?)
}
