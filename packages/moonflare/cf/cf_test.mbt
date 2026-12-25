///|
test "cf re-export exposes CfError and helpers" {
  let err : @cf_sys.CfError = @cf_sys.CfError::CfError("reexport")
  assert_eq(err.message(), "reexport")
  assert_eq(err.to_string(), "reexport")
}

///|
extenum @cf.TypedBox += {
  CfTestTag(String)
}

///|
test "cf re-export exposes TypedBox and TypedKey" {
  let key : @cf.TypedKey[String] = @cf.TypedKey::new(
    name="tag",
    box=v => CfTestTag(v),
    unbox=b => {
      match b {
        CfTestTag(v) => Some(v)
        _ => None
      }
    },
  )
  assert_eq(key.name(), "tag")
}
