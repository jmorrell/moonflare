///|
test "cf re-export exposes CfError and helpers" {
  let err : @cf.CfError = @cf.CfError::from_message("reexport")
  assert_eq(err.message(), "reexport")
  assert_eq(err.to_string(), "reexport")
  assert_eq(err.is_retryable(), false)
  assert_eq(err.is_overloaded(), false)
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

///|
test "cf re-export exposes SqlQuery <+ and ToSqlValue" {
  let q = @cf.SqlQuery::new()
  let ids : Array[Int] = [3, 4]
  let empty : Array[String] = []
  let none_v : Int? = None
  q <+ "SELECT * FROM t WHERE a = \{"x"} AND b = \{none_v} AND id IN (\{q => q.write_in(ids)}) AND tag NOT IN (\{q => q.write_in(empty)})"
  assert_eq(
    q.sql(),
    "SELECT * FROM t WHERE a = ? AND b = ? AND id IN (?, ?) AND tag NOT IN (SELECT NULL WHERE 0)",
  )
  assert_eq(q.params(), [
    @cf.SqlValue::Text("x"),
    @cf.SqlValue::Null,
    @cf.SqlValue::Int(3L),
    @cf.SqlValue::Int(4L),
  ])
}
