///|
/// Register a `PipelineTransformationEntrypoint` `run` handler for a class name (JS target).
pub fn on_pipeline_transform(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    Array[Json],
    PipelineBatchMetadata,
  ) -> Array[Json] raise Error,
) -> Unit {
  @host.register_js_pipeline_transform(class_name, async fn(
    raw_records,
    raw_meta,
    env,
    ctx,
  ) {
    let records : Array[Json] = []
    let len = @js_ffi.js_array_len(raw_records)
    for i = 0; i < len; i = i + 1 {
      records.push(
        @runtime.js_val_to_json_checked(@js_ffi.js_array_get(raw_records, i)),
      )
    }
    let metadata : PipelineBatchMetadata = {
      pipeline_id: js_prop_str_or(raw_meta, "pipelineId", ""),
      pipeline_name: js_prop_str_or(raw_meta, "pipelineName", ""),
    }
    let out = handler(ctx, env, records, metadata)
    @runtime.json_to_js_val(Json::array(out))
  })
}
