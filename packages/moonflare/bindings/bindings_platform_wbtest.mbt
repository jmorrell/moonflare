///|
pub struct PlatformTraitProbeEntrypoint {}

///|
pub impl WorkerEntrypoint for PlatformTraitProbeEntrypoint with fn init(
  _ctx,
  _env,
) {
  PlatformTraitProbeEntrypoint::{ }
}

///|
test "platform binding constructors" {
  let env = @runtime.Env::new()
  assert_eq(service(env, "SVC").binding, "SVC")
  assert_eq(assets(env).binding, "ASSETS")
  assert_eq(assets(env, binding="STATIC").binding, "STATIC")
}

///|
test "email message mutation helpers" {
  let msg : EmailMessage = {
    from: "sender@example.com",
    to: "recipient@example.com",
    headers: [("subject", "hello")],
    raw: b"raw",
    raw_size: 3,
    raw_message: None,
    reject_reason: None,
    forward_to: None,
  }
  assert_eq(msg.from, "sender@example.com")
  assert_eq(msg.headers.length(), 1)
  assert_eq(msg.raw_size, 3)
  msg.set_reject("blocked")
  assert_eq(msg.reject_reason, Some("blocked"))
  msg.forward("other@example.com")
  assert_eq(msg.forward_to, Some("other@example.com"))
}

///|
test "typed helpers body_as" {
  let msg : QueueMessage = {
    id: "m1",
    timestamp_ms: 0L,
    attempts: 1,
    body: { "event": "created" },
    body_bytes: None,
    raw_body: @cf_sys.js_null(),
  }
  let body : Json = msg.body_as() catch { _ => Json::null() }
  assert_eq(body.stringify(), "{\"event\":\"created\"}")
}
