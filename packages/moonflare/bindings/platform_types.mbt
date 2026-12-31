///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare
/// `WorkerEntrypoint` via `moonflare/vite`. Define the RPC methods as normal
/// `pub [async] fn MyService::<method>(...)` methods.
pub(open) trait WorkerEntrypoint {
  fn init(@runtime.ExecutionContext, @runtime.Env) -> Self
}

///|
pub struct ServiceFetcher {
  binding : String
  priv env : @runtime.Env
  priv export_ctx : @runtime.ExecutionContext?
  priv export_name : String?
  priv props : Json?
}

///|
pub fn service(env : @runtime.Env, binding : String) -> ServiceFetcher {
  { binding, env, export_ctx: None, export_name: None, props: None, }
}

///|
pub fn assets(
  env : @runtime.Env,
  binding~ : String = "ASSETS",
) -> ServiceFetcher {
  { binding, env, export_ctx: None, export_name: None, props: None, }
}

///|
pub(all) struct TailEvent {
  script_name : String?
  outcome : String
  event_timestamp : Int64
  logs : Array[@cf_sys.TraceLog]
  exceptions : Array[@cf_sys.TraceException]
  raw : @cf_sys.JsValue
}

///|
/// Decode `raw` into the full generated `@cf_sys.TraceItem` struct.
pub fn TailEvent::as_trace_item(
  self : TailEvent,
) -> @cf_sys.TraceItem raise @cf_sys.CfError {
  @cf_sys.TraceItem::from_js_value(self.raw)
}

///|
/// Incoming Email Routing message backed by `@cf_sys.ForwardableEmailMessage`.
pub(all) struct EmailMessage {
  from : String
  to : String
  headers : Array[(String, String)]
  raw : Bytes
  raw_size : Int32
  priv raw_message : @cf_sys.ForwardableEmailMessage?
  priv mut reject_reason : String?
  priv mut forward_to : String?
}

///|
/// Access the underlying `@cf_sys.ForwardableEmailMessage`, when delivered by
/// Cloudflare Email Routing (enabling `.reply(...)`, `.can_be_forwarded()`, etc.).
pub fn EmailMessage::as_cf(
  self : EmailMessage,
) -> @cf_sys.ForwardableEmailMessage? {
  self.raw_message
}

///|
pub fn EmailMessage::set_reject(self : EmailMessage, reason : String) -> Unit {
  self.reject_reason = Some(reason)
}

///|
pub fn EmailMessage::forward(self : EmailMessage, rcpt_to : String) -> Unit {
  self.forward_to = Some(rcpt_to)
}
