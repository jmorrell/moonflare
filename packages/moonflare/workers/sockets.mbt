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
) -> @cf_sys.JsPromise =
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
) -> @cf_sys.JsPromise =
  #| (state, data) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (!state.writer) state.writer = state.socket.writable.getWriter();
  #|   await state.writer.write(data);
  #| })();

///|
extern "js" fn js_tcp_read(state : @cf_sys.JsValue) -> @cf_sys.JsPromise =
  #| (state) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (!state.reader) state.reader = state.socket.readable.getReader();
  #|   const res = await state.reader.read();
  #|   if (res.done || res.value === null || res.value === undefined) return null;
  #|   return res.value;
  #| })();

///|
extern "js" fn js_tcp_from_socket(socket : @cf_sys.Socket) -> @cf_sys.JsPromise =
  #| (socket) => (async () => {
  #|   if (socket && socket.closed && typeof socket.closed.catch === "function") {
  #|     socket.closed.catch(() => {});
  #|   }
  #|   if (socket && socket.opened) {
  #|     await socket.opened;
  #|   }
  #|   return { socket, reader: null, writer: null, closed: false };
  #| })();

///|
extern "js" fn js_tcp_start_tls(
  state : @cf_sys.JsValue,
  expected_server_hostname : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (state, expectedServerHostname) => (async () => {
  #|   if (!state || state.closed) throw new Error("TCP socket is not open");
  #|   if (state.reader) {
  #|     try { state.reader.releaseLock(); } catch {}
  #|     state.reader = null;
  #|   }
  #|   if (state.writer) {
  #|     try { state.writer.releaseLock(); } catch {}
  #|     state.writer = null;
  #|   }
  #|   const opts =
  #|     expectedServerHostname !== undefined &&
  #|     expectedServerHostname !== null &&
  #|     String(expectedServerHostname) !== ""
  #|       ? { expectedServerHostname: String(expectedServerHostname) }
  #|       : undefined;
  #|   const upgraded = opts
  #|     ? state.socket.startTls(opts)
  #|     : state.socket.startTls();
  #|   state.closed = true;
  #|   if (upgraded && upgraded.closed && typeof upgraded.closed.catch === "function") {
  #|     upgraded.closed.catch(() => {});
  #|   }
  #|   if (upgraded && upgraded.opened) {
  #|     try {
  #|       await upgraded.opened;
  #|     } catch (err) {
  #|       try {
  #|         if (upgraded && typeof upgraded.close === "function") {
  #|           await upgraded.close();
  #|         }
  #|       } catch {}
  #|       throw err;
  #|     }
  #|   }
  #|   return { socket: upgraded, reader: null, writer: null, closed: false };
  #| })();

///|
extern "js" fn js_tcp_close(state : @cf_sys.JsValue) -> @cf_sys.JsPromise =
  #| (state) => (async () => {
  #|   if (!state || state.closed) return;
  #|   state.closed = true;
  #|   try {
  #|     if (state.reader) state.reader.cancel().catch(() => {});
  #|   } catch {}
  #|   try {
  #|     if (state.writer) state.writer.releaseLock();
  #|   } catch {}
  #|   await state.socket.close();
  #| })();

///|
/// TLS transport mode for Cloudflare TCP sockets (`connect()`).
#derive(Eq, Debug)
pub(all) enum SecureTransport {
  Off
  On
  StartTls
}

///|
pub fn SecureTransport::to_string(self : SecureTransport) -> String {
  match self {
    Off => "off"
    On => "on"
    StartTls => "starttls"
  }
}

///|
pub impl Show for SecureTransport with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub async fn connect_tcp(
  hostname : String,
  port : Int32,
  secure_transport~ : SecureTransport = Off,
  allow_half_open~ : Bool = false,
) -> TcpSocket raise @cf_sys.CfError {
  let raw = @cf_sys.await_promise(
    js_tcp_connect(
      hostname,
      port,
      secure_transport.to_string(),
      allow_half_open,
    ),
  )
  { state: raw, }
}

///|
pub async fn TcpSocket::write(
  self : TcpSocket,
  data : Bytes,
) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(js_tcp_write(self.state, data))
  ()
}

///|
pub async fn TcpSocket::read(self : TcpSocket) -> Bytes? raise @cf_sys.CfError {
  let raw = @cf_sys.await_promise(js_tcp_read(self.state))
  if @cf_sys.js_is_nullish(raw) {
    None
  } else {
    Some(@cf_sys.js_as_bytes(raw))
  }
}

///|
/// Wrap an existing Cloudflare `@cf_sys.Socket` (such as one returned by
/// `Hyperdrive::connect()`) as a `TcpSocket`, awaiting `socket.opened`.
pub async fn TcpSocket::from_socket(
  socket : @cf_sys.Socket,
) -> TcpSocket raise @cf_sys.CfError {
  let raw = @cf_sys.await_promise(js_tcp_from_socket(socket))
  { state: raw, }
}

///|
/// Upgrade a `SecureTransport::StartTls` socket to TLS (`socket.startTls()`),
/// releasing any active stream locks on the plaintext socket first and
/// returning the TLS-upgraded `TcpSocket`.
pub async fn TcpSocket::start_tls(
  self : TcpSocket,
  expected_server_hostname? : String,
) -> TcpSocket raise @cf_sys.CfError {
  let host_js = match expected_server_hostname {
    Some(h) => @cf_sys.js_from_string(h)
    None => @cf_sys.js_undefined()
  }
  let raw = @cf_sys.await_promise(js_tcp_start_tls(self.state, host_js))
  { state: raw, }
}

///|
pub async fn TcpSocket::close(self : TcpSocket) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(js_tcp_close(self.state))
  ()
}
