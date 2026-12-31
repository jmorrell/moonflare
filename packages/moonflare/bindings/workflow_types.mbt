///|
/// Fatal error raised inside a Workflow step (`WorkflowStep::do_step`) or
/// `WorkflowEntrypoint::run` to fail immediately without triggering retries
/// (`NonRetryableError` from `"cloudflare:workflows"`).
#derive(Debug)
pub(all) suberror NonRetryableError {
  NonRetryableError(String)
}

///|
/// Return the underlying error message of a `NonRetryableError`.
pub fn NonRetryableError::message(self : NonRetryableError) -> String {
  match self {
    NonRetryableError(msg) => msg
  }
}

///|
/// Return the error message as a `String`.
pub fn NonRetryableError::to_string(self : NonRetryableError) -> String {
  self.message()
}

///|
pub impl Show for NonRetryableError with output(self, logger) {
  logger.write_string(self.message())
}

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
  raw_payload : @cf_sys.JsValue
  timestamp : String
  instance_id : String
  workflow_name : String
}

///|
/// Return the raw lossless `@cf_sys.JsValue` payload delivered to the workflow.
pub fn WorkflowEvent::payload_js(self : WorkflowEvent) -> @cf_sys.JsValue {
  self.raw_payload
}

///|
/// Decode the workflow payload losslessly into a `StructuredValue`.
pub fn WorkflowEvent::payload_structured(
  self : WorkflowEvent,
) -> StructuredValue raise @runtime.HostError {
  StructuredValue::from_js_value(self.raw_payload)
}

///|
/// Decode `payload` into a typed value implementing `@json.FromJson`.
pub fn[T : @json.FromJson] WorkflowEvent::payload_as(
  self : WorkflowEvent,
) -> T raise @json.JsonDecodeError {
  @json.from_json(self.payload)
}

///|
/// Metadata passed to a `step.do` callback for the current attempt.
pub(all) struct WorkflowStepContext {
  step_name : String
  step_count : Int
  attempt : Int
}

///|
/// Retry and timeout configuration for `step.do`.
pub(all) struct WorkflowStepConfig {
  retries_limit : Int?
  retries_delay : String?
  retries_backoff : String?
  timeout : String?
}

///|
/// Construct a `WorkflowStepConfig` using labelled optional arguments.
pub fn WorkflowStepConfig::new(
  retries_limit? : Int,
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
  raw_payload : @cf_sys.JsValue
  timestamp : String
  event_type : String
}

///|
/// Return the raw lossless `@cf_sys.JsValue` event payload.
pub fn WorkflowStepEvent::payload_js(
  self : WorkflowStepEvent,
) -> @cf_sys.JsValue {
  self.raw_payload
}

///|
/// Decode the event payload losslessly into a `StructuredValue`.
pub fn WorkflowStepEvent::payload_structured(
  self : WorkflowStepEvent,
) -> StructuredValue raise @runtime.HostError {
  StructuredValue::from_js_value(self.raw_payload)
}

///|
/// Decode `payload` into a typed value implementing `@json.FromJson`.
pub fn[T : @json.FromJson] WorkflowStepEvent::payload_as(
  self : WorkflowStepEvent,
) -> T raise @json.JsonDecodeError {
  @json.from_json(self.payload)
}
