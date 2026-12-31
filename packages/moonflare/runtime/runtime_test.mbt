///|
test "runtime CfError public API" {
  let err : @runtime.CfError = @runtime.CfError::from_message("host fail")
  assert_eq(err.message(), "host fail")
  assert_eq(err.to_string(), "host fail")
  assert_eq("\{err}", "host fail")
  assert_eq(err.is_retryable(), false)
  assert_eq(err.is_overloaded(), false)
}

///|
test "runtime codecs, JSON, and ExecutionContext public API" {
  let raw = "hello moonflare"
  let encoded = @runtime.encode_utf8(raw)
  assert_eq(@runtime.decode_utf8_lossy(encoded), raw)
  assert_eq(@runtime.parse_int("42"), Some(42))
  assert_eq(@runtime.parse_int("nope"), None)
  let parsed = @runtime.parse_json("{\"k\":\"v\"}")
  assert_eq(@runtime.stringify_json(parsed), "{\"k\":\"v\"}")
  let ctx = @runtime.ExecutionContext::new(7, props={ "tenant": "acme" })
  assert_eq(@runtime.stringify_json(ctx.props()), "{\"tenant\":\"acme\"}")
}
