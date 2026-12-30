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

///|
test "cf_sys HeadersInit option structs preserve duplicate header pairs" {
  let dup_headers : Array[(String, String)] = [
    ("set-cookie", "a=1; Path=/"),
    ("set-cookie", "b=2; Path=/"),
    ("x-multi", "one"),
    ("x-multi", "two"),
  ]
  let req_init = @cf_sys.RequestInit::new(
    method_="POST",
    headers=dup_headers,
  )
  assert_eq(req_init.headers, Some(dup_headers))

  let resp_init = @cf_sys.ResponseInit::new(
    status=200.0,
    headers=dup_headers,
  )
  assert_eq(resp_init.headers, Some(dup_headers))

  let img_opts = @cf_sys.ImageTransformationResponseOptions::new(
    headers=dup_headers,
  )
  assert_eq(img_opts.headers, Some(dup_headers))
  let img_json : Json = ToJson::to_json(img_opts)
  assert_eq(
    img_json.stringify(),
    "{\"headers\":[[\"set-cookie\",\"a=1; Path=/\"],[\"set-cookie\",\"b=2; Path=/\"],[\"x-multi\",\"one\"],[\"x-multi\",\"two\"]]}",
  )

  let k2 = @cf_sys.K2Record::new(content=b"\x01\x02", headers=dup_headers)
  assert_eq(k2.headers, Some(dup_headers))

  let aws_req = @cf_sys.AwsCredentialBindingRequest::new(
    method_="GET",
    protocol="https:",
    hostname="s3.us-east-1.amazonaws.com",
    path="/k",
    headers=dup_headers,
  )
  assert_eq(aws_req.headers, dup_headers)
}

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
