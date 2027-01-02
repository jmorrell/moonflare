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
  #|   catch (err) { return { ok: false, error: err }; }
  #| }

///|
/// A Cloudflare Workers WebSocket backed directly by `@cf_sys.WebSocket`.
struct WebSocket {
  raw : @cf_sys.WebSocket
}

///|
/// Wrap a native V8/Cloudflare `WebSocket` handle.
pub fn WebSocket::from_js(raw : @cf_sys.JsValue) -> WebSocket {
  { raw: @cf_sys.WebSocket::from_js_value(raw), }
}

///|
/// Return the underlying `@cf_sys.WebSocket` handle.
pub fn WebSocket::raw(self : WebSocket) -> @cf_sys.WebSocket {
  self.raw
}

///|
pub fn WebSocketPair::new() -> (WebSocket, WebSocket) raise @cf_sys.CfError {
  let _marker = WebSocketPair::{ }
  let pair = unwrap_http_envelope(js_ws_pair())
  (
    WebSocket::from_js(@cf_sys.js_array_get(pair, 0)),
    WebSocket::from_js(@cf_sys.js_array_get(pair, 1)),
  )
}

///|
pub fn WebSocket::accept(self : WebSocket) -> Unit raise @cf_sys.CfError {
  self.raw.accept()
}

///|
extern "js" fn js_ws_strict_eq(
  a : @cf_sys.JsValue,
  b : @cf_sys.JsValue,
) -> Bool =
  #| (a, b) => a === b

///|
/// Strict JS reference equality (`===`) between two WebSocket handles.
pub impl Eq for WebSocket with equal(self, other) {
  js_ws_strict_eq(self.raw.as_js_value(), other.raw.as_js_value())
}

///|
pub fn WebSocket::send_text(
  self : WebSocket,
  text : String,
) -> Unit raise @cf_sys.CfError {
  self.raw.send(@cf_sys.js_from_string(text))
}

///|
/// Serialize a JSON payload and send it as a text WebSocket frame.
pub fn WebSocket::send_json(
  self : WebSocket,
  payload : @json.Json,
) -> Unit raise @cf_sys.CfError {
  self.send_text(@cf_sys.stringify_json(payload))
}

///|
/// Serialize a typed value via `ToJson` and send it as a text WebSocket frame.
pub fn[T : @json.ToJson] WebSocket::send_value(
  self : WebSocket,
  value : T,
) -> Unit raise @cf_sys.CfError {
  self.send_json(@json.ToJson::to_json(value))
}

///|
pub fn WebSocket::send_bytes(
  self : WebSocket,
  data : Bytes,
) -> Unit raise @cf_sys.CfError {
  self.raw.send(@cf_sys.js_from_bytes(data))
}

///|
pub fn WebSocket::close(
  self : WebSocket,
  code~ : Int32 = 1000,
  reason~ : String = "",
) -> Unit raise @cf_sys.CfError {
  self.raw.close(code~, reason~)
}

///|
fn normalize_ws_close_code(code : Int32) -> Int32 {
  if code == 1004 || code == 1005 || code == 1006 || code == 1015 {
    1000
  } else if (code >= 1000 && code <= 1014) || (code >= 3000 && code <= 4999) {
    code
  } else {
    1000
  }
}

///|
/// Safely acknowledge a WebSocket close handshake per RFC 6455: clamps
/// reserved codes (`1004`/`1005`/`1006`/`1015`) and out-of-range codes to
/// `1000`, and swallows already-closed errors cleanly.
pub fn WebSocket::acknowledge_close(
  self : WebSocket,
  code? : Int32 = 1000,
  reason? : String = "",
) -> Unit {
  let safe_code = normalize_ws_close_code(code)
  let _ = self.close(code=safe_code, reason~) catch { _ => () }
}

///|
/// Attach an arbitrary lossless `@cf_sys.JsValue` (structured-cloneable on V8)
/// to this hibernatable WebSocket (`ws.serializeAttachment(value)`).
pub fn WebSocket::serialize_attachment_js(
  self : WebSocket,
  value : @cf_sys.JsValue,
) -> Unit raise @cf_sys.CfError {
  self.raw.serialize_attachment(value)
}

///|
/// Read the raw `@cf_sys.JsValue` attachment previously stored on this
/// WebSocket (`ws.deserializeAttachment()`), returning `None` if absent.
pub fn WebSocket::deserialize_attachment_js(
  self : WebSocket,
) -> @cf_sys.JsValue? raise @cf_sys.CfError {
  let value = self.raw.deserialize_attachment()
  if @cf_sys.js_is_nullish(value) {
    None
  } else {
    Some(value)
  }
}

///|
/// Attach a lossless `@cf_sys.StructuredValue` (`BigInt`, `Bytes`, `Date`,
/// `Map`, `Set`, etc.) to this hibernatable WebSocket.
pub fn WebSocket::serialize_attachment_structured(
  self : WebSocket,
  value : @cf_sys.StructuredValue,
) -> Unit raise @cf_sys.CfError {
  self.serialize_attachment_js(value.to_js_value())
}

///|
/// Read a lossless `@cf_sys.StructuredValue` attachment from this hibernatable
/// WebSocket.
pub fn WebSocket::deserialize_attachment_structured(
  self : WebSocket,
) -> @cf_sys.StructuredValue? raise @cf_sys.CfError {
  match self.deserialize_attachment_js() {
    Some(v) => Some(@cf_sys.StructuredValue::from_js_value(v))
    None => None
  }
}

///|
pub fn WebSocket::serialize_attachment(
  self : WebSocket,
  value : Json,
) -> Unit raise @cf_sys.CfError {
  self.serialize_attachment_js(@cf_sys.json_to_js_value(value))
}

///|
pub fn WebSocket::deserialize_attachment(
  self : WebSocket,
) -> Json? raise @cf_sys.CfError {
  match self.deserialize_attachment_js() {
    Some(value) => Some(@cf_sys.js_to_json_checked(value))
    None => None
  }
}

///|
/// Encode a typed value as JSON and attach it to this hibernatable WebSocket.
pub fn[T : ToJson] WebSocket::serialize_attachment_value(
  self : WebSocket,
  value : T,
) -> Unit raise @cf_sys.CfError {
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
  headers? : &ToHeaders,
) -> Response {
  Response::from_websocket_js(client.raw().as_js_value(), headers?)
}
