///|
test "cf re-export exposes CfError and helpers" {
  let err : @cf_sys.CfError = @cf_sys.CfError::CfError("reexport")
  assert_eq(err.message(), "reexport")
  assert_eq(err.to_string(), "reexport")
}
