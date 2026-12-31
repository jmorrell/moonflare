///|
extern "js" fn js_ws_pair() -> @runtime.JsAny =
  #| () => {
  #|   try {
  #|     return new WebSocketPair();
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_accept(ws : @runtime.JsAny) -> @runtime.JsAny =
  #| (ws) => {
  #|   try {
  #|     ws.accept();
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_send_text(
  ws : @runtime.JsAny,
  text : String,
) -> @runtime.JsAny =
  #| (ws, text) => {
  #|   try {
  #|     ws.send(text);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_send_bytes(
  ws : @runtime.JsAny,
  data : Bytes,
) -> @runtime.JsAny =
  #| (ws, data) => {
  #|   try {
  #|     ws.send(data);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_close(
  ws : @runtime.JsAny,
  code : Int,
  reason : String,
) -> @runtime.JsAny =
  #| (ws, code, reason) => {
  #|   try {
  #|     ws.close(code, reason);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_serialize_attachment(
  ws : @runtime.JsAny,
  value : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ws, value) => {
  #|   try {
  #|     ws.serializeAttachment(value);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_deserialize_attachment(
  ws : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ws) => {
  #|   try {
  #|     return ws.deserializeAttachment();
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_ws_msg_is_string(msg : @runtime.JsAny) -> Bool =
  #| (msg) => typeof msg === "string"

///|
/// A Cloudflare Workers WebSocket backed directly by the native JS object.
struct WebSocket {
  raw : @runtime.JsAny
}

///|
fn WebSocket::from_js(raw : @runtime.JsAny) -> WebSocket {
  { raw, }
}

///|
fn WebSocket::raw_js(self : WebSocket) -> @runtime.JsAny {
  self.raw
}

///|
pub async fn WebSocketPair::new() -> (WebSocket, WebSocket) raise @runtime.HostError {
  let _marker = WebSocketPair::{ }
  let pair = @runtime.await_js(js_ws_pair())
  (
    WebSocket::{ raw: @js_ffi.js_array_get(pair, 0) },
    WebSocket::{ raw: @js_ffi.js_array_get(pair, 1) },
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
  code~ : Int = 1000,
  reason~ : String = "",
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_ws_close(self.raw, code, reason))
  ()
}

///|
/// Attach an arbitrary lossless `@cf_sys.JsValue` (structured-cloneable on V8)
/// to this hibernatable WebSocket (`ws.serializeAttachment(value)`).
pub async fn WebSocket::serialize_attachment_js(
  self : WebSocket,
  value : @cf_sys.JsValue,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_ws_serialize_attachment(self.raw, value))
  ()
}

///|
/// Read the raw `@cf_sys.JsValue` attachment previously stored on this
/// WebSocket (`ws.deserializeAttachment()`), returning `None` if absent.
pub async fn WebSocket::deserialize_attachment_js(
  self : WebSocket,
) -> @cf_sys.JsValue? raise @runtime.HostError {
  let value = @runtime.await_js(js_ws_deserialize_attachment(self.raw))
  if @js_ffi.js_is_nullish(value) {
    None
  } else {
    Some(value)
  }
}

///|
/// Attach a lossless `StructuredValue` (`BigInt`, `Bytes`, `Date`, `Map`,
/// `Set`, etc.) to this hibernatable WebSocket.
pub async fn WebSocket::serialize_attachment_structured(
  self : WebSocket,
  value : StructuredValue,
) -> Unit raise @runtime.HostError {
  self.serialize_attachment_js(value.to_js_value())
}

///|
/// Read a lossless `StructuredValue` attachment from this hibernatable WebSocket.
pub async fn WebSocket::deserialize_attachment_structured(
  self : WebSocket,
) -> StructuredValue? raise @runtime.HostError {
  match self.deserialize_attachment_js() {
    Some(v) => Some(StructuredValue::from_js_value(v))
    None => None
  }
}

///|
pub async fn WebSocket::serialize_attachment(
  self : WebSocket,
  value : Json,
) -> Unit raise @runtime.HostError {
  self.serialize_attachment_js(@runtime.json_to_js_val(value))
}

///|
pub async fn WebSocket::deserialize_attachment(
  self : WebSocket,
) -> Json? raise @runtime.HostError {
  match self.deserialize_attachment_js() {
    Some(value) => Some(@runtime.js_val_to_json_checked(value))
    None => None
  }
}

///|
/// Encode a typed value as JSON and attach it to this hibernatable WebSocket.
pub async fn[T : ToJson] WebSocket::serialize_attachment_value(
  self : WebSocket,
  value : T,
) -> Unit raise @runtime.HostError {
  self.serialize_attachment(ToJson::to_json(value))
}

///|
/// Read and decode a typed JSON attachment from this hibernatable WebSocket.
pub async fn[T : FromJson] WebSocket::deserialize_attachment_as(
  self : WebSocket,
) -> T? raise Error {
  match self.deserialize_attachment() {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
fn websocket_upgrade_response_impl(
  client : WebSocket,
  headers : @http.Headers,
) -> @http.Response {
  @http.Response::from_websocket_js(client.raw_js(), headers~)
}
