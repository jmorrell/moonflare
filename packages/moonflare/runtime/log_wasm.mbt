///|
fn log_emit(level : String, event : String, data : Json?) -> Unit {
  let m : Map[String, Json] = Map([])
  m.set("level", Json::string(level))
  m.set("event", Json::string(event))
  match data {
    Some(j) => m.set("data", j)
    None => ()
  }
  let meta = Json::object(m)
  run_async_raw(async fn() noraise {
    let _ = Some(host_call("core.log", meta)) catch { _ => None }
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
