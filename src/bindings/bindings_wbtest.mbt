///|
fn mock_host_response(meta : String, body : Bytes) -> @runtime.HostResponse {
  { meta, body, }
}

///|
test "kv binding operations" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      ops.val.push(op)
      metas.val.push(meta)
      bodies.val.push(body)
      let response : @runtime.HostResponse = match op {
        "kv.get" =>
          if meta.contains("\"key\":\"missing\"") {
            { meta: "{\"found\":false}", body: b"", }
          } else if meta.contains("\"type\":\"bytes\"") {
            { meta: "{\"found\":true}", body: encode_utf8("raw-bytes"), }
          } else if meta.contains("\"type\":\"json\"") {
            { meta: "{\"found\":true,\"value\":\"{\\\"a\\\":1}\"}", body: b"", }
          } else {
            { meta: "{\"found\":true,\"value\":\"hello\"}", body: b"", }
          }
        "kv.put" | "kv.delete" => { meta: "{\"ok\":true}", body: b"", }
        "kv.list" =>
          {
            meta: "{\"keys\":[{\"name\":\"user:1\",\"expiration\":1700000000,\"metadata\":{\"n\":1}},{\"name\":\"user:2\",\"expiration\":null,\"metadata\":null}],\"list_complete\":false,\"cursor\":\"next-cursor\"}",
            body: b"",
          }
        _ => { meta: "{}", body: b"", }
      }
      Ok(response)
    }),
  )
  let text : Ref[String?] = { val: None, }
  let missing_ok : Ref[Bool] = { val: false, }
  let bytes_text : Ref[String?] = { val: None, }
  let json_str : Ref[String?] = { val: None, }
  let listed : Ref[KvListResult] = {
    val: { keys: [], list_complete: false, cursor: None, },
  }
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let ns = kv(env, "MY_KV")
    text.val = ns.get("present") catch { _ => None }
    let m = ns.get("missing") catch { _ => Some("error") }
    missing_ok.val = match m {
      None => true
      _ => false
    }
    let b = ns.get_bytes("bin") catch { _ => None }
    bytes_text.val = match b {
      Some(v) => Some(@runtime.decode_utf8_lossy(v))
      None => None
    }
    let j = ns.get_json("doc") catch { _ => None }
    json_str.val = match j {
      Some(v) => Some(v.stringify())
      None => None
    }
    ns.put(
      "k1",
      "v1",
      expiration_ttl=60,
      expiration=1700000000L,
      metadata=Json::string("m"),
    ) catch {
      _ => ()
    }
    ns.put_bytes("k2", b"\x01\x02") catch {
      _ => ()
    }
    ns.delete("k1") catch {
      _ => ()
    }
    listed.val = ns.list(prefix="user:", limit=10, cursor="c0") catch {
      _ => { keys: [], list_complete: false, cursor: None, }
    }
  })
  assert_eq(ops.val.length(), 8)
  assert_eq(ops.val[0], "kv.get")
  assert_eq(ops.val[1], "kv.get")
  assert_eq(ops.val[2], "kv.get")
  assert_eq(ops.val[3], "kv.get")
  assert_eq(ops.val[4], "kv.put")
  assert_eq(ops.val[5], "kv.put")
  assert_eq(ops.val[6], "kv.delete")
  assert_eq(ops.val[7], "kv.list")
  assert_eq(text.val, Some("hello"))
  assert_eq(missing_ok.val, true)
  assert_eq(bytes_text.val, Some("raw-bytes"))
  assert_eq(json_str.val, Some("{\"a\":1}"))
  assert_eq(metas.val[0].contains("\"binding\":\"MY_KV\""), true)
  assert_eq(metas.val[0].contains("\"type\":\"text\""), true)
  assert_eq(metas.val[3].contains("\"type\":\"json\""), true)
  assert_eq(metas.val[4].contains("\"expirationTtl\":60"), true)
  assert_eq(metas.val[4].contains("\"expiration\":1700000000"), true)
  assert_eq(metas.val[4].contains("\"metadata\":\"m\""), true)
  assert_eq(bodies.val[4].length(), 2)
  assert_eq(bodies.val[5].length(), 2)
  let list_result = listed.val
  assert_eq(list_result.keys.length(), 2)
  assert_eq(list_result.keys[0].name, "user:1")
  assert_eq(list_result.keys[0].expiration, Some(1700000000L))
  assert_eq(list_result.keys[0].metadata is Some(_), true)
  assert_eq(list_result.keys[1].name, "user:2")
  assert_eq(list_result.keys[1].expiration, None)
  assert_eq(list_result.keys[1].metadata is None, true)
  assert_eq(list_result.list_complete, false)
  assert_eq(list_result.cursor, Some("next-cursor"))
  assert_eq(metas.val[7].contains("\"prefix\":\"user:\""), true)
  assert_eq(metas.val[7].contains("\"limit\":10"), true)
  assert_eq(metas.val[7].contains("\"cursor\":\"c0\""), true)
  @runtime.reset_runtime_for_test()
}

///|
test "d1 binding operations" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      ops.val.push(op)
      metas.val.push(meta)
      let response : @runtime.HostResponse = match op {
        "d1.all" =>
          {
            meta: "{\"results\":[{\"id\":1,\"name\":\"a\"}],\"success\":true,\"meta\":{\"changes\":0,\"last_row_id\":0,\"duration\":0.5}}",
            body: b"",
          }
        "d1.first" =>
          if meta.contains("\"sql\":\"SELECT missing\"") {
            { meta: "{\"found\":false}", body: b"", }
          } else {
            {
              meta: "{\"found\":true,\"result\":{\"name\":\"alice\"}}",
              body: b"",
            }
          }
        "d1.run" =>
          {
            meta: "{\"success\":true,\"meta\":{\"changes\":2,\"last_row_id\":42,\"duration\":1.25}}",
            body: b"",
          }
        "d1.exec" => { meta: "{\"count\":3,\"duration\":0.25}", body: b"", }
        "d1.batch" =>
          {
            meta: "{\"results\":[{\"results\":[{\"x\":1}],\"success\":true,\"meta\":{\"changes\":1,\"last_row_id\":10,\"duration\":0.1}},{\"results\":[],\"success\":true,\"meta\":{\"changes\":1,\"last_row_id\":11,\"duration\":0.2}}]}",
            body: b"",
          }
        _ => { meta: "{}", body: b"", }
      }
      Ok(response)
    }),
  )
  let all_res : Ref[D1Result] = {
    val: {
      results: [],
      success: false,
      meta: { changes: 0, last_row_id: 0L, duration: 0.0, },
    },
  }
  let first_val : Ref[Json?] = { val: None, }
  let first_missing : Ref[Bool] = { val: false, }
  let run_res : Ref[D1Result] = {
    val: {
      results: [],
      success: false,
      meta: { changes: 0, last_row_id: 0L, duration: 0.0, },
    },
  }
  let exec_res : Ref[D1ExecResult] = { val: { count: 0, duration: 0.0, }, }
  let batch_res : Ref[Array[D1Result]] = { val: [], }
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let db = d1(env, "DB")
    let stmt = db
      .prepare("SELECT * FROM users WHERE id = ?")
      .bind_one(Json::number(1.0))
    let stmt2 = db
      .prepare("SELECT missing")
      .bind([Json::string("a"), Json::number(2.0)])
    all_res.val = stmt.all() catch {
      _ =>
        {
          results: [],
          success: false,
          meta: { changes: 0, last_row_id: 0L, duration: 0.0, },
        }
    }
    let f = stmt.first(column="name") catch { _ => None }
    first_val.val = f
    let fm = stmt2.first() catch { _ => Some(Json::string("error")) }
    first_missing.val = match fm {
      None => true
      _ => false
    }
    run_res.val = stmt.run() catch {
      _ =>
        {
          results: [],
          success: false,
          meta: { changes: 0, last_row_id: 0L, duration: 0.0, },
        }
    }
    exec_res.val = db.exec("CREATE TABLE t (id int)") catch {
      _ => { count: 0, duration: 0.0, }
    }
    batch_res.val = db.batch([stmt, stmt2]) catch { _ => [] }
  })
  assert_eq(ops.val.length(), 6)
  assert_eq(ops.val[0], "d1.all")
  assert_eq(ops.val[1], "d1.first")
  assert_eq(ops.val[2], "d1.first")
  assert_eq(ops.val[3], "d1.run")
  assert_eq(ops.val[4], "d1.exec")
  assert_eq(ops.val[5], "d1.batch")
  let ar = all_res.val
  assert_eq(ar.results.length(), 1)
  assert_eq(ar.results[0].stringify(), "{\"id\":1,\"name\":\"a\"}")
  assert_eq(ar.success, true)
  assert_eq(ar.meta.changes, 0)
  assert_eq(ar.meta.last_row_id, 0L)
  assert_eq(ar.meta.duration, 0.5)
  assert_eq(
    first_val.val,
    Some(Json::object(Map([("name", Json::string("alice"))]))),
  )
  assert_eq(first_missing.val, true)
  assert_eq(run_res.val.success, true)
  assert_eq(run_res.val.meta.changes, 2)
  assert_eq(run_res.val.meta.last_row_id, 42L)
  assert_eq(run_res.val.meta.duration, 1.25)
  assert_eq(exec_res.val.count, 3)
  assert_eq(exec_res.val.duration, 0.25)
  assert_eq(batch_res.val.length(), 2)
  assert_eq(batch_res.val[0].results[0].stringify(), "{\"x\":1}")
  assert_eq(batch_res.val[1].meta.last_row_id, 11L)
  assert_eq(metas.val[0].contains("\"binding\":\"DB\""), true)
  assert_eq(metas.val[0].contains("\"params\":[1]"), true)
  assert_eq(metas.val[1].contains("\"column\":\"name\""), true)
  assert_eq(metas.val[5].contains("\"statements\":["), true)
  @runtime.reset_runtime_for_test()
}

///|
test "r2 binding operations" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      ops.val.push(op)
      metas.val.push(meta)
      bodies.val.push(body)
      let response : @runtime.HostResponse = match op {
        "r2.get" =>
          if meta.contains("\"key\":\"missing\"") {
            { meta: "{\"found\":false}", body: b"", }
          } else {
            {
              meta: "{\"found\":true,\"key\":\"hello.txt\",\"size\":5,\"etag\":\"abc\",\"httpMetadata\":{\"contentType\":\"text/plain\"},\"customMetadata\":{\"author\":\"jane\"}}",
              body: encode_utf8("hello"),
            }
          }
        "r2.put" =>
          {
            meta: "{\"key\":\"new.txt\",\"size\":4,\"etag\":\"etag2\"}",
            body: b"",
          }
        "r2.head" =>
          if meta.contains("\"key\":\"missing\"") {
            { meta: "{\"found\":false}", body: b"", }
          } else {
            {
              meta: "{\"found\":true,\"key\":\"hello.txt\",\"size\":5,\"etag\":\"abc\",\"httpMetadata\":{\"contentType\":\"text/plain\"},\"customMetadata\":{\"author\":\"jane\"}}",
              body: b"",
            }
          }
        "r2.delete" => { meta: "{\"ok\":true}", body: b"", }
        "r2.list" =>
          {
            meta: "{\"objects\":[{\"key\":\"dir/a\",\"size\":2,\"etag\":\"e1\",\"httpMetadata\":{},\"customMetadata\":{}}],\"truncated\":true,\"cursor\":\"c2\",\"delimitedPrefixes\":[\"dir/\"]}",
            body: b"",
          }
        _ => { meta: "{}", body: b"", }
      }
      Ok(response)
    }),
  )
  let get_text : Ref[String?] = { val: None, }
  let get_missing : Ref[Bool] = { val: false, }
  let get_text_only : Ref[String?] = { val: None, }
  let get_head_etag : Ref[String?] = { val: None, }
  let get_http_ct : Ref[String?] = { val: None, }
  let get_custom : Ref[String?] = { val: None, }
  let put_result : Ref[R2ObjectHead] = {
    val: {
      key: "",
      size: 0,
      etag: "",
      http_metadata: Map([]),
      custom_metadata: Map([]),
    },
  }
  let put_bytes_result : Ref[String?] = { val: None, }
  let head_result : Ref[R2ObjectHead?] = { val: None, }
  let head_missing : Ref[Bool] = { val: false, }
  let list_result : Ref[R2ListResult] = {
    val: {
      objects: [],
      truncated: false,
      cursor: None,
      delimited_prefixes: [],
    },
  }
  let custom : Map[String, String] = Map([("author", "me")])
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let bucket = r2(env, "BUCKET")
    let got = bucket.get("hello.txt") catch { _ => None }
    match got {
      Some(obj) => {
        get_text.val = Some(obj.text())
        get_head_etag.val = Some(obj.head.etag)
        get_http_ct.val = obj.head.http_metadata.get("contentType")
        get_custom.val = obj.head.custom_metadata.get("author")
      }
      None => ()
    }
    let got_missing = bucket.get("missing") catch { _ => None }
    match got_missing {
      None => get_missing.val = true
      Some(_) => ()
    }
    get_text_only.val = bucket.get_text("hello.txt") catch { _ => None }
    put_result.val = bucket.put_text(
      "new.txt",
      "data",
      content_type="text/plain",
      custom_metadata=custom,
    ) catch {
      _ =>
        {
          key: "",
          size: 0,
          etag: "",
          http_metadata: Map([]),
          custom_metadata: Map([]),
        }
    }
    let b : R2ObjectHead = bucket.put("bin", b"\x00\x01") catch {
      _ =>
        {
          key: "",
          size: 0,
          etag: "",
          http_metadata: Map([]),
          custom_metadata: Map([]),
        }
    }
    put_bytes_result.val = Some(b.key)
    head_result.val = bucket.head("hello.txt") catch { _ => None }
    let hm = bucket.head("missing") catch {
      _ =>
        Some({
          key: "",
          size: 0,
          etag: "",
          http_metadata: Map([]),
          custom_metadata: Map([]),
        })
    }
    head_missing.val = match hm {
      None => true
      _ => false
    }
    bucket.delete("old.txt") catch {
      _ => ()
    }
    bucket.delete_many(["a.txt", "b.txt"]) catch {
      _ => ()
    }
    list_result.val = bucket.list(
      prefix="dir/",
      limit=5,
      cursor="c1",
      delimiter="/",
    ) catch {
      _ =>
        { objects: [], truncated: false, cursor: None, delimited_prefixes: [], }
    }
  })
  assert_eq(get_text.val, Some("hello"))
  assert_eq(get_missing.val, true)
  assert_eq(get_text_only.val, Some("hello"))
  assert_eq(get_head_etag.val, Some("abc"))
  assert_eq(get_http_ct.val, Some("text/plain"))
  assert_eq(get_custom.val, Some("jane"))
  assert_eq(put_result.val.key, "new.txt")
  assert_eq(put_result.val.size, 4)
  assert_eq(put_result.val.etag, "etag2")
  assert_eq(put_bytes_result.val, Some("new.txt"))
  assert_eq(head_result.val is Some(_), true)
  assert_eq(head_missing.val, true)
  let lr = list_result.val
  assert_eq(lr.objects.length(), 1)
  assert_eq(lr.objects[0].key, "dir/a")
  assert_eq(lr.truncated, true)
  assert_eq(lr.cursor, Some("c2"))
  assert_eq(lr.delimited_prefixes.length(), 1)
  assert_eq(lr.delimited_prefixes[0], "dir/")
  assert_eq(ops.val[3], "r2.put")
  assert_eq(metas.val[3].contains("\"contentType\":\"text/plain\""), true)
  assert_eq(
    metas.val[3].contains("\"customMetadata\":{\"author\":\"me\"}"),
    true,
  )
  assert_eq(bodies.val[3].length(), 4)
  assert_eq(ops.val[8], "r2.delete")
  assert_eq(metas.val[8].contains("\"keys\":[\"a.txt\",\"b.txt\"]"), true)
  assert_eq(ops.val[9], "r2.list")
  assert_eq(metas.val[9].contains("\"prefix\":\"dir/\""), true)
  assert_eq(metas.val[9].contains("\"limit\":5"), true)
  assert_eq(metas.val[9].contains("\"cursor\":\"c1\""), true)
  assert_eq(metas.val[9].contains("\"delimiter\":\"/\""), true)
  @runtime.reset_runtime_for_test()
}

///|
test "durable object client and storage operations" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  let alarm_present : Ref[Bool] = { val: false, }
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      ops.val.push(op)
      metas.val.push(meta)
      bodies.val.push(body)
      let response : @runtime.HostResponse = match op {
        "do.fetch" =>
          {
            meta: "{\"status\":201,\"headers\":[[\"x-test\",\"yes\"],[\"content-type\",\"text/plain\"]]}",
            body: encode_utf8("created"),
          }
        "do.storage.get" =>
          if meta.contains("\"key\":\"missing\"") {
            { meta: "{\"found\":false}", body: b"", }
          } else {
            { meta: "{\"found\":true,\"value\":{\"count\":3}}", body: b"", }
          }
        "do.storage.put" => { meta: "{\"ok\":true}", body: b"", }
        "do.storage.delete" => { meta: "{\"deleted\":true}", body: b"", }
        "do.storage.list" =>
          { meta: "{\"entries\":[[\"a\",1],[\"b\",\"two\"]]}", body: b"", }
        "do.storage.set_alarm" => {
          alarm_present.val = true
          { meta: "{\"ok\":true}", body: b"", }
        }
        "do.storage.get_alarm" =>
          if alarm_present.val {
            { meta: "{\"alarm\":1700000000000}", body: b"", }
          } else {
            { meta: "{\"alarm\":null}", body: b"", }
          }
        "do.storage.delete_alarm" => {
          alarm_present.val = false
          { meta: "{\"ok\":true}", body: b"", }
        }
        _ => { meta: "{}", body: b"", }
      }
      Ok(response)
    }),
  )
  let resp_status : Ref[Int32] = { val: 0, }
  let resp_text : Ref[String] = { val: "", }
  let resp_ok : Ref[Bool] = { val: false, }
  let resp_header : Ref[String?] = { val: None, }
  let resp_header_missing : Ref[String?] = { val: Some("x"), }
  let stored : Ref[Json?] = { val: None, }
  let stored_missing : Ref[Bool] = { val: false, }
  let deleted : Ref[Bool] = { val: false, }
  let listed : Ref[Array[(String, Json)]] = { val: [], }
  let alarm_before : Ref[Int64?] = { val: Some(1L), }
  let alarm_after : Ref[Int64?] = { val: None, }
  let alarm_deleted : Ref[Int64?] = { val: Some(1L), }
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let ns = durable_object(env, "COUNTER")
    let stub = ns.get_by_name("room-1")
    let resp = stub.fetch(
      "https://do/inc",
      http_method="POST",
      headers=[("x-a", "b")],
      body=encode_utf8("payload"),
    ) catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    resp_status.val = resp.status
    resp_text.val = resp.text()
    resp_ok.val = resp.ok()
    resp_header.val = resp.header("X-TEST")
    resp_header_missing.val = resp.header("missing")
    let stub2 = ns.get_by_id("id-123")
    let _ = stub2.fetch("https://do/x") catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    let storage : DurableObjectStorage = {
      do_id: "do-1",
      sql: { do_id: "do-1" },
      kv: { do_id: "do-1" },
    }
    stored.val = storage.get("key") catch { _ => None }
    let sm = storage.get("missing") catch { _ => Some(Json::string("err")) }
    stored_missing.val = match sm {
      None => true
      _ => false
    }
    storage.put("key", Json::number(5.0)) catch {
      _ => ()
    }
    deleted.val = storage.delete("key") catch { _ => false }
    listed.val = storage.list(prefix="a", limit=10) catch { _ => [] }
    alarm_before.val = storage.get_alarm() catch { _ => None }
    storage.set_alarm(1700000000000L) catch {
      _ => ()
    }
    alarm_after.val = storage.get_alarm() catch { _ => None }
    storage.delete_alarm() catch {
      _ => ()
    }
    alarm_deleted.val = storage.get_alarm() catch { _ => None }
  })
  assert_eq(resp_status.val, 201)
  assert_eq(resp_text.val, "created")
  assert_eq(resp_ok.val, true)
  assert_eq(resp_header.val, Some("yes"))
  assert_eq(resp_header_missing.val, None)
  assert_eq(ops.val[0], "do.fetch")
  assert_eq(metas.val[0].contains("\"binding\":\"COUNTER\""), true)
  assert_eq(metas.val[0].contains("\"name\":\"room-1\""), true)
  assert_eq(metas.val[0].contains("\"id\":null"), true)
  assert_eq(metas.val[0].contains("\"method\":\"POST\""), true)
  assert_eq(metas.val[0].contains("\"headers\":[[\"x-a\",\"b\"]]"), true)
  assert_eq(@runtime.decode_utf8_lossy(bodies.val[0]), "payload")
  assert_eq(metas.val[1].contains("\"id\":\"id-123\""), true)
  assert_eq(metas.val[1].contains("\"name\":null"), true)
  assert_eq(stored.val is Some(_), true)
  assert_eq(
    match stored.val {
      Some(v) => v.stringify()
      None => ""
    },
    "{\"count\":3}",
  )
  assert_eq(stored_missing.val, true)
  assert_eq(deleted.val, true)
  assert_eq(listed.val.length(), 2)
  assert_eq(listed.val[0].0, "a")
  assert_eq(listed.val[0].1.stringify(), "1")
  assert_eq(listed.val[1].0, "b")
  assert_eq(listed.val[1].1.stringify(), "\"two\"")
  assert_eq(alarm_before.val, None)
  assert_eq(alarm_after.val, Some(1700000000000L))
  assert_eq(alarm_deleted.val, None)
  assert_eq(metas.val[6].contains("\"prefix\":\"a\""), true)
  assert_eq(metas.val[6].contains("\"limit\":10"), true)
  assert_eq(metas.val[8].contains("\"scheduledTime\":1700000000000"), true)
  @runtime.reset_runtime_for_test()
}

///|
test "durable object server registration and dispatch" {
  @runtime.reset_runtime_for_test()
  @runtime.set_mock_host(
    Some(fn(_op, _meta, _body) {
      Ok(mock_host_response("{\"value\":null}", b""))
    }),
  )
  let seen_class : Ref[String] = { val: "", }
  let seen_do_id : Ref[String] = { val: "", }
  let seen_do_name : Ref[String?] = { val: None, }
  let seen_storage_id : Ref[String] = { val: "", }
  let seen_method : Ref[String] = { val: "", }
  let seen_url : Ref[String] = { val: "", }
  let seen_headers : Ref[Int32] = { val: 0, }
  let seen_body : Ref[String] = { val: "", }
  let alarm_called : Ref[Bool] = { val: false, }
  let alarm_ctx_id : Ref[String] = { val: "", }
  on_durable_object_fetch("Counter", async fn(ctx, req) {
    let _ = ctx.storage.get("__async_probe") catch { _ => None }
    seen_class.val = ctx.class_name
    seen_do_id.val = ctx.do_id
    seen_do_name.val = ctx.do_name
    seen_storage_id.val = ctx.storage.do_id
    seen_method.val = req.http_method
    seen_url.val = req.url
    seen_headers.val = req.headers.length()
    seen_body.val = @runtime.decode_utf8_lossy(req.body)
    let out = meta_map()
    out.set("ok", Json::boolean(true))
    DurableObjectResponse::new(
      encode_utf8(Json::object(out).stringify()),
      status=200,
      headers=[("content-type", "application/json")],
    )
  })
  on_durable_object_alarm("Counter", async fn(ctx) {
    let _ = ctx.storage.get("__async_probe") catch { _ => None }
    alarm_called.val = true
    alarm_ctx_id.val = ctx.do_id
  })
  let in_meta : Ref[String] = { val: "", }
  let in_body : Ref[Bytes] = { val: b"", }
  let done_ok : Ref[Int32] = { val: -1, }
  let done_meta : Ref[String] = { val: "", }
  let done_body : Ref[Bytes] = { val: b"", }
  @runtime.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, body) {
      done_ok.val = ok
      done_meta.val = meta
      done_body.val = body
    },
  })
  in_meta.val = "{\"className\":\"Counter\",\"doId\":\"do-1\",\"doName\":\"room-1\",\"method\":\"POST\",\"url\":\"https://do/hello\",\"headers\":[[\"x-h\",\"v\"]]}"
  in_body.val = encode_utf8("hi")
  @runtime.dispatch(1, @runtime.KIND_DO_FETCH)
  assert_eq(done_ok.val, 1)
  assert_eq(done_meta.val.contains("\"status\":200"), true)
  assert_eq(
    done_meta.val.contains("[\"content-type\",\"application/json\"]"),
    true,
  )
  assert_eq(@runtime.decode_utf8_lossy(done_body.val), "{\"ok\":true}")
  assert_eq(seen_class.val, "Counter")
  assert_eq(seen_do_id.val, "do-1")
  assert_eq(seen_do_name.val, Some("room-1"))
  assert_eq(seen_storage_id.val, "do-1")
  assert_eq(seen_method.val, "POST")
  assert_eq(seen_url.val, "https://do/hello")
  assert_eq(seen_headers.val, 1)
  assert_eq(seen_body.val, "hi")
  done_ok.val = -1
  done_meta.val = ""
  done_body.val = b""
  in_meta.val = "{\"className\":\"Counter\",\"doId\":\"do-1\",\"doName\":\"room-1\"}"
  in_body.val = b""
  @runtime.dispatch(2, @runtime.KIND_DO_ALARM)
  assert_eq(done_ok.val, 1)
  assert_eq(done_meta.val.contains("\"ok\":true"), true)
  assert_eq(done_body.val.length(), 0)
  assert_eq(alarm_called.val, true)
  assert_eq(alarm_ctx_id.val, "do-1")
  @runtime.reset_runtime_for_test()
}

///|
test "queue producer operations" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      ops.val.push(op)
      metas.val.push(meta)
      Ok({ meta: "{\"ok\":true}", body: b"", })
    }),
  )
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let producer = queue(env, "MY_QUEUE")
    let body = Json::object(Map([("event", Json::string("created"))]))
    producer.send(body) catch {
      _ => ()
    }
    producer.send(body, content_type="text", delay_seconds=30) catch {
      _ => ()
    }
    producer.send_batch([
      (body, "json", None),
      (Json::string("x"), "text", Some(5)),
    ]) catch {
      _ => ()
    }
  })
  assert_eq(ops.val.length(), 3)
  assert_eq(ops.val[0], "queue.send")
  assert_eq(ops.val[1], "queue.send")
  assert_eq(ops.val[2], "queue.send_batch")
  assert_eq(metas.val[0].contains("\"binding\":\"MY_QUEUE\""), true)
  assert_eq(metas.val[0].contains("\"contentType\":\"json\""), true)
  assert_eq(metas.val[0].contains("\"delaySeconds\":null"), true)
  assert_eq(metas.val[0].contains("\"event\":\"created\""), true)
  assert_eq(metas.val[1].contains("\"contentType\":\"text\""), true)
  assert_eq(metas.val[1].contains("\"delaySeconds\":30"), true)
  assert_eq(metas.val[2].contains("\"messages\":["), true)
  assert_eq(metas.val[2].contains("\"delaySeconds\":null"), true)
  assert_eq(metas.val[2].contains("\"delaySeconds\":5"), true)
  @runtime.reset_runtime_for_test()
}

///|
test "queue consumer dispatch ack retry and batch flags" {
  @runtime.reset_runtime_for_test()
  @runtime.set_mock_host(
    Some(fn(_op, _meta, _body) {
      Ok(mock_host_response("{\"value\":null}", b""))
    }),
  )
  let queue_name : Ref[String] = { val: "", }
  let msg_count : Ref[Int32] = { val: 0, }
  let msg0_id : Ref[String] = { val: "", }
  let msg0_ts : Ref[Int64] = { val: 0L, }
  let msg0_attempts : Ref[Int32] = { val: 0, }
  let msg0_body : Ref[String] = { val: "", }
  let msg1_body : Ref[String] = { val: "", }
  let handler_ctx_task : Ref[Int32] = { val: -1, }
  on_queue(async fn(batch, env, ctx) {
    let _ = env.var_opt("__async_probe") catch { _ => None }
    queue_name.val = batch.queue_name
    msg_count.val = batch.messages.length()
    if batch.messages.length() >= 2 {
      let m0 = batch.messages[0]
      let m1 = batch.messages[1]
      msg0_id.val = m0.id
      msg0_ts.val = m0.timestamp_ms
      msg0_attempts.val = m0.attempts
      msg0_body.val = m0.body.stringify()
      msg1_body.val = m1.body.stringify()
    }
    handler_ctx_task.val = ctx.task_id
    batch.ack("id1")
    batch.retry("id2", delay_seconds=10)
  })
  let in_meta : Ref[String] = { val: "", }
  let in_body : Ref[Bytes] = { val: b"", }
  let done_ok : Ref[Int32] = { val: -1, }
  let done_meta : Ref[String] = { val: "", }
  @runtime.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, _body) {
      done_ok.val = ok
      done_meta.val = meta
    },
  })
  in_meta.val = "{\"queue\":\"my-queue\",\"messages\":[{\"id\":\"id1\",\"timestamp\":1700000000000,\"attempts\":1,\"body\":{\"x\":1}},{\"id\":\"id2\",\"timestamp\":1700000001000,\"attempts\":2,\"body\":\"hello\"}]}"
  @runtime.dispatch(7, @runtime.KIND_QUEUE)
  assert_eq(done_ok.val, 1)
  assert_eq(queue_name.val, "my-queue")
  assert_eq(msg_count.val, 2)
  assert_eq(msg0_id.val, "id1")
  assert_eq(msg0_ts.val, 1700000000000L)
  assert_eq(msg0_attempts.val, 1)
  assert_eq(msg0_body.val, "{\"x\":1}")
  assert_eq(msg1_body.val, "\"hello\"")
  assert_eq(handler_ctx_task.val, 7)
  let out = @runtime.parse_json(done_meta.val) catch { _ => Json::null() }
  match out {
    Object(obj) => {
      assert_eq(obj_get_bool_or(obj, "ackAll", true), false)
      assert_eq(obj_get_bool_or(obj, "retryAll", true), false)
      let acks = match obj.get("acks") {
        Some(j) => string_array_from_json(j)
        None => []
      }
      assert_eq(acks.length(), 1)
      assert_eq(acks[0], "id1")
      let retries = match obj.get("retries") {
        Some(Array(arr)) => arr
        _ => []
      }
      assert_eq(retries.length(), 1)
      match retries[0] {
        Object(r) => {
          assert_eq(obj_get_string_or(r, "id", ""), "id2")
          assert_eq(obj_get_int_or(r, "delaySeconds", -1), 10)
        }
        _ => assert_eq(false, true)
      }
    }
    _ => assert_eq(false, true)
  }
  on_queue(async fn(batch, env, _ctx) {
    let _ = env.var_opt("__async_probe") catch { _ => None }
    batch.ack_all()
    batch.retry_all()
  })
  in_meta.val = "{\"queue\":\"my-queue\",\"messages\":[]}"
  @runtime.dispatch(8, @runtime.KIND_QUEUE)
  assert_eq(done_ok.val, 1)
  let out2 = @runtime.parse_json(done_meta.val) catch { _ => Json::null() }
  match out2 {
    Object(obj) => {
      assert_eq(obj_get_bool_or(obj, "ackAll", false), true)
      assert_eq(obj_get_bool_or(obj, "retryAll", false), true)
    }
    _ => assert_eq(false, true)
  }
  @runtime.reset_runtime_for_test()
}

///|
test "cron scheduled trigger dispatch" {
  @runtime.reset_runtime_for_test()
  @runtime.set_mock_host(
    Some(fn(_op, _meta, _body) {
      Ok(mock_host_response("{\"value\":null}", b""))
    }),
  )
  let seen_cron : Ref[String] = { val: "", }
  let seen_time : Ref[Int64] = { val: 0L, }
  let seen_task : Ref[Int32] = { val: -1, }
  on_scheduled(async fn(event, env, ctx) {
    let _ = env.var_opt("__async_probe") catch { _ => None }
    seen_cron.val = event.cron
    seen_time.val = event.scheduled_time_ms
    seen_task.val = ctx.task_id
  })
  let in_meta : Ref[String] = { val: "", }
  let in_body : Ref[Bytes] = { val: b"", }
  let done_ok : Ref[Int32] = { val: -1, }
  let done_meta : Ref[String] = { val: "", }
  @runtime.set_platform_transport({
    read_in_meta: fn() { in_meta.val },
    read_in_body: fn() { in_body.val },
    host_call: fn(_id, _op, _meta, _body) { () },
    host_call_sync: fn(_op, _meta, _body) { Err("sync not mocked") },
    task_done: fn(_task_id, ok, meta, _body) {
      done_ok.val = ok
      done_meta.val = meta
    },
  })
  in_meta.val = "{\"cron\":\"*/5 * * * *\",\"scheduledTime\":1700000000000}"
  @runtime.dispatch(9, @runtime.KIND_SCHEDULED)
  assert_eq(done_ok.val, 1)
  assert_eq(seen_cron.val, "*/5 * * * *")
  assert_eq(seen_time.val, 1700000000000L)
  assert_eq(seen_task.val, 9)
  assert_eq(done_meta.val.contains("\"ok\":true"), true)
  @runtime.reset_runtime_for_test()
}

///|
test "outbound fetch binding and error propagation" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  let fail_next : Ref[Bool] = { val: false, }
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      ops.val.push(op)
      metas.val.push(meta)
      bodies.val.push(body)
      if fail_next.val {
        Err("network down")
      } else if meta.contains("example.com/json") {
        Ok(
          mock_host_response(
            "{\"status\":200,\"headers\":[[\"content-type\",\"application/json\"],[\"X-Custom\",\"abc\"]]}",
            encode_utf8("{\"hello\":\"world\"}"),
          ),
        )
      } else {
        Ok(
          mock_host_response(
            "{\"status\":404,\"headers\":[]}",
            encode_utf8("nope"),
          ),
        )
      }
    }),
  )
  let status : Ref[Int32] = { val: 0, }
  let text : Ref[String] = { val: "", }
  let ok : Ref[Bool] = { val: false, }
  let json_hello : Ref[String?] = { val: None, }
  let ct : Ref[String?] = { val: None, }
  let custom : Ref[String?] = { val: None, }
  let missing : Ref[String?] = { val: Some("x"), }
  let status2 : Ref[Int32] = { val: 0, }
  let ok2 : Ref[Bool] = { val: true, }
  let error_msg : Ref[String?] = { val: None, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = fetch("https://example.com/json") catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    status.val = resp.status
    text.val = resp.text()
    ok.val = resp.ok()
    ct.val = resp.header("content-type")
    custom.val = resp.header("x-custom")
    missing.val = resp.header("missing")
    let parsed = resp.json() catch { _ => Json::null() }
    json_hello.val = match parsed {
      Object(obj) => obj_get_string(obj, "hello")
      _ => None
    }
    let resp2 = fetch(
      "https://example.com/post",
      http_method="POST",
      headers=[("authorization", "Bearer t")],
      body=encode_utf8("abc"),
    ) catch {
      _ => { status: 0, headers: [], body: b"", }
    }
    status2.val = resp2.status
    ok2.val = resp2.ok()
    fail_next.val = true
    let _failed : FetchResponse = fetch("https://example.com/err") catch {
      @runtime.HostError(msg) => {
        error_msg.val = Some(msg)
        { status: 0, headers: [], body: b"", }
      }
    }
  })
  assert_eq(status.val, 200)
  assert_eq(text.val, "{\"hello\":\"world\"}")
  assert_eq(ok.val, true)
  assert_eq(json_hello.val, Some("world"))
  assert_eq(ct.val, Some("application/json"))
  assert_eq(custom.val, Some("abc"))
  assert_eq(missing.val, None)
  assert_eq(status2.val, 404)
  assert_eq(ok2.val, false)
  assert_eq(ops.val.length(), 3)
  assert_eq(ops.val[0], "fetch")
  assert_eq(metas.val[1].contains("\"method\":\"POST\""), true)
  assert_eq(metas.val[1].contains("\"authorization\",\"Bearer t\""), true)
  assert_eq(@runtime.decode_utf8_lossy(bodies.val[1]), "abc")
  assert_eq(error_msg.val, Some("network down"))
  @runtime.reset_runtime_for_test()
}

///|
test "durable object storage transaction raises explicit error on wasm" {
  @runtime.reset_runtime_for_test()
  @runtime.set_mock_host(
    Some(fn(_op, _meta, _body) {
      Ok(mock_host_response("{}", b""))
    }),
  )
  let err_msg : Ref[String?] = { val: None, }
  @runtime.run_async_for_test(async fn() noraise {
    let storage : DurableObjectStorage = {
      do_id: "do-1",
      sql: { do_id: "do-1" },
      kv: { do_id: "do-1" },
    }
    let _ = storage.transaction(async fn(_tx) { 42 }) catch {
      @runtime.HostError(msg) => {
        err_msg.val = Some(msg)
        -1
      }
      _ => -1
    }
  })
  match err_msg.val {
    Some(msg) => {
      assert_eq(msg.contains("not supported on WasmGC"), true)
    }
    None => fail("transaction must raise an explicit error on Wasm")
  }
  @runtime.reset_runtime_for_test()
}

///|
test "tcp socket connect metadata and read/write error propagation" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      ops.val.push(op)
      metas.val.push(meta)
      match op {
        "sockets.connect" => Ok(mock_host_response("{\"handle\":7}", b""))
        "sockets.write" | "sockets.read" | "sockets.close" =>
          Err("socket io failure")
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let write_err : Ref[Bool] = { val: false, }
  let read_err : Ref[Bool] = { val: false, }
  let close_err : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let sock = connect_tcp(
      "example.com",
      443,
      secure_transport="on",
      allow_half_open=true,
    ) catch {
      @runtime.HostError(_) => TcpSocket::{ handle: 0 }
    }
    let _ = sock.write(b"hello") catch {
      @runtime.HostError(_) => write_err.val = true
    }
    let _ : Bytes? = sock.read() catch {
      @runtime.HostError(_) => {
        read_err.val = true
        None
      }
    }
    let _ = sock.close() catch {
      @runtime.HostError(_) => close_err.val = true
    }
  })
  assert_eq(ops.val[0], "sockets.connect")
  assert_eq(metas.val[0].contains("\"hostname\":\"example.com\""), true)
  assert_eq(metas.val[0].contains("\"port\":443"), true)
  assert_eq(metas.val[0].contains("\"secureTransport\":\"on\""), true)
  assert_eq(metas.val[0].contains("\"allowHalfOpen\":true"), true)
  assert_eq(write_err.val, true)
  assert_eq(read_err.val, true)
  assert_eq(close_err.val, true)
  assert_eq(ops.val[3], "sockets.close")
  @runtime.reset_runtime_for_test()
}

///|
test "tcp socket close succeeds and is repeatable" {
  @runtime.reset_runtime_for_test()
  let close_calls : Ref[Int32] = { val: 0, }
  @runtime.set_mock_host(
    Some(fn(op, _meta, _body) {
      match op {
        "sockets.connect" => Ok(mock_host_response("{\"handle\":11}", b""))
        "sockets.close" => {
          close_calls.val = close_calls.val + 1
          Ok(mock_host_response("{\"ok\":true}", b""))
        }
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let closed : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let sock = connect_tcp("example.com", 80) catch {
      @runtime.HostError(_) => TcpSocket::{ handle: 0 }
    }
    sock.close() catch {
      @runtime.HostError(_) => ()
    }
    sock.close() catch {
      @runtime.HostError(_) => ()
    }
    closed.val = true
  })
  assert_eq(closed.val, true)
  assert_eq(close_calls.val, 2)
  @runtime.reset_runtime_for_test()
}

///|
test "r2 onlyIf sends etagMatches and distinguishes precondition failure" {
  @runtime.reset_runtime_for_test()
  let metas : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      match op {
        "r2.get" => {
          metas.val.push(meta)
          Ok(
            mock_host_response(
              "{\"found\":true,\"key\":\"k\",\"size\":0,\"etag\":\"\",\"preconditionFailed\":true}",
              b"",
            ),
          )
        }
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let precondition_failed : Ref[Bool] = { val: false, }
  let body_len : Ref[Int32] = { val: -1, }
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let bucket = r2(env, "BUCKET")
    let obj = bucket.get("k", only_if_etag="abc") catch { _ => None }
    match obj {
      Some(o) => {
        precondition_failed.val = o.precondition_failed
        body_len.val = o.body.length()
      }
      None => ()
    }
  })
  assert_eq(metas.val[0].contains("\"etagMatches\":\"abc\""), true)
  assert_eq(metas.val[0].contains("\"etag\":\"abc\""), false)
  assert_eq(precondition_failed.val, true)
  assert_eq(body_len.val, 0)
  @runtime.reset_runtime_for_test()
}

///|
test "r2 streaming get_stream reads metadata and body handle on wasm" {
  @runtime.reset_runtime_for_test()
  let get_metas : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      match op {
        "r2.get_stream" => {
          get_metas.val.push(meta)
          if meta.contains("\"key\":\"missing\"") {
            Ok(mock_host_response("{\"found\":false}", b""))
          } else {
            Ok(
              mock_host_response(
                "{\"found\":true,\"key\":\"hello.txt\",\"size\":13,\"etag\":\"abc\",\"contentType\":\"text/plain\",\"customMetadata\":{\"author\":\"jane\"},\"streamHandle\":77}",
                b"",
              ),
            )
          }
        }
        "stream.read_all" =>
          Ok(
            mock_host_response(
              "{\"ok\":true}",
              encode_utf8("streamed-body"),
            ),
          )
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let found_key : Ref[String?] = { val: None, }
  let found_size : Ref[Int64] = { val: 0L, }
  let found_etag : Ref[String?] = { val: None, }
  let found_ct : Ref[String?] = { val: None, }
  let found_custom : Ref[String?] = { val: None, }
  let body_text : Ref[String?] = { val: None, }
  let missing_ok : Ref[Bool] = { val: false, }
  let ranged_ok : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let bucket = r2(env, "BUCKET")
    let got = bucket.get_stream("hello.txt") catch { _ => None }
    match got {
      Some(obj) => {
        found_key.val = Some(obj.key)
        found_size.val = obj.size
        found_etag.val = Some(obj.etag)
        found_ct.val = obj.content_type
        if obj.custom_metadata.length() == 1 {
          let (k, v) = obj.custom_metadata[0]
          found_custom.val = Some(k + "=" + v)
        }
        let bytes = obj.body.read_all() catch { _ => b"" }
        body_text.val = Some(@runtime.decode_utf8_lossy(bytes))
      }
      None => ()
    }
    let missing = bucket.get_stream("missing") catch { _ => Some(
      {
        key: "",
        size: 0L,
        etag: "",
        content_type: None,
        custom_metadata: [],
        body: @http.ReadableStream::from_handle(0),
      },
    ) }
    missing_ok.val = match missing {
      None => true
      Some(_) => false
    }
    let ranged = bucket.get_stream(
      "hello.txt",
      range_offset=5L,
      range_length=10L,
      only_if_etag="abc",
    ) catch { _ => None }
    ranged_ok.val = ranged is Some(_)
  })
  assert_eq(found_key.val, Some("hello.txt"))
  assert_eq(found_size.val, 13L)
  assert_eq(found_etag.val, Some("abc"))
  assert_eq(found_ct.val, Some("text/plain"))
  assert_eq(found_custom.val, Some("author=jane"))
  assert_eq(body_text.val, Some("streamed-body"))
  assert_eq(missing_ok.val, true)
  assert_eq(ranged_ok.val, true)
  assert_eq(get_metas.val.length(), 3)
  assert_eq(get_metas.val[2].contains("\"rangeOffset\":5"), true)
  assert_eq(get_metas.val[2].contains("\"rangeLength\":10"), true)
  assert_eq(get_metas.val[2].contains("\"onlyIfEtag\":\"abc\""), true)
  @runtime.reset_runtime_for_test()
}

///|
test "r2 put_stream supports buffered and handle-backed streams on wasm" {
  @runtime.reset_runtime_for_test()
  let metas : Ref[Array[String]] = { val: [], }
  let bodies : Ref[Array[Bytes]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, body) {
      match op {
        "r2.put_stream" => {
          metas.val.push(meta)
          bodies.val.push(body)
          let key = if meta.contains("\"key\":\"new.txt\"") {
            "new.txt"
          } else {
            "copy.txt"
          }
          Ok(
            mock_host_response(
              "{\"key\":\"" +
              key +
              "\",\"size\":5,\"etag\":\"etag-s\",\"contentType\":\"text/plain\",\"customMetadata\":{\"author\":\"me\"}}",
              b"",
            ),
          )
        }
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let meta1_key : Ref[String?] = { val: None, }
  let meta1_size : Ref[Int64] = { val: 0L, }
  let meta1_etag : Ref[String?] = { val: None, }
  let meta1_ct : Ref[String?] = { val: None, }
  let meta1_custom : Ref[String?] = { val: None, }
  let meta2_key : Ref[String?] = { val: None, }
  @runtime.run_async_for_test(async fn() noraise {
    let env = @runtime.Env::new()
    let bucket = r2(env, "BUCKET")
    let buffered = @http.ReadableStream::from_bytes(encode_utf8("hello"))
    let meta1 = bucket.put_stream(
      "new.txt",
      buffered,
      content_type="text/plain",
      custom_metadata=[("author", "me")],
    ) catch {
      _ => {
        key: "",
        size: 0L,
        etag: "",
        content_type: None,
        custom_metadata: [],
      }
    }
    meta1_key.val = Some(meta1.key)
    meta1_size.val = meta1.size
    meta1_etag.val = Some(meta1.etag)
    meta1_ct.val = meta1.content_type
    if meta1.custom_metadata.length() == 1 {
      let (k, v) = meta1.custom_metadata[0]
      meta1_custom.val = Some(k + "=" + v)
    }
    let handle_stream = @http.ReadableStream::from_handle(42)
    let meta2 = bucket.put_stream(
      "copy.txt",
      handle_stream,
      content_type="text/plain",
      custom_metadata=[("author", "me")],
    ) catch {
      _ => {
        key: "",
        size: 0L,
        etag: "",
        content_type: None,
        custom_metadata: [],
      }
    }
    meta2_key.val = Some(meta2.key)
  })
  assert_eq(meta1_key.val, Some("new.txt"))
  assert_eq(meta1_size.val, 5L)
  assert_eq(meta1_etag.val, Some("etag-s"))
  assert_eq(meta1_ct.val, Some("text/plain"))
  assert_eq(meta1_custom.val, Some("author=me"))
  assert_eq(meta2_key.val, Some("copy.txt"))
  assert_eq(metas.val.length(), 2)
  assert_eq(metas.val[0].contains("\"contentType\":\"text/plain\""), true)
  assert_eq(metas.val[0].contains("\"customMetadata\":{\"author\":\"me\"}"), true)
  assert_eq(metas.val[0].contains("streamHandle"), false)
  assert_eq(bodies.val[0].length(), 5)
  assert_eq(@runtime.decode_utf8_lossy(bodies.val[0]), "hello")
  assert_eq(metas.val[1].contains("\"streamHandle\":42"), true)
  assert_eq(bodies.val[1].length(), 0)
  @runtime.reset_runtime_for_test()
}

///|
test "fetch_stream returns metadata and body handle on wasm" {
  @runtime.reset_runtime_for_test()
  let metas : Ref[Array[String]] = { val: [], }
  let stream_ops : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      match op {
        "fetch" => {
          metas.val.push(meta)
          if meta.contains("\"url\":\"https://example.com/empty\"") {
            Ok(
              mock_host_response(
                "{\"status\":204,\"url\":\"https://example.com/empty\",\"redirected\":false,\"headers\":[],\"streamHandle\":0}",
                b"",
              ),
            )
          } else {
            Ok(
              mock_host_response(
                "{\"status\":200,\"url\":\"https://example.com/final\",\"redirected\":true,\"headers\":[[\"content-type\",\"text/plain\"],[\"x-test\",\"yes\"]],\"streamHandle\":31}",
                b"",
              ),
            )
          }
        }
        "stream.read_all" => {
          stream_ops.val.push(op)
          Ok(mock_host_response("{\"ok\":true}", encode_utf8("streamed-fetch")))
        }
        "stream.cancel" => {
          stream_ops.val.push(op)
          Ok(mock_host_response("{\"ok\":true}", b""))
        }
        _ => Ok(mock_host_response("{}", b""))
      }
    }),
  )
  let status : Ref[Int32] = { val: 0, }
  let url : Ref[String] = { val: "", }
  let redirected : Ref[Bool] = { val: false, }
  let ok_flag : Ref[Bool] = { val: false, }
  let header_ct : Ref[String?] = { val: None, }
  let header_missing : Ref[String?] = { val: Some("x"), }
  let text_val : Ref[String?] = { val: None, }
  let empty_text : Ref[String?] = { val: None, }
  let canceled : Ref[Bool] = { val: false, }
  @runtime.run_async_for_test(async fn() noraise {
    let resp = fetch_stream(
      "https://example.com/start",
      timeout_ms=50,
      redirect="manual",
    ) catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_handle(0),
      }
    }
    status.val = resp.status
    url.val = resp.url
    redirected.val = resp.redirected
    ok_flag.val = resp.ok()
    header_ct.val = resp.header("content-type")
    header_missing.val = resp.header("missing")
    text_val.val = Some(resp.text() catch { _ => "" })
    let empty_resp = fetch_stream("https://example.com/empty") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_handle(0),
      }
    }
    empty_text.val = Some(empty_resp.text() catch { _ => "" })
    let cancel_resp = fetch_stream("https://example.com/start") catch {
      _ => {
        status: 0,
        url: "",
        redirected: false,
        headers: @http.Headers::new(),
        body: @http.ReadableStream::from_handle(0),
      }
    }
    cancel_resp.cancel() catch { _ => () }
    canceled.val = true
  })
  assert_eq(status.val, 200)
  assert_eq(url.val, "https://example.com/final")
  assert_eq(redirected.val, true)
  assert_eq(ok_flag.val, true)
  assert_eq(header_ct.val, Some("text/plain"))
  assert_eq(header_missing.val, None)
  assert_eq(text_val.val, Some("streamed-fetch"))
  assert_eq(empty_text.val, Some(""))
  assert_eq(canceled.val, true)
  assert_eq(metas.val.length(), 3)
  assert_eq(metas.val[0].contains("\"streamResponse\":true"), true)
  assert_eq(metas.val[0].contains("\"timeoutMs\":50"), true)
  assert_eq(metas.val[0].contains("\"redirect\":\"manual\""), true)
  assert_eq(stream_ops.val.length(), 2)
  assert_eq(stream_ops.val[0], "stream.read_all")
  assert_eq(stream_ops.val[1], "stream.cancel")
  @runtime.reset_runtime_for_test()
}

///|
test "structured logging emits core.log with levels and optional data on wasm" {
  @runtime.reset_runtime_for_test()
  let ops : Ref[Array[String]] = { val: [], }
  let metas : Ref[Array[String]] = { val: [], }
  @runtime.set_mock_host(
    Some(fn(op, meta, _body) {
      ops.val.push(op)
      metas.val.push(meta)
      Ok(mock_host_response("{\"ok\":true}", b""))
    }),
  )
  @runtime.log_info("hello")
  @runtime.log_info(
    "with-data",
    data=Json::object(Map([("n", Json::number(3.0))])),
  )
  @runtime.log_warn("warned")
  @runtime.log_error("failed", data=Json::string("boom"))
  assert_eq(ops.val.length(), 4)
  assert_eq(ops.val[0], "core.log")
  assert_eq(ops.val[1], "core.log")
  assert_eq(ops.val[2], "core.log")
  assert_eq(ops.val[3], "core.log")
  assert_eq(metas.val[0].contains("\"level\":\"info\""), true)
  assert_eq(metas.val[0].contains("\"event\":\"hello\""), true)
  assert_eq(metas.val[0].contains("\"data\""), false)
  assert_eq(metas.val[1].contains("\"data\":{\"n\":3}"), true)
  assert_eq(metas.val[2].contains("\"level\":\"warn\""), true)
  assert_eq(metas.val[2].contains("\"event\":\"warned\""), true)
  assert_eq(metas.val[3].contains("\"level\":\"error\""), true)
  assert_eq(metas.val[3].contains("\"data\":\"boom\""), true)
  // Logging is infallible: a failing host transport must be swallowed.
  @runtime.set_mock_host(
    Some(fn(_op, _meta, _body) { Err("log transport failed") }),
  )
  @runtime.log_error("still-safe")
  @runtime.reset_runtime_for_test()
}
