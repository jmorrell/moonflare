///|
pub async fn Hyperdrive::config(
  self : Hyperdrive,
) -> HyperdriveConfig raise @runtime.HostError {
  let _ = self.env
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  let resp = @runtime.host_call("hyperdrive.config", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  {
    connection_string: obj_get_string_or(obj, "connectionString", ""),
    host: obj_get_string_or(obj, "host", ""),
    port: obj_get_int_or(obj, "port", 0),
    user: obj_get_string_or(obj, "user", ""),
    password: obj_get_string_or(obj, "password", ""),
    database: obj_get_string_or(obj, "database", ""),
  }
}
