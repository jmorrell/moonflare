///|
test "cf re-export exposes CfError and helpers" {
  let err : @cf.CfError = @cf.CfError::from_message("reexport")
  assert_eq(err.message(), "reexport")
  assert_eq(err.to_string(), "reexport")
  assert_eq(err.is_retryable(), false)
  assert_eq(err.is_overloaded(), false)
}

///|
fn raise_cf_as_cf() -> Unit raise @cf.CfError {
  raise @cf.CfError::new("cf-direct", retryable=true)
}

///|
fn raise_cf_as_error() -> Unit raise Error {
  raise @cf.CfError::new("cf-erased", retryable=true)
}

///|
test "cf re-export CfError matching works via T::_ as err, T::CfError, and bare CfError" {
  let m1 = try {
    raise_cf_as_error()
    ""
  } catch {
    @cf.CfError::_ as err => "\{err.message()}:\{err.is_retryable()}"
    _ => "other"
  }
  assert_eq(m1, "cf-erased:true")

  let m2 = try {
    raise_cf_as_error()
    ""
  } catch {
    @cf.CfError::CfError(msg, retryable=true, ..) => msg
    _ => "other"
  }
  assert_eq(m2, "cf-erased")

  let m3 = try {
    raise_cf_as_cf()
    ""
  } catch {
    CfError(msg, retryable=true, ..) => msg
    _ => "other"
  }
  assert_eq(m3, "cf-direct")
}

///|
test "cf VectorizeReturnMetadata bare-enum shorthand does not shadow Option::None" {
  let opt : Int32? = None
  assert_true(opt is None)
  let opts_all = @cf.VectorizeQueryOptions::new(top_k=5, return_metadata=All)
  let opts_idx = @cf.VectorizeQueryOptions::new(return_metadata=Indexed)
  let opts_none = @cf.VectorizeQueryOptions::new(return_metadata=None)
  assert_eq(opts_all.top_k, Some(5))
  assert_eq(opts_all.return_metadata, Some(@cf.VectorizeReturnMetadata::All))
  assert_eq(
    opts_idx.return_metadata,
    Some(@cf.VectorizeReturnMetadata::Indexed),
  )
  assert_eq(opts_none.return_metadata, Some(@cf.VectorizeReturnMetadata::None))
}

///|
test "cf re-export exposes StructuredValue" {
  let sv : @cf.StructuredValue = @cf.StructuredValue::from_json({ "tag": "ok" })
  assert_eq(
    sv,
    @cf.StructuredValue::Object({ "tag": @cf.StructuredValue::String("ok") }),
  )
}

///|
test "cf re-export exposes SqlQuery <+ and ToSqlValue" {
  let q = @cf.SqlQuery::new()
  let ids : Array[Int32] = [3, 4]
  let empty : Array[String] = []
  let none_v : Int32? = None
  q <+
    "SELECT * FROM t WHERE a = \{"x"} AND b = \{none_v} AND id IN (\{q => q.write_in(ids)}) AND tag NOT IN (\{q => q.write_in(empty)})"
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
