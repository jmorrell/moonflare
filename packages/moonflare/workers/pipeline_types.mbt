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
/// Define an inherent constructor `pub [async] fn MyTransform::init(ctx, env)`
/// accepting `AppEnv`, `@workers.Env`, or any `@workers.FromEnv`.
///
/// ```moonbit nocheck
/// pub struct MyTransform {
///   ctx : @workers.ExecutionContext
///   env : AppEnv
/// }
///
/// pub fn MyTransform::init(
///   ctx : @workers.ExecutionContext,
///   env : AppEnv,
/// ) -> MyTransform {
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
  async run(Self, Array[Json], PipelineBatchMetadata) -> Array[Json] raise Error
}
