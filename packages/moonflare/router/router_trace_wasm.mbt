///|
fn router_run_async(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
fn emit_trace_route(meta : Json) -> Unit {
  if !@runtime.has_platform_transport() {
    return
  }
  router_run_async(async fn() noraise {
    let _ = Some(@runtime.host_call("core.trace_route", meta)) catch {
      _ => None
    }
  })
}

///|
fn trace_matched_route(http_method : @http.Method, pattern : String) -> Unit {
  let m : Map[String, Json] = Map([])
  m.set("action", Json::string("route"))
  m.set("method", Json::string(http_method.to_string()))
  m.set("route", Json::string(pattern))
  emit_trace_route(Json::object(m))
}

///|
fn trace_route_error(err : Error) -> Unit {
  let m : Map[String, Json] = Map([])
  m.set("action", Json::string("error"))
  m.set("message", Json::string("\{err}"))
  emit_trace_route(Json::object(m))
}

///|
fn trace_5xx_status(status : Int32) -> Unit {
  if status < 500 {
    return
  }
  let m : Map[String, Json] = Map([])
  m.set("action", Json::string("status_error"))
  emit_trace_route(Json::object(m))
}
