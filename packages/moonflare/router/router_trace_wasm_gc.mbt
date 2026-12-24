///|
fn router_run_async(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
fn emit_trace_route(meta : Json) -> Unit {
  if !@transport.has_platform_transport() {
    return
  }
  router_run_async(async fn() noraise {
    let _ = Some(@transport.host_call("core.trace_route", meta)) catch {
      _ => None
    }
  })
}

///|
fn trace_matched_route(http_method : @http.Method, pattern : String) -> Unit {
  emit_trace_route({
    "action": "route",
    "method": http_method.to_string(),
    "route": pattern,
  })
}

///|
fn trace_route_error(err : Error) -> Unit {
  emit_trace_route({ "action": "error", "message": "\{err}" })
}

///|
fn trace_5xx_status(status : Int) -> Unit {
  if status < 500 {
    return
  }
  emit_trace_route({ "action": "status_error" })
}
