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
/// Incoming Email Routing message backed directly by
/// `@cf_sys.ForwardableEmailMessage`.
///
/// Envelope metadata (`from`, `to`, `headers`, `raw_size`) is available
/// synchronously without reading the MIME body stream. Call `raw_stream()` or
/// `raw_bytes()` only when the handler actually needs the message body.
pub struct EmailMessage {
  from : String
  to : String
  headers : Array[(String, String)]
  raw_size : Int32
  priv raw_message : @cf_sys.ForwardableEmailMessage?
  priv fallback_raw : Bytes?
  priv mut cached_raw_bytes : Bytes?
}

///|
/// Access the underlying `@cf_sys.ForwardableEmailMessage`, when delivered by
/// Cloudflare Email Routing (enabling `.can_be_forwarded()`, etc.).
pub fn EmailMessage::as_cf(
  self : EmailMessage,
) -> @cf_sys.ForwardableEmailMessage? {
  self.raw_message
}

///|
/// Look up the first header value matching `name` (case-insensitive).
pub fn EmailMessage::header(self : EmailMessage, name : String) -> String? {
  for pair in self.headers {
    if pair.0.equal_ignore_ascii_case(name) {
      return Some(pair.1)
    }
  }
  None
}
