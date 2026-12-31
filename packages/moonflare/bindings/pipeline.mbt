///|
/// Register a `PipelineTransformationEntrypoint` `run` handler for a class name.
pub fn on_pipeline_transform(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    Array[Json],
    PipelineBatchMetadata,
  ) -> Array[Json] raise Error,
) -> Unit {
  register_js_pipeline_transform(class_name, async fn(
    raw_records,
    raw_meta,
    env,
    ctx,
  ) {
    let records = decode_json_array_checked(raw_records)
    let metadata : PipelineBatchMetadata = {
      pipeline_id: js_prop_str_or(raw_meta, "pipelineId", ""),
      pipeline_name: js_prop_str_or(raw_meta, "pipelineName", ""),
    }
    let out = handler(ctx, env, records, metadata)
    @runtime.json_to_js_val(Json::array(out))
  })
}
