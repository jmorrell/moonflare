///|
fn active_root_span() -> @cf_sys.Span? {
  let tracing = @cf_sys.tracing() catch { _ => return None }
  tracing.get_active_span() catch {
    _ => None
  }
}

///|
fn format_mount_prefix(prefix_segs : Array[String]) -> String {
  if prefix_segs.length() == 0 {
    return ""
  }
  let buf = StringBuilder()
  for seg in prefix_segs {
    buf.write_char('/')
    buf.write_string(seg)
  }
  buf.to_string()
}

///|
fn join_route_pattern(prefix : String, pattern : String) -> String {
  let mut p : StringView = prefix[:]
  while p.has_suffix("/") {
    p = p[:p.length() - 1]
  }
  if p.length() == 0 {
    return pattern
  }
  let norm_prefix = if p.has_prefix("/") {
    p.to_owned()
  } else {
    "/" + p.to_owned()
  }
  if pattern.length() == 0 || pattern == "/" {
    return norm_prefix
  }
  if pattern.has_prefix("/") {
    norm_prefix + pattern
  } else {
    norm_prefix + "/" + pattern
  }
}

///|
fn trace_matched_route(http_method : @http.Method, pattern : String) -> Unit {
  match active_root_span() {
    Some(span) => {
      let method_str = http_method.to_string()
      span.set_attr("http.route", pattern) catch { _ => () }
      span.update_name("\{method_str} \{pattern}") catch { _ => () }
    }
    None => ()
  }
}

///|
fn trace_route_error(err : Error) -> Unit {
  match active_root_span() {
    Some(span) => {
      let msg = "\{err}"
      span.record_exception(msg) catch { _ => () }
      span.set_status({
        code: @cf_sys.TracingSpanStatusCode::Error,
        message: Some(msg),
      }) catch {
        _ => ()
      }
    }
    None => ()
  }
}

///|
fn trace_5xx_status(status : Int) -> Unit {
  if status < 500 {
    return
  }
  match active_root_span() {
    Some(span) => {
      span.set_status({
        code: @cf_sys.TracingSpanStatusCode::Error,
        message: None,
      }) catch {
        _ => ()
      }
    }
    None => ()
  }
}
