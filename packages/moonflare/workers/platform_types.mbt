///|
/// Implement this marker trait on a `pub struct` (`pub impl @workers.WorkerEntrypoint for MyService`)
/// to export it as a Cloudflare `WorkerEntrypoint` via `moonflare/vite`.
/// Define an inherent constructor `pub [async] fn MyService::init(ctx : @workers.ExecutionContext, env : AppEnv) -> MyService`
/// (accepting `AppEnv`, `@workers.Env`, or any `@workers.FromEnv`), plus any
/// `fetch` and Workers RPC methods as normal `pub [async] fn MyService::<method>(...)`.
pub(open) trait WorkerEntrypoint {}

///|
pub struct ServiceFetcher {
  binding : String
  priv env : Env
  priv export_ctx : @cf_sys.JsValue?
  priv export_name : String?
  priv props : Json?
  priv raw_fetcher : @cf_sys.JsValue?
}

///|
pub fn service(env : Env, binding : String) -> ServiceFetcher {
  {
    binding,
    env,
    export_ctx: None,
    export_name: None,
    props: None,
    raw_fetcher: None,
  }
}

///|
pub fn assets(env : Env, binding~ : String = "ASSETS") -> ServiceFetcher {
  {
    binding,
    env,
    export_ctx: None,
    export_name: None,
    props: None,
    raw_fetcher: None,
  }
}

///|
pub(all) struct TailEvent {
  script_name : String?
  script_version : @cf_sys.ScriptVersion?
  entrypoint : String?
  outcome : String
  event_timestamp : Int64?
  cpu_time : Int32?
  wall_time : Int32?
  truncated : Bool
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
/// Construct an `EmailMessage` from raw MIME bytes (useful in unit tests and
/// synthetic Email Routing dispatch).
pub fn EmailMessage::from_raw(
  from~ : String,
  to~ : String,
  raw~ : Bytes,
  headers~ : Array[(String, String)] = [],
) -> EmailMessage {
  {
    from,
    to,
    headers,
    raw_size: raw.length(),
    raw_message: None,
    fallback_raw: Some(raw),
    cached_raw_bytes: None,
  }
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
