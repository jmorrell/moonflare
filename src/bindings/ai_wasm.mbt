///|
pub async fn Ai::run(
  self : Ai,
  model : String,
  input : Json,
) -> Json raise @runtime.HostError {
  let _ = self.env
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("model", Json::string(model))
  m.set("input", input)
  let resp = @runtime.host_call("ai.run", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  match obj.get("result") {
    Some(v) => v
    None => Json::null()
  }
}
