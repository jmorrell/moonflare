///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare
/// `WorkerEntrypoint` via `moonflare/vite`. Define the RPC methods as normal
/// `pub [async] fn MyService::<method>(...)` methods.
pub(open) trait WorkerEntrypoint {
  init(@runtime.ExecutionContext, @runtime.Env) -> Self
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
  {
    binding,
    env,
    export_ctx: None,
    export_name: None,
    props: None,
  }
}

///|
pub fn assets(
  env : @runtime.Env,
  binding~ : String = "ASSETS",
) -> ServiceFetcher {
  {
    binding,
    env,
    export_ctx: None,
    export_name: None,
    props: None,
  }
}

///|
pub(all) struct TailEvent {
  script_name : String?
  outcome : String
  event_timestamp : Int64
  logs : Array[Json]
  exceptions : Array[Json]
  raw : Json
}

///|
pub(all) struct EmailMessage {
  from : String
  to : String
  headers : Array[(String, String)]
  raw : Bytes
  raw_size : Int32
  priv mut reject_reason : String?
  priv mut forward_to : String?
}

///|
pub fn EmailMessage::set_reject(
  self : EmailMessage,
  reason : String,
) -> Unit {
  self.reject_reason = Some(reason)
}

///|
pub fn EmailMessage::forward(self : EmailMessage, rcpt_to : String) -> Unit {
  self.forward_to = Some(rcpt_to)
}
