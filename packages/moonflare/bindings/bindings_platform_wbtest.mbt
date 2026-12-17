///|
pub struct PlatformTraitProbeEntrypoint {}

///|
pub impl WorkerEntrypoint for PlatformTraitProbeEntrypoint with init(_ctx, _env) {
  PlatformTraitProbeEntrypoint::{ }
}

///|
test "platform binding constructors" {
  let env = @runtime.Env::new()
  assert_eq(service(env, "SVC").binding, "SVC")
  assert_eq(assets(env).binding, "ASSETS")
  assert_eq(assets(env, binding="STATIC").binding, "STATIC")
  assert_eq(ai(env).binding, "AI")
  assert_eq(ai(env, binding="MODEL").binding, "MODEL")
  assert_eq(vectorize(env, "VEC").binding, "VEC")
  assert_eq(hyperdrive(env, "HYPER").binding, "HYPER")
  assert_eq(analytics_engine(env, "ANALYTICS").binding, "ANALYTICS")
  assert_eq(rate_limiter(env, "RATE").binding, "RATE")
  let cache = cache_default()
  assert_eq(cache.name, None)
}

///|
test "email message mutation helpers" {
  let msg : EmailMessage = {
    from: "sender@example.com",
    to: "recipient@example.com",
    headers: [("subject", "hello")],
    raw: b"raw",
    raw_size: 3,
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
test "vectorize model json helpers" {
  let vector : VectorizeVector = {
    id: "v1",
    values: [0.5, 1.5],
    namespace_: Some("ns"),
    metadata: Some(Json::string("meta")),
  }
  let encoded = vectorize_vector_to_json(vector)
  let decoded = vectorize_vector_from_json(encoded)
  assert_eq(decoded.id, "v1")
  assert_eq(decoded.values.length(), 2)
  assert_eq(decoded.values[0], 0.5)
  assert_eq(decoded.namespace_, Some("ns"))
  assert_eq(
    match decoded.metadata {
      Some(j) => j.stringify()
      None => ""
    },
    "\"meta\"",
  )
  let match_json = Json::object(
    Map([("id", Json::string("v1")), ("score", Json::number(0.75))]),
  )
  let parsed_match = vectorize_match_from_json(match_json)
  assert_eq(parsed_match.id, "v1")
  assert_eq(parsed_match.score, 0.75)
  assert_eq(parsed_match.values, None)
}

///|
test "typed helpers rows_as and body_as" {
  let res : D1Result = {
    results: [Json::object(Map([("id", Json::number(1.0))]))],
    success: true,
    meta: { changes: 1, last_row_id: 1L, duration: 0.1 },
  }
  let rows : Array[Json] = res.rows_as() catch { _ => [] }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].stringify(), "{\"id\":1}")
  let msg : QueueMessage = {
    id: "m1",
    timestamp_ms: 0L,
    attempts: 1,
    body: Json::object(Map([("event", Json::string("created"))])),
  }
  let body : Json = msg.body_as() catch { _ => Json::null() }
  assert_eq(body.stringify(), "{\"event\":\"created\"}")
}
