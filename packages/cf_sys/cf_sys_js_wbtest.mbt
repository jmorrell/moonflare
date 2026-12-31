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
  let headers = Headers::new()
  headers.append("x-test", "1")
  assert_eq(headers.get("x-test"), Some("1"))

  let fd = FormData::new()
  assert_true(!js_is_nullish(fd.as_js_value()))

  let resp = Response::static_json(js_from_string("ok"))
  assert_eq(resp.status(), 200.0)
  let redir = Response::redirect("https://example.com/", status=302.0)
  assert_eq(redir.status(), 302.0)
  let err_resp = Response::error()
  assert_eq(err_resp.type_(), "error")

  let aborted = AbortSignal::abort(reason=js_from_string("stop"))
  assert_eq(aborted.aborted(), true)

  let url = URL::new(js_from_string("https://example.com/path?a=1&b=2&a=3#top"))
  assert_eq(url.pathname(), "/path")
  let sp = url.search_params()
  assert_eq(sp.get("a"), Some("1"))
  assert_eq(sp.get_all("a"), ["1", "3"])
  assert_eq(sp.size(), 3.0)
}

///|
extern "js" fn test_make_trace_item() -> JsValue =
  #| () => ({
  #|   event: { request: { method: "GET", url: "https://example.com/", headers: { "x-id": "1" } }, response: { status: 200 } },
  #|   eventTimestamp: 1700000000000,
  #|   logs: [{ timestamp: 1700000000001, level: "info", message: ["hello"] }],
  #|   exceptions: [{ timestamp: 1700000000002, name: "Error", message: "boom", stack: "Error: boom" }],
  #|   diagnosticsChannelEvents: [],
  #|   scriptName: "demo-worker",
  #|   outcome: "ok",
  #|   executionModel: "stateless",
  #|   truncated: false,
  #|   cpuTime: 1.5,
  #|   wallTime: 3.2,
  #| })

///|
extern "js" fn test_make_incoming_cf() -> JsValue =
  #| () => ({
  #|   colo: "YVR",
  #|   country: "CA",
  #|   continent: "NA",
  #|   city: "Squamish",
  #|   asn: 852,
  #|   asOrganization: "TELUS",
  #|   isEUCountry: false,
  #|   httpProtocol: "HTTP/2",
  #|   requestPriority: "",
  #|   edgeRequestKeepAliveStatus: 1,
  #|   tlsVersion: "TLSv1.3",
  #|   tlsCipher: "AEAD-AES256-GCM-SHA384",
  #|   botManagement: { score: 99 },
  #|   clientTrustScore: 99,
  #|   tlsClientAuth: { certPresented: "0" },
  #| })

///|
extern "js" fn test_install_mock_cf_email() -> Unit =
  #| () => {
  #|   globalThis.__mf_cf_email = {
  #|     EmailMessage: class EmailMessage {
  #|       constructor(from, to, raw) {
  #|         this.from = from;
  #|         this.to = to;
  #|         this.raw = raw;
  #|       }
  #|     },
  #|   };
  #| }

///|
test "TraceItem, IncomingRequestCfProperties, RequestInitCfProperties, and EmailMessage::new" {
  let item = TraceItem::from_js_value(test_make_trace_item())
  assert_eq(item.script_name, Some("demo-worker"))
  assert_eq(item.outcome, "ok")
  assert_eq(item.logs.length(), 1)
  assert_eq(item.logs[0].level, "info")
  assert_eq(item.exceptions.length(), 1)
  assert_eq(item.exceptions[0].name, "Error")
  assert_eq(item.exceptions[0].message, "boom")
  let fetch_info = TraceItemFetchEventInfo::from_js_value(item.event)
  assert_eq(fetch_info.request.method_, "GET")
  assert_eq(fetch_info.response.map(fn(r) { r.status }), Some(200.0))

  let cf = IncomingRequestCfProperties::from_js_value(test_make_incoming_cf())
  assert_eq(cf.colo, "YVR")
  assert_eq(cf.country, Some("CA"))
  assert_eq(cf.continent, Some(ContinentCode::NA))
  assert_eq(cf.edge_request_keep_alive_status, IncomingRequestCfPropertiesEdgeRequestKeepAliveStatus::N1)

  let cf_init = RequestInitCfProperties::new(
    cache_everything=true,
    cache_ttl=60.0,
    polish=RequestInitCfPropertiesPolish::Lossless,
  ).to_js_value()
  assert_eq(js_as_bool(js_object_get(cf_init, "cacheEverything")), true)
  assert_eq(js_as_double(js_object_get(cf_init, "cacheTtl")), 60.0)
  assert_eq(js_as_string(js_object_get(cf_init, "polish")), "lossless")

  test_install_mock_cf_email()
  let msg = EmailMessage::new("a@example.com", "b@example.com", "Subject: Hi\r\n\r\nHello")
  assert_eq(msg.from(), "a@example.com")
  assert_eq(msg.to(), "b@example.com")
}
