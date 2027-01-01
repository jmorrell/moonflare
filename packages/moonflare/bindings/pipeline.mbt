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
  js_set_class_sink("pipelineTransform", class_name, fn(
    raw_records : @cf_sys.JsValue,
    raw_meta : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    @runtime.run_js_promise(async fn() {
      let records = decode_json_array_checked(raw_records)
      let metadata : PipelineBatchMetadata = {
        pipeline_id: js_prop_str_or(raw_meta, "pipelineId", ""),
        pipeline_name: js_prop_str_or(raw_meta, "pipelineName", ""),
      }
      let out = handler(
        @runtime.ExecutionContext::from_js(ctx),
        @runtime.Env::from_js(env),
        records,
        metadata,
      )
      @cf_sys.json_to_js_value(Json::array(out))
    })
  })
}
