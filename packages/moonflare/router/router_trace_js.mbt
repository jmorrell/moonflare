///|
fn active_root_span() -> @cf_sys.Span? {
  let tracing = @cf_sys.tracing() catch { _ => return None }
  tracing.get_active_span() catch {
    _ => None
  }
}

///|
fn trace_matched_route(http_method : @http.Method, pattern : String) -> Unit {
  match active_root_span() {
    Some(span) => {
      let method_str = http_method.to_string()
      let _ = span.set_attribute("http.route", pattern) catch { _ => span }
      let _ = span.update_name("\{method_str} \{pattern}") catch { _ => span }
    }
    None => ()
  }
}

///|
fn trace_route_error(err : Error) -> Unit {
  match active_root_span() {
    Some(span) => {
      let msg = "\{err}"
      let exc = Json::object(
        Map([("name", Json::string("Error")), ("message", Json::string(msg))]),
      )
      span.record_exception(exc) catch { _ => () }
      let _ = span.set_status({
        code: @cf_sys.TracingSpanStatusCode::Error,
        message: Some(msg),
      }) catch {
        _ => span
      }
    }
    None => ()
  }
}

///|
fn trace_5xx_status(status : Int32) -> Unit {
  if status < 500 {
    return
  }
  match active_root_span() {
    Some(span) => {
      let _ = span.set_status({
        code: @cf_sys.TracingSpanStatusCode::Error,
        message: None,
      }) catch {
        _ => span
      }
    }
    None => ()
  }
}
