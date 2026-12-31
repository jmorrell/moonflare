///|
test "bindings NonRetryableError public API" {
  let err : @bindings.NonRetryableError = @bindings.NonRetryableError::NonRetryableError(
    "stop retrying",
  )
  assert_eq(err.message(), "stop retrying")
  assert_eq(err.to_string(), "stop retrying")
  assert_eq("\{err}", "stop retrying")
}
