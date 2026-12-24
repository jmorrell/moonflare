///|
/// Perform an async WasmGC host call, converting `TransportError` into `@runtime.HostError`.
pub async fn host_call(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> @transport.TransportResponse raise @runtime.HostError {
  @transport.host_call(op, meta, body~) catch {
    err => raise @runtime.HostError(err.message())
  }
}

///|
/// Perform a synchronous WasmGC host call, converting `TransportError` into `@runtime.HostError`.
pub fn host_call_sync(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> @transport.TransportResponse raise @runtime.HostError {
  @transport.host_call_sync(op, meta, body~) catch {
    err => raise @runtime.HostError(err.message())
  }
}
