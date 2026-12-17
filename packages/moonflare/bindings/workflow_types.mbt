///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare
/// `WorkflowEntrypoint` via `moonflare/vite`, then define:
///
/// ```moonbit
/// pub async fn MyWorkflow::run(
///   self : MyWorkflow,
///   event : @bindings.WorkflowEvent,
///   step : @bindings.WorkflowStep,
/// ) -> Json raise Error { ... }
/// ```
pub(open) trait WorkflowEntrypoint {
  fn init(@runtime.ExecutionContext, @runtime.Env) -> Self
}

///|
/// The event delivered to a WorkflowEntrypoint `run` handler.
pub(all) struct WorkflowEvent {
  payload : Json
  timestamp : String
  instance_id : String
  workflow_name : String
}

///|
/// Decode `payload` into a typed value implementing `@json.FromJson`.
pub fn[T : @json.FromJson] WorkflowEvent::payload_as(
  self : WorkflowEvent,
) -> T raise Error {
  @json.from_json(self.payload)
}

///|
/// Metadata passed to a `step.do` callback for the current attempt.
pub(all) struct WorkflowStepContext {
  step_name : String
  step_count : Int32
  attempt : Int32
}

///|
/// Retry and timeout configuration for `step.do`.
pub(all) struct WorkflowStepConfig {
  retries_limit : Int32?
  retries_delay : String?
  retries_backoff : String?
  timeout : String?
}

///|
/// Construct a `WorkflowStepConfig` using labelled optional arguments.
pub fn WorkflowStepConfig::new(
  retries_limit? : Int32,
  retries_delay? : String,
  retries_backoff? : String,
  timeout? : String,
) -> WorkflowStepConfig {
  { retries_limit, retries_delay, retries_backoff, timeout }
}

///|
/// An event returned by `step.wait_for_event`.
pub(all) struct WorkflowStepEvent {
  payload : Json
  timestamp : String
  event_type : String
}

///|
/// Decode `payload` into a typed value implementing `@json.FromJson`.
pub fn[T : @json.FromJson] WorkflowStepEvent::payload_as(
  self : WorkflowStepEvent,
) -> T raise Error {
  @json.from_json(self.payload)
}
