///|
/// Batch metadata passed to a Cloudflare Pipelines transformation entrypoint
/// (`PipelineBatchMetadata` from `"cloudflare:pipelines"`).
pub(all) struct PipelineBatchMetadata {
  pipeline_id : String
  pipeline_name : String
}

///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare
/// `PipelineTransformationEntrypoint` (`"cloudflare:pipelines"`) via `moonflare/vite`.
///
/// ```moonbit nocheck
/// pub struct MyTransform {
///   ctx : @workers.ExecutionContext
///   env : @workers.Env
/// }
///
/// pub impl @workers.PipelineTransformationEntrypoint for MyTransform with init(ctx, env) {
///   { ctx, env }
/// }
///
/// pub impl @workers.PipelineTransformationEntrypoint for MyTransform with run(
///   self,
///   records,
///   metadata,
/// ) {
///   ...
/// }
/// ```
pub(open) trait PipelineTransformationEntrypoint {
  fn init(ExecutionContext, Env) -> Self
  async run(Self, Array[Json], PipelineBatchMetadata) -> Array[Json] raise Error
}
