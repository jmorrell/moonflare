///|
test "testing black-box: TestEnv vars, fetch mock, DO storage, SQL, and dispatch_request" {
  let env = @testing.TestEnv::new()
    .with_var("GREETING", "hi")
    .with_do_storage("room-1")
    .with_sql_rows("SELECT count", [{ "total": 3 }])
    .with_fetch_mock(fn(url, http_method, _headers, body) {
      if http_method == "POST" && url.contains("/echo") {
        (200, [("content-type", "text/plain")], body)
      } else {
        (404, [], b"")
      }
    })
  env.do_storage_put("room-1", "seed", Json::string("init"))
  let resp = env.dispatch_request(
    async fn(req, raw_env, _ctx) {
      let greeting = raw_env.var_opt("GREETING").unwrap_or("none")
      let do_ctx = env.do_context(raw_env, "room-1")
      let seeded = do_ctx.storage.get("seed").unwrap_or(Json::null())
      do_ctx.storage.put("seen", Json::string(greeting))
      let sql_res = do_ctx.storage.sql.exec("SELECT count")
      let sql_raw = do_ctx.storage.sql.exec_raw("SELECT count", params=[
        @workers.SqlValue::Int(1L),
        @workers.SqlValue::Blob(b"\xde\xbe\xef\xff"),
      ])
      assert_eq(sql_raw.one(), Some([@workers.SqlValue::Int(3L)]))
      let upstream = @http.fetch(
        "https://api.example.com/echo",
        http_method=Post,
        body=req.bytes(),
      )
      @http.Response::json(
        {
          "greeting": greeting,
          "seeded": seeded,
          "rows": sql_res.rows.length(),
          "raw_first": sql_raw.rows_json()[0],
          "echo": upstream.read_text(),
        },
        status=201,
      )
    },
    @testing.test_json_request("https://worker.example.com/test", { "ok": true }),
  )
  assert_eq(resp.status, 201)
  assert_eq(env.do_storage_get("room-1", "seen"), Some(Json::string("hi")))
  let parsed = @workers.parse_json(resp.body_text())
  match parsed {
    Object(obj) => {
      assert_eq(obj.get("greeting"), Some(Json::string("hi")))
      assert_eq(obj.get("seeded"), Some(Json::string("init")))
      assert_eq(obj.get("rows"), Some(Json::number(1.0)))
      assert_eq(obj.get("raw_first"), Some(Json::array([Json::number(3.0)])))
      assert_eq(obj.get("echo"), Some(Json::string("{\"ok\":true}")))
    }
    _ => fail("expected JSON object response")
  }
}

///|
test "testing black-box: test_request, DO storage helpers, and alarms" {
  let req = @testing.test_request(
    "https://example.com/items?limit=5",
    http_method=Put,
    headers=[("x-token", "abc")],
    body=@workers.encode_utf8("payload"),
  )
  assert_eq(req.http_method, @http.Method::Put)
  assert_eq(req.header("X-Token"), Some("abc"))
  assert_eq(req.query("limit"), Some("5"))

  let env = @testing.TestEnv::new().with_do_storage("do-a")
  env.do_storage_put("do-a", "k2", Json::number(2.0))
  env.do_storage_put("do-a", "k1", Json::number(1.0))
  env.do_storage_put("do-a", "k3", Json::number(3.0))
  env.do_storage_put("do-a", "k4", Json::number(4.0))
  assert_eq(env.do_storage_list("do-a").length(), 4)
  assert_eq(env.do_storage_delete("do-a", "k1"), true)
  assert_eq(env.do_storage_get("do-a", "k1"), None)
  env.run(async fn(raw_env, _ctx) {
    let do_ctx = env.do_context(raw_env, "do-a")
    assert_eq(do_ctx.storage.delete_many(["k3", "missing"]), 1)
    assert_eq(do_ctx.storage.kv.delete_many(["k4", "missing"]), 1)
  })
  assert_eq(env.do_storage_list("do-a").length(), 1)
  env.do_alarm_set("do-a", 5000L)
  assert_eq(env.do_alarm_get("do-a"), Some(5000L))
  env.do_alarm_delete("do-a")
  assert_eq(env.do_alarm_get("do-a"), None)
  env.do_storage_delete_all("do-a")
  assert_eq(env.do_storage_list("do-a").length(), 0)
}

///|
test "testing black-box: TestEnv exec_raw forwards SqlValue params and decodes rows across targets" {
  let seen_params : Ref[Array[Json]] = { val: [], }
  let env = @testing.TestEnv::new()
    .with_do_storage("sql-do")
    .with_sql_handler(fn(_query, params) {
      seen_params.val = params
      [
        Json::array([
          Json::string("Ann"),
          Json::string("Waltz House"),
          Json::null(),
          Json::number(42.0),
          Json::number(3.14),
        ]),
      ]
    })
  env.run((raw_env, _ctx) => {
    let do_ctx = env.do_context(raw_env, "sql-do")
    let res = do_ctx.storage.sql.exec_raw(
      "SELECT people.name, studios.name, people.note, people.id, people.score FROM people",
      params=[
        @workers.SqlValue::Null,
        @workers.SqlValue::Int(42L),
        @workers.SqlValue::Real(3.14),
        @workers.SqlValue::Text("Ann"),
        @workers.SqlValue::Blob(b"\xde\xbe\xef\xff"),
      ],
    )
    assert_eq(res.rows_read, 1L)
    assert_eq(res.rows_written, 0L)
    assert_eq(
      res.one(),
      Some([
        @workers.SqlValue::Text("Ann"),
        @workers.SqlValue::Text("Waltz House"),
        @workers.SqlValue::Null,
        @workers.SqlValue::Int(42L),
        @workers.SqlValue::Real(3.14),
      ]),
    )
    assert_eq(res.rows_json(), [
      [
        Json::string("Ann"),
        Json::string("Waltz House"),
        Json::null(),
        Json::number(42.0),
        Json::number(3.14),
      ],
    ])
  })
  assert_eq(seen_params.val, [
    Json::null(),
    Json::number(42.0),
    Json::number(3.14),
    Json::string("Ann"),
    Json::array([
      Json::number(222.0),
      Json::number(190.0),
      Json::number(239.0),
      Json::number(255.0),
    ]),
  ])
}

///|
test "testing black-box: TestEnv DO storage null parity, bytes, structured values, strict JSON, pagination, and rollback across targets" {
  let env = @testing.TestEnv::new().with_do_storage("rich-do")
  let all_bytes_arr = FixedArray::make(256, b'\x00')
  for i = 0; i < 256; i = i + 1 {
    all_bytes_arr[i] = i.to_byte()
  }
  let all_bytes = Bytes::from_array(all_bytes_arr[:])
  let huge_pos = 1234567890123456789012345678901234567890N
  let huge_neg = -999999999999999999999999999999999999N
  let structured = @workers.StructuredValue::Object({
    "null": @workers.StructuredValue::Null,
    "bool": @workers.StructuredValue::Bool(true),
    "big": @workers.StructuredValue::BigInt(9007199254740993N),
    "max": @workers.StructuredValue::BigInt(9223372036854775807N),
    "min": @workers.StructuredValue::BigInt(-9223372036854775808N),
    "huge_pos": @workers.StructuredValue::BigInt(huge_pos),
    "huge_neg": @workers.StructuredValue::BigInt(huge_neg),
    "num": @workers.StructuredValue::Number(3.14),
    "inf": @workers.StructuredValue::Number(1.0 / 0.0),
    "ninf": @workers.StructuredValue::Number(-1.0 / 0.0),
    "str": @workers.StructuredValue::String("hello"),
    "bytes": @workers.StructuredValue::Bytes(all_bytes),
    "date": @workers.StructuredValue::Date(1735689600123L),
    "pre1970": @workers.StructuredValue::Date(-86400000L),
    "map": @workers.StructuredValue::Map([
      (
        @workers.StructuredValue::BigInt(7N),
        @workers.StructuredValue::String("seven"),
      ),
      (
        @workers.StructuredValue::BigInt(huge_pos),
        @workers.StructuredValue::BigInt(huge_neg),
      ),
      (
        @workers.StructuredValue::Date(0L),
        @workers.StructuredValue::Bytes(b"\xca\xfe"),
      ),
    ]),
    "set": @workers.StructuredValue::Set([
      @workers.StructuredValue::String("x"),
      @workers.StructuredValue::BigInt(9007199254740993N),
      @workers.StructuredValue::BigInt(huge_neg),
    ]),
    "literal_mf": @workers.StructuredValue::Object({
      "$mf": @workers.StructuredValue::String("date"),
      "v": @workers.StructuredValue::Number(0.0),
    }),
  })

  // Scope 1: write via both async DurableObjectStorage and SyncKvStorage
  env.run(async fn(raw_env, _ctx) {
    let do_ctx = env.do_context(raw_env, "rich-do")
    let storage = do_ctx.storage
    let kv = storage.kv

    // null parity
    assert_eq(storage.get("missing"), None)
    storage.put("k_null", Json::null())
    assert_eq(storage.get("k_null"), Some(Json::null()))
    assert_eq(kv.get("k_null"), Some(Json::null()))
    assert_eq(storage.delete("missing"), false)

    // bytes roundtrip
    storage.put_bytes("bin:async", all_bytes)
    assert_eq(storage.get_bytes("bin:async"), Some(all_bytes))
    assert_eq(kv.get_bytes("bin:async"), Some(all_bytes))
    kv.put_bytes("bin:sync", b"\x00\xde\xbe\xef\xff")
    assert_eq(storage.get_bytes("bin:sync"), Some(b"\x00\xde\xbe\xef\xff"))
    kv.put_bytes("bin:empty", b"")
    assert_eq(kv.get_bytes("bin:empty"), Some(b""))
    assert_eq(storage.get_bytes("bin:missing"), None)

    // structured roundtrip
    storage.put_structured("sv:async", structured)
    assert_eq(storage.get_structured("sv:async"), Some(structured))
    kv.put_structured("sv:sync", structured)
    assert_eq(kv.get_structured("sv:sync"), Some(structured))
    kv.put_structured(
      "sv:date",
      @workers.StructuredValue::Date(1735689600123L),
    )
    kv.put_structured("sv:nan", @workers.StructuredValue::Number(0.0 / 0.0))
    kv.put_structured("sv:inf", @workers.StructuredValue::Number(1.0 / 0.0))
    kv.put_structured(
      "sv:big",
      @workers.StructuredValue::BigInt(9007199254740993N),
    )
    kv.put_structured("sv:map", @workers.StructuredValue::Map([]))
    kv.put_structured("sv:set", @workers.StructuredValue::Set([]))
    kv.put("k_str", Json::string("plain"))

    // Date -> ISO-8601 & NaN/Infinity -> null on JSON get
    assert_eq(
      storage.get("sv:date"),
      Some(Json::string("2025-01-01T00:00:00.123Z")),
    )
    assert_eq(storage.get("sv:nan"), Some(Json::null()))
    assert_eq(storage.get("sv:inf"), Some(Json::null()))

    // Type mismatches fail loudly
    let mut mismatch_count = 0
    let _ = Some(storage.get("bin:async")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    let _ = Some(kv.get("bin:sync")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    let _ = Some(storage.get("sv:big")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    let _ = Some(storage.get("sv:map")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    let _ = Some(storage.get("sv:set")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    let _ = Some(storage.get_bytes("k_str")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    let _ = Some(kv.get_bytes("k_null")) catch {
      _ => {
        mismatch_count += 1
        None
      }
    }
    assert_eq(mismatch_count, 7)

    // Pagination options on both storage.list and kv.list
    storage.put("item:1", Json::number(1.0))
    storage.put("item:2", Json::number(2.0))
    storage.put("item:3", Json::number(3.0))
    storage.put("item:4", Json::number(4.0))
    storage.put("item:5", Json::number(5.0))
    assert_eq(
      storage
      .list(prefix="item:", start="item:2", end="item:5")
      .map(fn(e) { e.0 }),
      ["item:2", "item:3", "item:4"],
    )
    assert_eq(
      storage
      .list(
        prefix="item:",
        start_after="item:2",
        end="item:5",
        reverse=true,
        limit=2,
        allow_concurrency=true,
        no_cache=true,
      )
      .map(fn(e) { e.0 }),
      ["item:4", "item:3"],
    )
    assert_eq(
      kv
      .list(prefix="item:", start_after="item:1", end="item:4")
      .map(fn(e) { e.0 }),
      ["item:2", "item:3"],
    )
    assert_eq(
      kv.list(prefix="item:", reverse=true, limit=2).map(fn(e) { e.0 }),
      ["item:5", "item:4"],
    )

    // transaction_sync rollback preserves bytes + structured storage
    let mut rolled_back = false
    let _ = storage.transaction_sync(() => {
      kv.put_bytes("tx:bin", b"\x01\x02")
      kv.put_structured("tx:sv", @workers.StructuredValue::BigInt(42N))
      fail("rollback")
    }) catch {
      _ => rolled_back = true
    }
    assert_eq(rolled_back, true)
    assert_eq(kv.get_bytes("tx:bin"), None)
    assert_eq(kv.get_structured("tx:sv"), None)
  })

  // Scope 2: verify bytes, structured values, and null survive across TestEnv::run scopes on BOTH targets!
  env.run(async fn(raw_env, _ctx) {
    let do_ctx = env.do_context(raw_env, "rich-do")
    assert_eq(do_ctx.storage.get("k_null"), Some(Json::null()))
    assert_eq(do_ctx.storage.get_bytes("bin:async"), Some(all_bytes))
    assert_eq(do_ctx.storage.get_structured("sv:async"), Some(structured))
    match do_ctx.storage.get_structured("sv:nan") {
      Some(@workers.StructuredValue::Number(d)) => assert_true(d.is_nan())
      _ => fail("expected NaN preserved across TestEnv scopes")
    }
  })
}

///|
test "testing black-box: unified SqlValue is shared identically across @cf and @workers" {
  let vals : Array[@workers.SqlValue] = [
    @cf.SqlValue::Null,
    @cf.SqlValue::from_int(7),
    @cf.SqlValue::from_bool(true),
    @workers.SqlValue::Real(2.5),
    @cf.SqlValue::Text("unified"),
    @workers.SqlValue::Blob(b"\xde\xad"),
  ]
  let cf_vals : Array[@cf.SqlValue] = vals
  assert_eq(cf_vals[0], @workers.SqlValue::Null)
  assert_eq(cf_vals[1], @workers.SqlValue::Int(7L))
  assert_eq(cf_vals[2], @workers.SqlValue::Int(1L))
  assert_eq(cf_vals[4], @workers.SqlValue::Text("unified"))
  assert_eq(cf_vals[5], @cf.SqlValue::Blob(b"\xde\xad"))
  match cf_vals[4] {
    @workers.SqlValue::Text(s) => assert_eq(s, "unified")
    _ => fail("expected unified SqlValue::Text match")
  }
}

///|
test "testing black-box: test_email constructs EmailMessage with headers and lazy raw body" {
  let msg = @testing.test_email(
    from="alice@example.com",
    to="inbox@example.com",
    raw="Subject: Hello\r\n\r\nBody",
    headers=[("Subject", "Hello"), ("X-Tag", "p1")],
  )
  assert_eq(msg.from, "alice@example.com")
  assert_eq(msg.to, "inbox@example.com")
  assert_eq(msg.header("x-tag"), Some("p1"))
  assert_eq(msg.raw_size, 22)
  let env = @testing.TestEnv::new()
  env.run(async fn(_raw_env, _ctx) {
    let body = @workers.decode_utf8_lossy(msg.raw_bytes())
    assert_eq(body, "Subject: Hello\r\n\r\nBody")
  })
}
