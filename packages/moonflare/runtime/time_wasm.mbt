///|
/// Return the current Unix wall-clock timestamp in milliseconds (`Date.now()`).
pub fn now_ms() -> Int64 {
  if !has_platform_transport() && mock_host.val is None {
    return 0L
  }
  let resp = host_call_sync("core.now", Json::object(Map([]))) catch {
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
pub async fn sleep_ms(ms : Int32) -> Unit raise HostError {
  let clamped = if ms > 0 { ms } else { 0 }
  let m : Map[String, Json] = Map([])
  m.set("ms", Json::number(clamped.to_double()))
  let _ = host_call("core.sleep", Json::object(m))
}
