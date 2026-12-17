///|
pub async fn AnalyticsEngine::write_data_point(
  self : AnalyticsEngine,
  blobs~ : Array[String] = [],
  doubles~ : Array[Double] = [],
  indexes~ : Array[String] = [],
) -> Unit raise @runtime.HostError {
  let _ = self.env
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("blobs", string_array_to_json(blobs))
  m.set("doubles", double_array_to_json(doubles))
  m.set("indexes", string_array_to_json(indexes))
  let _ = @runtime.host_call("analytics.write_data_point", Json::object(m))
  ()
}
