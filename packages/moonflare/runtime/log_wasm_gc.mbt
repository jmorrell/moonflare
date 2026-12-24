///|
fn log_emit(level : String, event : String, data : Json?) -> Unit {
  let meta : Json = match data {
    Some(j) => { "level": level, "event": event, "data": j }
    None => { "level": level, "event": event }
  }
  @transport.run_async(async fn() noraise {
    let _ = Some(@transport.host_call("core.log", meta)) catch { _ => None }
  })
}

///|
/// Emit a structured info log line via the host `core.log` op.
pub fn log_info(event : String, data? : Json) -> Unit {
  log_emit("info", event, data)
}

///|
/// Emit a structured warning log line via the host `core.log` op.
pub fn log_warn(event : String, data? : Json) -> Unit {
  log_emit("warn", event, data)
}

///|
/// Emit a structured error log line via the host `core.log` op.
pub fn log_error(event : String, data? : Json) -> Unit {
  log_emit("error", event, data)
}
