///|
fn vectorize_base_meta(self : VectorizeIndex) -> Map[String, Json] {
  let _ = self.env
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m
}

///|
fn vectorize_vectors_to_json(
  vectors : Array[VectorizeVector],
) -> Array[Json] {
  let out : Array[Json] = []
  for vector in vectors {
    out.push(vectorize_vector_to_json(vector))
  }
  out
}

///|
fn vectorize_ids_to_json(ids : Array[String]) -> Array[Json] {
  let out : Array[Json] = []
  for id in ids {
    out.push(Json::string(id))
  }
  out
}

///|
fn vectorize_result_from_obj(obj : Map[String, Json]) -> Json {
  match obj.get("result") {
    Some(v) => v
    None => Json::object(obj)
  }
}

///|
pub async fn VectorizeIndex::query(
  self : VectorizeIndex,
  vector : Array[Double],
  top_k~ : Int32 = 5,
  return_values~ : Bool = false,
  return_metadata~ : String = "none",
  filter? : Json,
) -> Array[VectorizeMatch] raise @runtime.HostError {
  let m = vectorize_base_meta(self)
  m.set("vector", double_array_to_json(vector))
  m.set("topK", Json::number(top_k.to_double()))
  m.set("returnValues", Json::boolean(return_values))
  m.set("returnMetadata", Json::string(return_metadata))
  m.set("filter", opt_json(filter))
  let resp = @runtime.host_call("vectorize.query", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  vectorize_matches_from_json(Json::object(obj))
}

///|
pub async fn VectorizeIndex::insert(
  self : VectorizeIndex,
  vectors : Array[VectorizeVector],
) -> Json raise @runtime.HostError {
  let m = vectorize_base_meta(self)
  m.set("vectors", Json::array(vectorize_vectors_to_json(vectors)))
  let resp = @runtime.host_call("vectorize.insert", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  vectorize_result_from_obj(obj)
}

///|
pub async fn VectorizeIndex::upsert(
  self : VectorizeIndex,
  vectors : Array[VectorizeVector],
) -> Json raise @runtime.HostError {
  let m = vectorize_base_meta(self)
  m.set("vectors", Json::array(vectorize_vectors_to_json(vectors)))
  let resp = @runtime.host_call("vectorize.upsert", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  vectorize_result_from_obj(obj)
}

///|
pub async fn VectorizeIndex::get_by_ids(
  self : VectorizeIndex,
  ids : Array[String],
) -> Array[VectorizeVector] raise @runtime.HostError {
  let m = vectorize_base_meta(self)
  m.set("ids", Json::array(vectorize_ids_to_json(ids)))
  let resp = @runtime.host_call("vectorize.get_by_ids", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  vectorize_vectors_from_json(Json::object(obj))
}

///|
pub async fn VectorizeIndex::delete_by_ids(
  self : VectorizeIndex,
  ids : Array[String],
) -> Json raise @runtime.HostError {
  let m = vectorize_base_meta(self)
  m.set("ids", Json::array(vectorize_ids_to_json(ids)))
  let resp = @runtime.host_call("vectorize.delete_by_ids", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  vectorize_result_from_obj(obj)
}
