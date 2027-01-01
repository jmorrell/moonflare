///|
extern "js" fn js_date_now() -> Double =
  #| () => Date.now()

///|
extern "js" fn js_set_timeout_promise(ms : Int32) -> @cf_sys.JsPromise =
  #| (ms) => new Promise((resolve) => setTimeout(resolve, ms > 0 ? ms : 0))

///|
/// Return the current Unix wall-clock timestamp in milliseconds (`Date.now()`).
pub fn now_ms() -> Int64 {
  js_date_now().to_int64()
}

///|
/// Asynchronously sleep for `ms` milliseconds (`setTimeout`).
pub async fn sleep_ms(ms : Int32) -> Unit raise CfError {
  let _ = @cf_sys.await_promise(js_set_timeout_promise(ms))
}
