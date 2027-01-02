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

///|
#derive(FromJson, Eq, Debug)
priv struct TestProps {
  tenant : String
  tier : Int
}

///|
fn raise_workers_cf_as_cf() -> Unit raise @workers.CfError {
  raise @workers.CfError::new("w-direct", retryable=true)
}

///|
fn raise_workers_cf_as_error() -> Unit raise Error {
  raise @workers.CfError::new("w-erased", retryable=true)
}

///|
test "workers ExecutionContext::props_as, CfError matching, RetryBackoff, SecureTransport, and FromEnv" {
  let ctx = @workers.ExecutionContext::new(
    1,
    props={ "tenant": "acme", "tier": 2 },
  )
  let props : TestProps = ctx.props_as()
  assert_eq(props, { tenant: "acme", tier: 2 })

  let m1 = try {
    raise_workers_cf_as_error()
    ""
  } catch {
    @workers.CfError::_ as err => "\{err.message()}:\{err.is_retryable()}"
    _ => "other"
  }
  assert_eq(m1, "w-erased:true")

  let m2 = try {
    raise_workers_cf_as_error()
    ""
  } catch {
    @workers.CfError::CfError(msg, retryable=true, ..) => msg
    _ => "other"
  }
  assert_eq(m2, "w-erased")

  let m3 = try {
    raise_workers_cf_as_cf()
    ""
  } catch {
    CfError(msg, retryable=true, ..) => msg
    _ => "other"
  }
  assert_eq(m3, "w-direct")

  let cfg = @workers.WorkflowStepConfig::new(
    retries_limit=3,
    retries_backoff=Exponential,
  )
  assert_eq(cfg.retries_backoff, Some(@workers.RetryBackoff::Exponential))
  assert_eq("\{@workers.RetryBackoff::Constant}", "constant")
  assert_eq("\{@workers.RetryBackoff::Linear}", "linear")
  assert_eq("\{@workers.RetryBackoff::Exponential}", "exponential")
  assert_eq("\{@workers.SecureTransport::Off}", "off")
  assert_eq("\{@workers.SecureTransport::On}", "on")
  assert_eq("\{@workers.SecureTransport::StartTls}", "starttls")

  let raw_env = @workers.Env::new()
  let same_env : @workers.Env = @workers.FromEnv::from_env(raw_env)
  assert_eq(same_env.var_opt("MISSING"), None)
}

///|
test "workers re-exports binary and 64-bit codecs from cf_sys" {
  let raw = b"\x00\xde\xad\xbe\xef"
  let hex = @workers.encode_hex(raw)
  assert_eq(hex, "00deadbeef")
  assert_eq(@workers.decode_hex(hex), Some(raw))

  let b64 = @workers.encode_base64(raw)
  assert_eq(@workers.decode_base64(b64), raw)

  let b64u = @workers.encode_base64url(raw)
  assert_eq(@workers.decode_base64url(b64u), raw)

  assert_eq(@workers.parse_int64("9223372036854775807"), Some(9223372036854775807L))
  assert_eq(@workers.parse_int64("bad"), None)

  let dec = @workers.Utf8StreamDecoder::new()
  assert_eq(dec.decode(b"hi") + dec.flush(), "hi")

  let safe : @workers.SafeInt64 = @json.from_json(("9223372036854775807" : Json))
  assert_eq(safe.0, 9223372036854775807L)
}
