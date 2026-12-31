///|
/// A Cloudflare `connect()` TCP socket backed directly by the native JS socket.
struct TcpSocket {
  state : @cf_sys.JsValue
}

///|
extern "js" fn js_tcp_connect(
  hostname : String,
  port : Int32,
  secure_transport : String,
  allow_half_open : Bool,
) -> @cf_sys.JsValue =
  #| (hostname, port, secureTransport, allowHalfOpen) => (async () => {
  #|   const modName = "cloudflare:sockets";
  #|   const mod = await import(/* @vite-ignore */ modName);
  #|   const opts = {};
  #|   if (secureTransport != null && String(secureTransport) !== "") {
  #|     opts.secureTransport = String(secureTransport);
  #|   }
  #|   if (allowHalfOpen === true) opts.allowHalfOpen = true;
  #|   const socket = mod.connect({ hostname, port: port | 0 }, opts);
  #|   socket.closed.catch(() => {});
  #|   await socket.opened;
  #|   return { socket, reader: null, writer: null, closed: false };
  #| })();

///|
extern "js" fn js_tcp_write(
  state : @cf_sys.JsValue,
  data : Bytes,
) -> @cf_sys.JsValue =
  #| (state, data) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (!state.writer) state.writer = state.socket.writable.getWriter();
  #|   await state.writer.write(data);
  #| })();

///|
extern "js" fn js_tcp_read(state : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (state) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (!state.reader) state.reader = state.socket.readable.getReader();
  #|   const res = await state.reader.read();
  #|   if (res.done || res.value === null || res.value === undefined) return null;
  #|   return res.value;
  #| })();

///|
extern "js" fn js_tcp_close(state : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (state) => (async () => {
  #|   if (!state || state.closed) return;
  #|   state.closed = true;
  #|   try {
  #|     if (state.reader) state.reader.cancel().catch(() => {});
  #|   } catch {}
  #|   await state.socket.close();
  #| })();

///|
pub async fn connect_tcp(
  hostname : String,
  port : Int32,
  secure_transport~ : String = "off",
  allow_half_open~ : Bool = false,
) -> TcpSocket raise @runtime.HostError {
  let raw = @runtime.await_js(
    js_tcp_connect(hostname, port, secure_transport, allow_half_open),
  )
  { state: raw, }
}

///|
pub async fn TcpSocket::write(
  self : TcpSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_tcp_write(self.state, data))
  ()
}

///|
pub async fn TcpSocket::read(
  self : TcpSocket,
) -> Bytes? raise @runtime.HostError {
  let raw = @runtime.await_js(js_tcp_read(self.state))
  if @cf_sys.js_is_nullish(raw) {
    None
  } else {
    let bytes = @cf_sys.js_as_bytes(raw) catch { err => raise to_host_err(err) }
    Some(bytes)
  }
}

///|
pub async fn TcpSocket::close(
  self : TcpSocket,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_tcp_close(self.state))
  ()
}
