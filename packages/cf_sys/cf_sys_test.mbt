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
test "cf_sys D1BindValue enum variants support Eq and Debug" {
  let values : Array[@cf_sys.D1BindValue] = [
    @cf_sys.D1BindValue::Null,
    @cf_sys.D1BindValue::Int(7),
    @cf_sys.D1BindValue::Int64(1700000000000L),
    @cf_sys.D1BindValue::Double(3.5),
    @cf_sys.D1BindValue::Text("hello"),
    @cf_sys.D1BindValue::Blob(b"\x00\x01\xff"),
    @cf_sys.D1BindValue::Bool(true),
  ]
  assert_eq(values.length(), 7)
  assert_eq(values[0], @cf_sys.D1BindValue::Null)
  assert_eq(values[5], @cf_sys.D1BindValue::Blob(b"\x00\x01\xff"))
  assert_true(values[1] != @cf_sys.D1BindValue::Int(8))
}
