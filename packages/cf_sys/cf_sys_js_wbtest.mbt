///|
extern "js" fn test_make_float32_array() -> JsValue =
  #| () => new Float32Array([1.5, 2.5, -3.0])

///|
extern "js" fn test_make_float64_array() -> JsValue =
  #| () => new Float64Array([0.125, 42.75])

///|
extern "js" fn test_make_number_array() -> JsValue =
  #| () => [10, 20.5, 30]

///|
extern "js" fn test_make_bigint(s : String) -> JsValue =
  #| (s) => BigInt(s)

///|
extern "js" fn test_js_typeof(v : JsValue) -> String =
  #| (v) => typeof v

///|
extern "js" fn test_make_d1_result() -> JsValue =
  #| () => ({
  #|   success: true,
  #|   meta: {
  #|     duration: 1.25,
  #|     size_after: 4096,
  #|     rows_read: 2,
  #|     rows_written: 1,
  #|     last_row_id: 7,
  #|     changed_db: true,
  #|     changes: 1,
  #|     served_by_region: "WNAM",
  #|   },
  #|   results: [
  #|     { id: 1, note: "alpha", rawDate: new Date("2025-01-02T03:04:05.000Z") },
  #|     { id: 2, note: "beta" },
  #|   ],
  #| })

///|
extern "js" fn test_make_r2_objects() -> JsValue =
  #| () => ({
  #|   objects: [
  #|     { key: "hello.txt", size: 5, uploaded: new Date("2025-06-01T00:00:00.000Z") },
  #|   ],
  #|   delimitedPrefixes: ["dir/"],
  #|   truncated: true,
  #|   cursor: "abc123",
  #| })

///|
test "JsDate roundtrip and type guard" {
  let d = JsDate::from_epoch_ms(1735787045000.0)
  assert_eq(d.epoch_ms(), 1735787045000.0)
  assert_eq(d.to_iso_string(), "2025-01-02T03:04:05.000Z")
  let back = JsDate::from_js_value(d.as_js_value())
  assert_eq(back.to_iso_string(), "2025-01-02T03:04:05.000Z")
  let not_date : Result[JsDate, CfError] = try Ok(
      JsDate::from_js_value(js_from_string("2025-01-02")),
    ) catch {
    e => Err(e)
  }
  assert_true(not_date is Err(_))
}

///|
test "js_to_double_array handles Float32Array, Float64Array, and Array" {
  assert_eq(js_to_double_array(test_make_float32_array()), [1.5, 2.5, -3.0])
  assert_eq(js_to_double_array(test_make_float64_array()), [0.125, 42.75])
  assert_eq(js_to_double_array(test_make_number_array()), [10.0, 20.5, 30.0])
  let bad : Result[Array[Double], CfError] = try Ok(
      js_to_double_array(js_from_string("not an array")),
    ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(_))
}

///|
test "Int64 JS conversion handles safe numbers, bigint, and rejects invalid" {
  let safe_js = js_from_int64(42L)
  assert_eq(test_js_typeof(safe_js), "number")
  assert_eq(js_to_int64(safe_js), 42L)
  let max_js = js_from_int64(9223372036854775807L)
  assert_eq(test_js_typeof(max_js), "bigint")
  assert_eq(js_to_int64(max_js), 9223372036854775807L)
  let min_js = js_from_int64(-9223372036854775808L)
  assert_eq(test_js_typeof(min_js), "bigint")
  assert_eq(js_to_int64(min_js), -9223372036854775808L)
  assert_eq(js_to_int64(test_make_bigint("1234567890123456789")), 1234567890123456789L)
  let bad_float : Result[Int64, CfError] = try Ok(
      js_to_int64(js_from_double(1.5)),
    ) catch {
    e => Err(e)
  }
  assert_true(bad_float is Err(_))
  let bad_overflow : Result[Int64, CfError] = try Ok(
      js_to_int64(test_make_bigint("9223372036854775808")),
    ) catch {
    e => Err(e)
  }
  assert_true(bad_overflow is Err(_))
}

///|
test "dataStruct from_js_value decodes D1Result, VectorizeVector, and R2Objects directly" {
  let d1 = D1Result::from_js_value(test_make_d1_result())
  assert_eq(d1.success, true)
  assert_eq(d1.meta.rows_read, 2.0)
  assert_eq(d1.meta.served_by_region, Some("WNAM"))
  assert_eq(d1.results.length(), 2)
  assert_eq(js_as_string(js_object_get(d1.results[0], "note")), "alpha")
  let row_date = JsDate::from_js_value(js_object_get(d1.results[0], "rawDate"))
  assert_eq(row_date.to_iso_string(), "2025-01-02T03:04:05.000Z")

  let vec_obj = js_object_new()
  js_object_set(vec_obj, "id", js_from_string("v1"))
  js_object_set(vec_obj, "values", test_make_float32_array())
  let vec = VectorizeVector::from_js_value(vec_obj)
  assert_eq(vec.id, "v1")
  assert_eq(vec.values, [1.5, 2.5, -3.0])
  let vec_back = VectorizeVector::from_js_value(vec.to_js_value())
  assert_eq(vec_back.values, [1.5, 2.5, -3.0])

  let r2 = R2Objects::from_js_value(test_make_r2_objects())
  assert_eq(r2.truncated, true)
  assert_eq(r2.cursor, Some("abc123"))
  assert_eq(r2.delimited_prefixes, ["dir/"])
  assert_eq(r2.objects.length(), 1)
  assert_eq(r2.objects[0].key(), "hello.txt")
  assert_eq(r2.objects[0].uploaded().to_iso_string(), "2025-06-01T00:00:00.000Z")
}

///|
test "generated constructors and static methods work on global Web APIs" {
  let headers = Headers::new_raw()
  headers.append("x-test", "1")
  assert_eq(headers.get("x-test"), Some("1"))

  let fd = FormData::new()
  assert_true(!js_is_nullish(fd.as_js_value()))

  let resp = Response::static_json_raw(js_from_string("ok"))
  assert_eq(resp.status(), 200.0)
  let redir = Response::redirect("https://example.com/", status=302.0)
  assert_eq(redir.status(), 302.0)
  let err_resp = Response::error()
  assert_eq(js_as_string(err_resp.type_()), "error")

  let aborted = AbortSignal::abort_raw(reason=js_from_string("stop"))
  assert_eq(aborted.aborted(), true)
}
