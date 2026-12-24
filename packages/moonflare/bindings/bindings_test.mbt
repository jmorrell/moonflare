///|
test "bindings NonRetryableError public API" {
  let err : @bindings.NonRetryableError = @bindings.NonRetryableError::NonRetryableError(
    "stop retrying",
  )
  assert_eq(err.message(), "stop retrying")
  assert_eq(err.to_string(), "stop retrying")
  assert_eq("\{err}", "stop retrying")
}

///|
test "bindings DurableObjectResponse public API" {
  let http_res = @http.Response::text("ok", status=202)
  let do_res = @bindings.DurableObjectResponse::from_http(http_res)
  assert_eq(do_res.websocket() is None, true)
}
