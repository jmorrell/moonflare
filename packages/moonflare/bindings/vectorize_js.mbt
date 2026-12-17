///|
extern "js" fn js_vectorize_query(
  index : @runtime.JsAny,
  vector : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (idx, vec, opts) => Promise.resolve().then(() => idx.query(vec, opts))

///|
extern "js" fn js_vectorize_vectors_op(
  index : @runtime.JsAny,
  op_name : String,
  vectors : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (idx, opName, vectors) => {
  #|   return Promise.resolve().then(() =>
  #|     opName === "insert" ? idx.insert(vectors) : idx.upsert(vectors),
  #|   );
  #| }

///|
extern "js" fn js_vectorize_get_by_ids(
  index : @runtime.JsAny,
  ids : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (idx, ids) => Promise.resolve().then(() => idx.getByIds(ids))

///|
extern "js" fn js_vectorize_delete_by_ids(
  index : @runtime.JsAny,
  ids : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (idx, ids) => Promise.resolve().then(() => idx.deleteByIds(ids))

///|
fn vectorize_vectors_to_js(
  vectors : Array[VectorizeVector],
) -> @runtime.JsAny {
  let arr = js_array_new()
  for vector in vectors {
    js_array_push(arr, @runtime.json_to_js_val(vectorize_vector_to_json(vector)))
  }
  arr
}

///|
fn vectorize_ids_to_js(ids : Array[String]) -> @runtime.JsAny {
  let arr = js_array_new()
  for id in ids {
    js_array_push(arr, js_from_string(id))
  }
  arr
}

///|
fn vectorize_result_to_json(raw : @runtime.JsAny) -> Json {
  if @runtime.js_is_nullish(raw) {
    Json::null()
  } else {
    @runtime.js_val_to_json(raw)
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
  let idx = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  js_obj_set(opts, "topK", js_from_int(top_k))
  js_obj_set(
    opts,
    "returnValues",
    @runtime.json_to_js_val(Json::boolean(return_values)),
  )
  js_obj_set(opts, "returnMetadata", js_from_string(return_metadata))
  match filter {
    Some(f) => js_obj_set(opts, "filter", @runtime.json_to_js_val(f))
    None => ()
  }
  let raw = @runtime.await_js(
    js_vectorize_query(
      idx,
      @runtime.json_to_js_val(double_array_to_json(vector)),
      opts,
    ),
  )
  vectorize_matches_from_json(@runtime.js_val_to_json(raw))
}

///|
pub async fn VectorizeIndex::insert(
  self : VectorizeIndex,
  vectors : Array[VectorizeVector],
) -> Json raise @runtime.HostError {
  let idx = self.env.js_binding(self.binding)
  let raw = @runtime.await_js(
    js_vectorize_vectors_op(idx, "insert", vectorize_vectors_to_js(vectors)),
  )
  vectorize_result_to_json(raw)
}

///|
pub async fn VectorizeIndex::upsert(
  self : VectorizeIndex,
  vectors : Array[VectorizeVector],
) -> Json raise @runtime.HostError {
  let idx = self.env.js_binding(self.binding)
  let raw = @runtime.await_js(
    js_vectorize_vectors_op(idx, "upsert", vectorize_vectors_to_js(vectors)),
  )
  vectorize_result_to_json(raw)
}

///|
pub async fn VectorizeIndex::get_by_ids(
  self : VectorizeIndex,
  ids : Array[String],
) -> Array[VectorizeVector] raise @runtime.HostError {
  let idx = self.env.js_binding(self.binding)
  let raw = @runtime.await_js(
    js_vectorize_get_by_ids(idx, vectorize_ids_to_js(ids)),
  )
  vectorize_vectors_from_json(@runtime.js_val_to_json(raw))
}

///|
pub async fn VectorizeIndex::delete_by_ids(
  self : VectorizeIndex,
  ids : Array[String],
) -> Json raise @runtime.HostError {
  let idx = self.env.js_binding(self.binding)
  let raw = @runtime.await_js(
    js_vectorize_delete_by_ids(idx, vectorize_ids_to_js(ids)),
  )
  vectorize_result_to_json(raw)
}
