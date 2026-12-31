///|
test "cf_sys CfError public API (message, metadata, Show, Debug)" {
  let err : @cf_sys.CfError = @cf_sys.CfError::from_message("boom")
  assert_eq(err.message(), "boom")
  assert_eq(err.to_string(), "boom")
  assert_eq(err.name(), None)
  assert_eq(err.stack(), None)
  assert_eq(err.is_retryable(), false)
  assert_eq(err.is_overloaded(), false)
  assert_eq(err.cause(), None)
  assert_true(err.raw() is None)
  let shown = "\{err}"
  assert_eq(shown, "boom")
  let rich = @cf_sys.CfError::new(
    "do reset",
    name="Error",
    stack="Error: do reset\n    at do.js:1:1",
    retryable=true,
    overloaded=false,
    cause="code update",
  )
  assert_eq(rich.message(), "do reset")
  assert_eq(rich.name(), Some("Error"))
  assert_eq(rich.stack(), Some("Error: do reset\n    at do.js:1:1"))
  assert_eq(rich.is_retryable(), true)
  assert_eq(rich.is_overloaded(), false)
  assert_eq(rich.cause(), Some("code update"))
  let matched = match rich {
    @cf_sys.CfError(msg, retryable=true, ..) => msg
    _ => ""
  }
  assert_eq(matched, "do reset")
}

///|
test "cf_sys JSON conversion helpers" {
  let obj : Json = { "ok": true, "count": 3 }
  assert_eq(obj.stringify(), "{\"ok\":true,\"count\":3}")
}

///|
// NOTE (Stage-1 zero-config prototype): HeadersInit option-struct test removed
// because `optionStructOverrides` (`headers_init`) are not present in the
// allowlist-only manifest.

///|
test "cf_sys SqlValue enum variants, constructors, helpers, and JSON codecs" {
  let values : Array[@cf_sys.SqlValue] = [
    @cf_sys.SqlValue::Null,
    @cf_sys.SqlValue::from_int(7),
    @cf_sys.SqlValue::Int(1700000000000L),
    @cf_sys.SqlValue::Real(3.5),
    @cf_sys.SqlValue::Text("hello"),
    @cf_sys.SqlValue::Blob(b"\x00\x01\xff"),
    @cf_sys.SqlValue::from_bool(true),
    @cf_sys.SqlValue::from_bool(false),
  ]
  assert_eq(values.length(), 8)
  assert_eq(values[0], @cf_sys.SqlValue::Null)
  assert_eq(values[1], @cf_sys.SqlValue::Int(7L))
  assert_eq(values[5], @cf_sys.SqlValue::Blob(b"\x00\x01\xff"))
  assert_eq(values[6], @cf_sys.SqlValue::Int(1L))
  assert_eq(values[7], @cf_sys.SqlValue::Int(0L))
  assert_true(values[1] != @cf_sys.SqlValue::from_int(8))
  assert_eq(values[0].is_null(), true)
  assert_eq(values[1].as_int(), Some(7L))
  assert_eq(values[3].as_real(), Some(3.5))
  assert_eq(values[4].as_text(), Some("hello"))
  assert_eq(values[5].as_blob(), Some(b"\x00\x01\xff"))
  assert_eq(
    values[5].to_json(),
    Json::array([Json::number(0.0), Json::number(1.0), Json::number(255.0)]),
  )
  assert_eq(
    @cf_sys.SqlValue::from_json(
      Json::number(9223372036854775807.0, repr="9223372036854775807"),
    ),
    @cf_sys.SqlValue::Int(9223372036854775807L),
  )
  assert_eq(
    @cf_sys.SqlValue::from_json(
      Json::number(-9223372036854775808.0, repr="-9223372036854775808"),
    ),
    @cf_sys.SqlValue::Int(-9223372036854775808L),
  )
}
