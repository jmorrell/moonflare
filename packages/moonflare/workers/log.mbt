///|
extern "js" fn js_console_log_event(event : String) -> Unit =
  #| (event) => { console.log(event); }

///|
extern "js" fn js_console_log_event_data(
  event : String,
  data : @cf_sys.JsValue,
) -> Unit =
  #| (event, data) => { console.log(event, data); }

///|
extern "js" fn js_console_warn_event(event : String) -> Unit =
  #| (event) => { console.warn(event); }

///|
extern "js" fn js_console_warn_event_data(
  event : String,
  data : @cf_sys.JsValue,
) -> Unit =
  #| (event, data) => { console.warn(event, data); }

///|
extern "js" fn js_console_error_event(event : String) -> Unit =
  #| (event) => { console.error(event); }

///|
extern "js" fn js_console_error_event_data(
  event : String,
  data : @cf_sys.JsValue,
) -> Unit =
  #| (event, data) => { console.error(event, data); }

///|
/// Emit a structured info log line via `console.log`.
pub fn log_info(event : String, data? : Json) -> Unit {
  match data {
    Some(j) => js_console_log_event_data(event, @cf_sys.json_to_js_value(j))
    None => js_console_log_event(event)
  }
}

///|
/// Emit a structured warning log line via `console.warn`.
pub fn log_warn(event : String, data? : Json) -> Unit {
  match data {
    Some(j) => js_console_warn_event_data(event, @cf_sys.json_to_js_value(j))
    None => js_console_warn_event(event)
  }
}

///|
/// Emit a structured error log line via `console.error`.
pub fn log_error(event : String, data? : Json) -> Unit {
  match data {
    Some(j) => js_console_error_event_data(event, @cf_sys.json_to_js_value(j))
    None => js_console_error_event(event)
  }
}
