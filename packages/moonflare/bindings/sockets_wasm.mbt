///|
/// A Cloudflare `connect()` TCP socket bridged to Wasm/WasmGC via the host
/// handle table.
pub struct TcpSocket {
  priv handle : Int32
}

///|
fn tcp_meta(self : TcpSocket) -> Json {
  let m = meta_map()
  m.set("handle", Json::number(self.handle.to_double()))
  Json::object(m)
}

///|
pub async fn connect_tcp(
  hostname : String,
  port : Int32,
  secure_transport~ : String = "off",
  allow_half_open~ : Bool = false,
) -> TcpSocket raise @runtime.HostError {
  let m = meta_map()
  m.set("hostname", Json::string(hostname))
  m.set("port", Json::number(port.to_double()))
  m.set("secureTransport", Json::string(secure_transport))
  m.set("allowHalfOpen", Json::boolean(allow_half_open))
  let resp = @runtime.host_call("sockets.connect", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  { handle: obj_get_int_or(obj, "handle", 0) }
}

///|
pub async fn TcpSocket::write(
  self : TcpSocket,
  data : Bytes,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.host_call("sockets.write", tcp_meta(self), body=data)
  ()
}

///|
pub async fn TcpSocket::read(
  self : TcpSocket,
) -> Bytes? raise @runtime.HostError {
  let r = @runtime.host_call("sockets.read", tcp_meta(self))
  let parsed = @runtime.parse_json(r.meta) catch { _ => Json::null() }
  let obj = match parsed {
    Object(m) => m
    _ => Map([])
  }
  if obj_get_bool_or(obj, "found", true) {
    Some(r.body)
  } else {
    // Clean EOF: the remote peer closed the connection.
    None
  }
}

///|
pub async fn TcpSocket::close(
  self : TcpSocket,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.host_call("sockets.close", tcp_meta(self))
  ()
}
