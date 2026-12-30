///|
/// A Cloudflare `connect()` TCP socket backed directly by the native JS socket.
struct TcpSocket {
  state : @runtime.JsAny
}

///|
extern "js" fn js_tcp_connect(
  hostname : String,
  port : Int,
  secure_transport : String,
  allow_half_open : Bool,
) -> @runtime.JsAny =
  #| (hostname, port, secureTransport, allowHalfOpen) => (async () => {
  #|   const modName = "cloudflare:sockets";
  #|   const mod = await import(/* @vite-ignore */ modName);
  #|   const opts = {};
  #|   if (secureTransport != null && String(secureTransport) !== "") {
  #|     opts.secureTransport = String(secureTransport);
  #|   }
  #|   if (allowHalfOpen === true) {
  #|     opts.allowHalfOpen = true;
  #|   }
  #|   const socket = mod.connect({ hostname, port: port | 0 }, opts);
  #|   // Attach BEFORE awaiting `opened` so an immediate remote close/error is
  #|   // never left as an unhandled promise rejection.
  #|   socket.closed.catch(() => {});
  #|   await socket.opened;
  #|   return { socket, reader: null, writer: null, closed: false };
  #| })();

///|
extern "js" fn js_tcp_write(state : @runtime.JsAny, data : Bytes) -> @runtime.JsAny =
  #| (state, data) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (!state.writer) state.writer = state.socket.writable.getWriter();
  #|   await state.writer.write(data);
  #| })();

///|
extern "js" fn js_tcp_read(state : @runtime.JsAny) -> @runtime.JsAny =
  #| (state) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (!state.reader) state.reader = state.socket.readable.getReader();
  #|   const res = await state.reader.read();
  #|   if (res.done || res.value === null || res.value === undefined) return null;
  #|   const v = res.value;
  #|   return ArrayBuffer.isView(v)
  #|     ? new Uint8Array(v.buffer, v.byteOffset, v.byteLength)
  #|     : new Uint8Array(v);
  #| })();

///|
extern "js" fn js_tcp_close(state : @runtime.JsAny) -> @runtime.JsAny =
  #| (state) => (async () => {
  #|   if (!state || state.closed) return;
  #|   state.closed = true;
  #|   try {
  #|     // Cloudflare's socket.close() forcibly closes both stream sides; do NOT
  #|     // await reader.cancel() first (it can stall forever waiting on the peer).
  #|     if (state.reader) state.reader.cancel().catch(() => {});
  #|   } catch {
  #|     // ignore reader cancel errors (fire-and-forget)
  #|   }
  #|   // Propagate genuine socket.close() errors to the caller as HostError.
  #|   await state.socket.close();
  #| })();

///|
pub async fn connect_tcp(
  hostname : String,
  port : Int,
  secure_transport~ : String = "off",
  allow_half_open~ : Bool = false,
) -> TcpSocket raise @runtime.HostError {
  let raw = @runtime.await_js(
    js_tcp_connect(hostname, port, secure_transport, allow_half_open),
  )
  { state: raw }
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
  if @js_ffi.js_is_nullish(raw) {
    // Clean EOF: the remote peer closed the connection.
    None
  } else {
    Some(@js_ffi.js_as_bytes(raw))
  }
}

///|
pub async fn TcpSocket::close(
  self : TcpSocket,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_tcp_close(self.state))
  ()
}
