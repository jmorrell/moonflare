///|
/// Register a `PipelineTransformationEntrypoint` `run` handler for a class name (WasmGC target).
pub fn on_pipeline_transform(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    Array[Json],
    PipelineBatchMetadata,
  ) -> Array[Json] raise Error,
) -> Unit {
  @transport.register_raw_pipeline_transform(class_name, async fn(
    payload,
    task_id,
    props,
  ) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
    let root = decode_event_meta(payload.meta)
    let records : Array[Json] = match root.get("records") {
      Some(Array(items)) => items
      _ => []
    }
    let meta_obj = match root.get("metadata") {
      Some(Object(obj)) => obj
      _ => Map([])
    }
    let metadata : PipelineBatchMetadata = {
      pipeline_id: obj_get_string_or(meta_obj, "pipelineId", ""),
      pipeline_name: obj_get_string_or(meta_obj, "pipelineName", ""),
    }
    let transformed = handler(ctx, env, records, metadata)
    let out = meta_map()
    out.set("records", Json::array(transformed))
    { meta: @runtime.stringify_json(Json::object(out)), body: b"" }
  })
}
