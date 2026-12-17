///|
extern "js" fn js_analytics_write_data_point(
  ae : @runtime.JsAny,
  data_point : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ae, dataPoint) => {
  #|   return Promise.resolve().then(() => ae.writeDataPoint(dataPoint));
  #| }

///|
fn analytics_strings_to_js(items : Array[String]) -> @runtime.JsAny {
  let arr = js_array_new()
  for item in items {
    js_array_push(arr, js_from_string(item))
  }
  arr
}

///|
fn analytics_doubles_to_js(items : Array[Double]) -> @runtime.JsAny {
  let arr = js_array_new()
  for item in items {
    js_array_push(arr, js_from_double(item))
  }
  arr
}

///|
pub async fn AnalyticsEngine::write_data_point(
  self : AnalyticsEngine,
  blobs~ : Array[String] = [],
  doubles~ : Array[Double] = [],
  indexes~ : Array[String] = [],
) -> Unit raise @runtime.HostError {
  let ae = self.env.js_binding(self.binding)
  let dp = js_obj_new()
  js_obj_set(dp, "blobs", analytics_strings_to_js(blobs))
  js_obj_set(dp, "doubles", analytics_doubles_to_js(doubles))
  js_obj_set(dp, "indexes", analytics_strings_to_js(indexes))
  let _ = @runtime.await_js(js_analytics_write_data_point(ae, dp))
  ()
}
