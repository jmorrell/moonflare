///|
/// Return the current Unix wall-clock timestamp in milliseconds (`Date.now()`).
pub fn now_ms() -> Int64 {
  if !@transport.has_platform_transport() && !@transport.has_mock_host() {
    return 0L
  }
  let resp = @transport.host_call_sync("core.now", Json::empty_object()) catch {
    _ => return 0L
  }
  let parsed = parse_json(resp.meta) catch { _ => return 0L }
  match parsed {
    Object(obj) =>
      match obj.get("now") {
        Some(Number(n, ..)) => n.to_int64()
        _ => 0L
      }
    _ => 0L
  }
}

///|
/// Asynchronously sleep for `ms` milliseconds (`setTimeout`).
pub async fn sleep_ms(ms : Int) -> Unit raise HostError {
  let clamped = if ms > 0 { ms } else { 0 }
  let _ = transport_host_call("core.sleep", { "ms": clamped })
}
