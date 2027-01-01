///|
test "workers CfError and NonRetryableError public API" {
  let err : @workers.CfError = @workers.CfError::from_message("host fail")
  assert_eq(err.message(), "host fail")
  assert_eq(err.to_string(), "host fail")
  assert_eq("\{err}", "host fail")
  assert_eq(err.is_retryable(), false)
  assert_eq(err.is_overloaded(), false)

  let nr : @workers.NonRetryableError = @workers.NonRetryableError::NonRetryableError(
    "stop retrying",
  )
  assert_eq(nr.message(), "stop retrying")
  assert_eq(nr.to_string(), "stop retrying")
  assert_eq("\{nr}", "stop retrying")
}

///|
test "workers codecs, JSON, ExecutionContext, and StructuredValue public API" {
  let raw = "hello moonflare"
  let encoded = @workers.encode_utf8(raw)
  assert_eq(@workers.decode_utf8_lossy(encoded), raw)
  assert_eq(@workers.parse_int("42"), Some(42))
  assert_eq(@workers.parse_int("nope"), None)
  let parsed = @workers.parse_json("{\"k\":\"v\"}")
  assert_eq(@workers.stringify_json(parsed), "{\"k\":\"v\"}")
  let ctx = @workers.ExecutionContext::new(7, props={ "tenant": "acme" })
  assert_eq(@workers.stringify_json(ctx.props()), "{\"tenant\":\"acme\"}")

  let sv : @workers.StructuredValue = @workers.StructuredValue::from_json({
    "ok": true,
  })
  assert_eq(
    sv,
    @workers.StructuredValue::Object({
      "ok": @workers.StructuredValue::Bool(true),
    }),
  )
}
