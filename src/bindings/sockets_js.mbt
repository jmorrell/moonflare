///|
extern "js" fn js_tcp_connect(
  hostname : String,
  port : Int32,
  secure_transport : String,
) -> @runtime.JsAny =
  #| (hostname, port, secureTransport) => (async () => {
  #|   const modName = "cloudflare:sockets";
  #|   const mod = await import(/* @vite-ignore */ modName);
  #|   const opts = {};
  #|   if (secureTransport != null && String(secureTransport) !== "") {
  #|     opts.secureTransport = String(secureTransport);
  #|   }
  #|   const socket = mod.connect({ hostname, port: port | 0 }, opts);
  #|   await socket.opened;
  #|   socket.closed.catch(() => {});
  #|   const state = (globalThis.__mf_tcp_sockets ||= { nextId: 1, sockets: new Map() });
  #|   if (state.nextId > 0x7ffffff0) state.nextId = 1;
  #|   let id = state.nextId++;
  #|   while (state.sockets.has(id)) id = state.nextId++;
  #|   state.sockets.set(id, { socket, writer: null, reader: null });
  #|   return id;
  #| })();

///|
extern "js" fn js_tcp_write(handle : Int32, data : Bytes) -> @runtime.JsAny =
  #| (handle, data) => (async () => {
  #|   const state = globalThis.__mf_tcp_sockets;
  #|   const entry = state && state.sockets.get(Number(handle));
  #|   if (!entry) throw new Error("TCP socket is not open");
  #|   if (!entry.writer) entry.writer = entry.socket.writable.getWriter();
  #|   await entry.writer.write(data);
  #| })();

///|
extern "js" fn js_tcp_read(handle : Int32) -> @runtime.JsAny =
  #| (handle) => (async () => {
  #|   const state = globalThis.__mf_tcp_sockets;
  #|   const entry = state && state.sockets.get(Number(handle));
  #|   if (!entry) throw new Error("TCP socket is not open");
  #|   if (!entry.reader) entry.reader = entry.socket.readable.getReader();
  #|   const res = await entry.reader.read();
  #|   if (res.done || res.value === null || res.value === undefined) return null;
  #|   return res.value instanceof Uint8Array ? res.value : new Uint8Array(res.value);
  #| })();

///|
extern "js" fn js_tcp_close(handle : Int32) -> @runtime.JsAny =
  #| (handle) => (async () => {
  #|   const state = globalThis.__mf_tcp_sockets;
  #|   if (!state) return;
  #|   const id = Number(handle);
  #|   const entry = state.sockets.get(id);
  #|   if (!entry) return;
  #|   state.sockets.delete(id);
  #|   try {
  #|     if (entry.reader) await entry.reader.cancel().catch(() => {});
  #|   } catch {
  #|     // ignore reader cancel errors
  #|   }
  #|   try {
  #|     await entry.socket.close();
  #|   } catch {
  #|     // ignore socket close errors
  #|   }
  #| })();

///|
pub async fn connect_tcp(
  hostname : String,
  port : Int32,
  secure_transport~ : String = "off",
) -> TcpSocket raise @runtime.HostError {
  let raw = @runtime.await_js(js_tcp_connect(hostname, port, secure_transport))
  { handle: @runtime.js_as_int(raw) }
}

///|
pub async fn TcpSocket::write(
  self : TcpSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_tcp_write(self.handle, data))
  ()
}

///|
pub async fn TcpSocket::read(
  self : TcpSocket,
) -> Bytes? raise @runtime.HostError {
  let raw = @runtime.await_js(js_tcp_read(self.handle))
  if @runtime.js_is_nullish(raw) {
    // Clean EOF: the remote peer closed the connection.
    None
  } else {
    Some(@runtime.js_as_bytes(raw))
  }
}

///|
pub async fn TcpSocket::close(
  self : TcpSocket,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_tcp_close(self.handle))
  ()
}
