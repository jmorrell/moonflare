///|
test "cf_sys CfError public API (message, Show, Debug)" {
  let err : @cf_sys.CfError = @cf_sys.CfError::CfError("boom")
  assert_eq(err.message(), "boom")
  assert_eq(err.to_string(), "boom")
  let shown = "\{err}"
  assert_eq(shown, "boom")
}

///|
test "cf_sys JSON conversion helpers" {
  let obj : Json = { "ok": true, "count": 3 }
  assert_eq(obj.stringify(), "{\"ok\":true,\"count\":3}")
}
