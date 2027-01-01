///|
fn d1_meta_json(m : @cf_sys.D1Meta) -> Json {
  {
    "duration": m.duration,
    "size_after": m.size_after,
    "rows_read": m.rows_read,
    "rows_written": m.rows_written,
    "last_row_id": m.last_row_id,
    "changed_db": m.changed_db,
    "changes": m.changes,
  }
}

///|
fn d1_result_json(r : @cf_sys.D1Result) -> Json {
  {
    "results": Json::array(r.results.map(fn(row) { @cf_sys.js_to_json_lossy(row) })),
    "success": r.success,
    "meta": d1_meta_json(r.meta),
  }
}

///|
fn kv_list_json(l : @cf_sys.KVNamespaceListResult) -> Json {
  let keys : Array[Json] = l.keys.map(fn(k) {
    let obj : Map[String, Json] = Map([])
    obj.set("name", Json::string(k.name))
    match k.expiration {
      Some(exp) => obj.set("expiration", Json::number(exp))
      None => ()
    }
    match k.metadata {
      Some(meta) => obj.set("metadata", @cf_sys.js_to_json_lossy(meta))
      None => ()
    }
    Json::object(obj)
  })
  { "list_complete": l.list_complete, "keys": Json::array(keys) }
}

///|
fn vectorize_matches_json(m : @cf_sys.VectorizeMatches) -> Json {
  let matches : Array[Json] = m.matches.map(fn(x) {
    { "id": x.id, "score": x.score }
  })
  { "matches": Json::array(matches), "count": m.count }
}

///|
/// Demonstrates auto-generated `@cf_sys` v2 bindings running natively on V8 (`--target js`).
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @workers.ExecutionContext,
) -> @http.Response raise Error {
  let raw_env = env.env()
  match req.url.pathname {
    "/tracing" => {
      let tr = @cf_sys.tracing()
      let has_active = tr.get_active_span() is Some(_)
      let span = tr.start_span("moonflare.cf_sys.demo")
      let _ = span
        .set_attr("service.name", "moonflare")
        .set_attr("http.status_code", 200)
        .set_attr("cache.hit", true)
        .set_attr("tags", ["edge", "moonbit"])
        .set_attributes(
          @cf_sys.json_to_js({ "demo.count": 42, "demo.ok": true }),
        )
        .update_name("moonflare.cf_sys.traced")
        .set_status({
          code: Ok,
          message: Some("completed"),
        })
      let is_traced = span.is_traced()
      let span_ctx = span.span_context()
      span.end()
      @http.Response::json({
        "has_active_span": has_active,
        "is_traced": is_traced,
        "trace_id_len": span_ctx.trace_id.length(),
        "span_id_len": span_ctx.span_id.length(),
      })
    }
    "/tracing-enter" => {
      let tr = @cf_sys.tracing()
      let kv = env.demo_kv()
      let sync_val = tr.enter_span("moonflare.enter.sync", (span) => {
        let _ = span.set_attr("mode", "sync")
        let inside_active = tr.get_active_span() is Some(_)
        if inside_active {
          "sync-active"
        } else {
          "sync-ok"
        }
      })
      let sync_err_caught = try {
        let _ : Int = tr.enter_span("moonflare.enter.sync_err", (_span) => {
          fail("sync boom")
        })
        false
      } catch {
        _ => true
      }
      let async_val = tr.enter_span_async("moonflare.enter.async", async fn(
        span,
      ) {
        let _ = span.set_attr("mode", "async")
        kv.put_text("enter-span-key", "enter-span-val")
        kv.get_text("enter-span-key").unwrap_or("")
      })
      let async_err_caught = try {
        let _ : Int = tr.enter_span_async("moonflare.enter.async_err", async fn(
          _span,
        ) {
          let _ = kv.get_text("enter-span-key")
          fail("async boom")
        })
        false
      } catch {
        _ => true
      }
      let manual_span = tr.start_span("moonflare.with_active")
      let with_sync = tr.with_active_span(manual_span, fn() { "with-sync-ok" })
      let with_async = tr.with_active_span_async(manual_span, async fn() {
        kv.get_text("enter-span-key").unwrap_or("")
      })
      manual_span.end()
      @http.Response::json({
        "sync_val": sync_val,
        "sync_err_caught": sync_err_caught,
        "async_val": async_val,
        "async_err_caught": async_err_caught,
        "with_sync": with_sync,
        "with_async": with_async,
      })
    }
    "/kv" => {
      let kv = env.demo_kv()
      kv.put_text("greeting", "hello from cf_sys")
      let text_val = kv.get_text("greeting")
      kv.put_text(
        "cfg",
        "{\"mode\":\"auto\",\"n\":7}",
        options=@cf_sys.KVNamespacePutOptions::new(
          expiration_ttl=3600.0,
          metadata={ "version": 1 },
        ),
      )
      let json_val = kv.get_json("cfg")
      let with_meta = kv.get_with_metadata(
        @cf_sys.js_from_string("cfg"),
        options=@cf_sys.js_from_string("json"),
      )
      let listed = kv.list(
        options=@cf_sys.KVNamespaceListOptions::new(prefix="g", limit=10.0),
      )
      kv.delete("greeting")
      let after_del = kv.get_text("greeting")
      @http.Response::json({
        "text": text_val.map(Json::string).unwrap_or(Json::null()),
        "json": json_val.unwrap_or(Json::null()),
        "with_meta": @cf_sys.js_to_json_lossy(with_meta),
        "listed": kv_list_json(listed),
        "deleted": after_del is None,
      })
    }
    "/kv-ergonomic" => {
      let kv = env.demo_kv()
      let binary = b"\x00\x01\xffhello\xfe\x00"
      kv.put_bytes("ergo-bin", binary)
      let got_bytes = kv.get_bytes("ergo-bin")
      let bytes_ok = match got_bytes {
        Some(b) => b == binary
        None => false
      }
      let doc : Map[String, Json] = { "mode": "typed", "count": 42 }
      kv.put_value("ergo-typed", doc)
      let loaded : Map[String, Json]? = kv.get_as("ergo-typed")
      let typed_ok = match loaded {
        Some(m) =>
          match (m.get("mode"), m.get("count")) {
            (Some(String(s)), Some(Number(n, ..))) => s == "typed" && n == 42.0
            _ => false
          }
        None => false
      }
      let listed = kv.list(
        options=@cf_sys.KVNamespaceListOptions::new(prefix="ergo-", limit=10.0),
      )
      let names = listed.keys.map(fn(k) { k.name })
      let listed_ok = listed.list_complete &&
        names.contains("ergo-bin") &&
        names.contains("ergo-typed")
      @http.Response::json({
        "bytes_ok": bytes_ok,
        "typed_ok": typed_ok,
        "listed": kv_list_json(listed),
        "listed_ok": listed_ok,
      })
    }
    "/bytes" => {
      let raw = b"\x00\x01\x7f\x80\xffhello\x00"
      let js = @cf_sys.js_from_bytes(raw)
      let back = @cf_sys.js_as_bytes(js)
      let roundtrip_ok = back == raw
      let non_binary_rejected = try {
        let _ = @cf_sys.js_as_bytes(@cf_sys.js_from_string("not-binary"))
        false
      } catch {
        _ => true
      }
      @http.Response::json({
        "roundtrip_ok": roundtrip_ok,
        "len": back.length(),
        "non_binary_rejected": non_binary_rejected,
      })
    }
    "/images" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let images = @cf_sys.ImagesBinding::from_env(raw_env, "IMAGES")
      let dummy_stream = @cf_sys.js_from_string("fake-png-stream")
      let info = images.info(
        @cf_sys.ReadableStream::from_js_value(dummy_stream),
      )
      let transformed = images
        .input(@cf_sys.ReadableStream::from_js_value(dummy_stream))
        .transform(
          @cf_sys.ImageTransform::new(width=320.0, fit=ScaleDown, rotate=Deg90),
        )
        .output(@cf_sys.ImageOutputOptions::new(format=Webp, quality=80.0))
      let ct = transformed.content_type()
      @http.Response::json({
        "info": @cf_sys.js_to_json_lossy(info),
        "content_type": ct,
      })
    }
    "/cache" => {
      let result = @cf_sys.cache().purge(
        @cf_sys.CachePurgeOptions::new(
          tags=["demo-tag"],
          purge_everything=false,
        ),
      )
      @http.Response::json({
        "success": result.success,
        "errors": Json::array(
          result.errors.map(fn(e) { @cf_sys.js_to_json_lossy(e) }),
        ),
      })
    }
    "/workflow" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let wf = @cf_sys.Workflow::from_env(raw_env, "DEMO_WORKFLOW")
      let created = wf.create(
        options=@cf_sys.WorkflowInstanceCreateOptions::new(
          id="wf-1",
          params={ "n": 1 },
        ),
      )
      let created_id = created.id()
      let existing = wf.get("wf-1")
      let existing_id = existing.id()
      let batch = wf.create_batch(
        @cf_sys.json_to_js({ "count": 2, "params": { "n": 2 } }),
      )
      let status = created.status()
      created.send_event_value(type_="tick", ({ "x": 5 } : Json))
      created.pause()
      created.resume_()
      created.restart(
        options=@cf_sys.WorkflowInstanceRestartOptions::new(
          from=@cf_sys.json_to_js({ "name": "step-1" }),
        ),
      )
      created.terminate(
        options=@cf_sys.WorkflowInstanceTerminateOptions::new(rollback=true),
      )
      @http.Response::json({
        "created_id": created_id,
        "existing_id": existing_id,
        "batch": @cf_sys.js_to_json_lossy(batch),
        "status": { "status": status.status.to_string() },
      })
    }
    "/secrets" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let secret = @cf_sys.SecretsStoreSecret::from_env(raw_env, "DEMO_SECRET")
      let value = secret.get()
      @http.Response::json({ "value": value })
    }
    "/pipeline" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let pipeline = @cf_sys.Pipeline::from_env(raw_env, "DEMO_PIPELINE")
      pipeline.send(@cf_sys.json_to_js([{ "event": "demo", "n": 1 }]))
      @http.Response::json({ "sent": true })
    }
    "/r2" => {
      let bucket = env.demo_r2()
      let _ = bucket.put_text("greeting", "hello r2")
      let _ = bucket.put_json("cfg", { "mode": "r2", "n": 2 })
      let text_val = bucket.get_text("greeting").unwrap_or("")
      let body_present = match bucket.get_object("greeting") {
        Some(body) => !@cf_sys.js_is_nullish(body.body().as_js_value())
        None => false
      }
      let json_val = bucket.get_json("cfg").unwrap_or(Json::null())
      let meta : Json = match bucket.head("greeting") {
        Some(obj) =>
          {
            "key": obj.key(),
            "size": obj.size(),
            "etag": obj.etag(),
            "http_etag": obj.http_etag(),
          }
        None => Json::null()
      }
      let listed = bucket.list()
      let listed_objs : Array[Json] = []
      for o in listed.objects {
        listed_objs.push({ "key": o.key() })
      }
      bucket.delete_key("greeting")
      let after_del = bucket.get_object("greeting") is None
      @http.Response::json({
        "text": text_val,
        "body_present": body_present,
        "json": json_val,
        "meta": meta,
        "listed": {
          "objects": Json::array(listed_objs),
          "truncated": listed.truncated,
        },
        "deleted": after_del,
      })
    }
    "/r2-stream" => {
      let bucket = env.demo_r2()
      let upload = @cf_sys.ReadableStream::from_bytes(b"stream-body-preserved")
      let cf_resp = @cf_sys.Response::new(body=upload.as_js_value())
      match cf_resp.body() {
        Some(cf_body) => {
          let bytes = cf_body.read_all()
          let _ = bucket.put_bytes("stream.txt", bytes)
          match bucket.get_object("stream.txt") {
            Some(obj) =>
              @http.Response::stream(obj.body(), content_type="text/plain")
            None => @http.Response::not_found()
          }
        }
        None => @http.Response::not_found()
      }
    }
    "/d1-e2e" => {
      let db = env.demo_db()
      let _ = db.exec("DROP TABLE IF EXISTS demo_e2e")
      let _ = db.exec(
        "CREATE TABLE demo_e2e (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL)",
      )
      let _ = db
        .prepare("INSERT INTO demo_e2e (name) VALUES (?)")
        .bind_params(["ada"])
        .run()
      let all = db.prepare("SELECT id, name FROM demo_e2e ORDER BY id").all()
      @http.Response::json({
        "rows": Json::array(
          all.results.map(fn(row) { @cf_sys.js_to_json_lossy(row) }),
        ),
        "success": all.success,
      })
    }
    "/parity-extensions" => {
      // 1. HeadersInit preserving duplicate Set-Cookie and repeated headers
      let dup_headers : Array[(String, String)] = [
        ("set-cookie", "s1=a; Path=/"),
        ("set-cookie", "s2=b; HttpOnly"),
        ("x-dup", "one"),
        ("x-dup", "two"),
      ]
      let dup_js = @cf_sys.headers_init_to_js(dup_headers)
      let h = @cf_sys.Headers::new(init=dup_js)
      let h_cookies = h.get_set_cookie()
      let resp = @cf_sys.Response::new(
        body=@cf_sys.js_from_string("ok"),
        init=@cf_sys.ResponseInit::new(status=200.0, headers=dup_headers),
      )
      let resp_cookies = resp.headers().get_set_cookie()
      let req = @cf_sys.Request::new(
        @cf_sys.js_from_string("https://demo.test/dup"),
        init=@cf_sys.RequestInit::new(method_="GET", headers=dup_headers),
      )
      let req_dup = req.headers().get("x-dup").unwrap_or("")

      // 2. Real workerd D1 BLOB binding via bind_typed and bind
      let db = env.demo_db()
      let _ = db.exec("DROP TABLE IF EXISTS demo_blobs")
      let _ = db.exec(
        "CREATE TABLE demo_blobs (id INTEGER PRIMARY KEY, n INTEGER, ts INTEGER, d REAL, s TEXT, b BLOB, flag INTEGER, z TEXT)",
      )
      let _ = db
        .prepare(
          "INSERT INTO demo_blobs (id, n, ts, d, s, b, flag, z) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        )
        .bind_typed([
          @cf_sys.SqlValue::from_int(1),
          @cf_sys.SqlValue::from_int(42),
          Int(1700000000000L),
          Real(3.5),
          Text("typed"),
          Blob(b"\x00\x01\x7f\x80\xff"),
          @cf_sys.SqlValue::from_bool(true),
          Null,
        ])
        .run()
      let _ = db
        .prepare("INSERT INTO demo_blobs (id, s, b) VALUES (?, ?, ?)")
        .bind([
          @cf_sys.js_from_int(2),
          @cf_sys.js_from_string("raw"),
          @cf_sys.js_from_bytes(b"\xde\xad\xbe\xef"),
        ])
        .run()
      let blob_rows = db
        .prepare(
          "SELECT id, n, ts, d, s, typeof(b) AS tb, hex(b) AS hb, flag, typeof(z) AS tz FROM demo_blobs ORDER BY id",
        )
        .all()

      // 3. Real workerd R2Bucket::list preserving typed R2Object checksums.md5 Bytes
      let bucket = env.demo_r2()
      let _ = bucket.put_bytes("checksum-probe.bin", b"\x00\x01\x02\x03")
      let listed = bucket.list(
        options=@cf_sys.R2ListOptions::new(prefix="checksum-probe"),
      )
      let md5_len = if listed.objects.length() > 0 {
        match listed.objects[0].checksums().md5() {
          Some(b) => b.length()
          None => 0
        }
      } else {
        0
      }

      @http.Response::json({
        "h_cookies": Json::array(h_cookies.map(fn(v) { Json::string(v) })),
        "resp_cookies": Json::array(resp_cookies.map(fn(v) { Json::string(v) })),
        "req_dup": req_dup,
        "blob_rows": Json::array(
          blob_rows.results.map(fn(row) { @cf_sys.js_to_json_lossy(row) }),
        ),
        "md5_len": md5_len,
      })
    }
    "/d1" => {
      let db = env.demo_db()
      let prepared = db.prepare("SELECT id FROM users WHERE name = ?")
      let bound = prepared.bind([@cf_sys.js_from_string("ada")])
      let all = bound.all()
      let first = bound.first()
      let run = bound.run()
      let raw = bound.raw()
      let batch = db.batch([bound, db.prepare("INSERT INTO log VALUES (1)")])
      let exec = db.exec("CREATE TABLE IF NOT EXISTS log (id INTEGER)")
      @http.Response::json({
        "all": d1_result_json(all),
        "first": if @cf_sys.js_is_nullish(first) {
          Json::null()
        } else {
          @cf_sys.js_to_json_lossy(first)
        },
        "run": d1_result_json(run),
        "raw": @cf_sys.js_to_json_lossy(raw),
        "batch": Json::array(batch.map(d1_result_json)),
        "exec": { "count": exec.count, "duration": exec.duration },
      })
    }
    "/fetcher" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let fetcher = @cf_sys.Fetcher::from_env(raw_env, "DEMO_FETCHER")
      let resp = fetcher.fetch(
        @cf_sys.js_from_string("https://demo.test/ping"),
        init=@cf_sys.RequestInit::new(method_="POST"),
      )
      let ok = !@cf_sys.js_is_nullish(resp.as_js_value())
      @http.Response::json({ "fetched": ok })
    }
    "/web" => {
      let headers = @cf_sys.Headers::from({ "x-init": "v1" })
      let init_value = headers.get("x-init").unwrap_or("")
      headers.set("x-alpha", "one")
      headers.append("x-alpha", "two")
      let alpha_value = headers.get("x-alpha").unwrap_or("")
      let all = headers.get_all("Set-Cookie")
      let has_before = headers.has("x-alpha")
      headers.delete("x-alpha")
      let has_after = headers.has("x-alpha")
      let cookies = headers.get_set_cookie()

      let req = @cf_sys.Request::new(
        @cf_sys.js_from_string("https://demo.test/api"),
        init=@cf_sys.RequestInit::new(
          method_="POST",
          headers={ "x-req": "yes" },
          body=@cf_sys.js_from_string("hi-body"),
        ),
      )
      let req_clone = req.clone()
      let req_method = req.method_()
      let req_url = req.url()
      let req_redirect = req.redirect()
      let req_header = req.headers().get("x-req").unwrap_or("")
      let req_text = req.text()
      let req_clone_text = req_clone.text()

      let resp = @cf_sys.Response::static_json(
        @cf_sys.json_to_js({ "hello": "world" }),
        maybe_init=@cf_sys.ResponseInit::new(
          status=201.0,
          headers={ "x-resp": "ok" },
        ).to_js_value(),
      )
      let resp_clone = resp.clone()
      let resp_status = resp.status()
      let resp_ok = resp.ok()
      let resp_header = resp.headers().get("x-resp").unwrap_or("")
      let resp_json = @cf_sys.js_to_json_lossy(resp.json())
      let resp_clone_text = resp_clone.text()

      let rnew = @cf_sys.Response::new(
        body=@cf_sys.js_from_string("plain-text"),
        init=@cf_sys.ResponseInit::new(
          status=200.0,
          status_text="OK",
          headers={ "content-type": "text/plain" },
        ),
      )
      let rnew_text = rnew.text()

      let redir = @cf_sys.Response::redirect(
        "https://demo.test/elsewhere",
        status=302.0,
      )
      let redir_status = redir.status()
      let redir_location = redir.headers().get("location").unwrap_or("")

      @http.Response::json({
        "init_value": init_value,
        "alpha_value": alpha_value,
        "all": Json::array(all.map(fn(v) { Json::string(v) })),
        "has_before": has_before,
        "has_after": has_after,
        "cookie_count": cookies.length(),
        "req_method": req_method,
        "req_url": req_url,
        "req_redirect": req_redirect,
        "req_header": req_header,
        "req_text": req_text,
        "req_clone_text": req_clone_text,
        "resp_status": resp_status,
        "resp_ok": resp_ok,
        "resp_header": resp_header,
        "resp_json": resp_json,
        "resp_clone_text": resp_clone_text,
        "rnew_text": rnew_text,
        "redir_status": redir_status,
        "redir_location": redir_location,
      })
    }
    "/fetch-target" => @http.Response::json({ "fetched": true })
    "/global-fetch" => {
      let resp = @cf_sys.fetch("http://example.com/fetch-target")
      let data = @cf_sys.js_to_json_lossy(resp.json())
      let req = @cf_sys.Request::new(
        @cf_sys.js_from_string("http://example.com/fetch-target"),
        init=@cf_sys.RequestInit::new(method_="GET"),
      )
      let resp2 = @cf_sys.fetch_request(req)
      let data2 = @cf_sys.js_to_json_lossy(resp2.json())
      @http.Response::json({ "resp": data, "resp2": data2 })
    }
    "/crypto" => {
      let c = @cf_sys.crypto()
      let uuid = c.random_uuid()
      let subtle = c.subtle()
      let data_resp = @cf_sys.Response::new(
        body=@cf_sys.js_from_string("hello crypto"),
      )
      let buf = data_resp.array_buffer()
      let d1 = subtle.digest(
        @cf_sys.js_from_string("SHA-256"),
        @cf_sys.js_from_bytes(buf),
      )
      let d2 = subtle.digest(
        @cf_sys.js_from_string("SHA-256"),
        @cf_sys.js_from_bytes(buf),
      )
      let same = subtle.timing_safe_equal(
        @cf_sys.js_from_bytes(d1),
        @cf_sys.js_from_bytes(d2),
      )
      @http.Response::json({
        "uuid": uuid,
        "uuid_len": uuid.length(),
        "digest_present": d1.length() == 32,
        "digest_same": same,
      })
    }
    "/caches" => {
      let storage = @cf_sys.caches()
      let default_present = !@cf_sys.js_is_nullish(
        storage.default_().as_js_value(),
      )
      let cache = storage.open("demo")
      let req = @cf_sys.Request::new(
        @cf_sys.js_from_string("https://demo.test/cached"),
      )
      let resp = @cf_sys.Response::static_json(
        @cf_sys.json_to_js({ "cached": true }),
        maybe_init=@cf_sys.ResponseInit::new(
          headers={ "cache-control": "public, max-age=60" },
        ).to_js_value(),
      )
      cache.put(req.as_js_value(), resp)
      let matched = match cache.match_(req.as_js_value()) {
        Some(r) => @cf_sys.js_to_json_lossy(r.json())
        None => Json::null()
      }
      let deleted = cache.delete(req.as_js_value())
      let after_none = cache.match_(req.as_js_value()) is None
      @http.Response::json({
        "default_present": default_present,
        "matched": matched,
        "deleted": deleted,
        "after_none": after_none,
      })
    }
    "/cache-url" => {
      let cache = @cf_sys.caches().open("demo-url")
      let url = "https://demo.test/cache-url"
      let response = @cf_sys.Response::static_json(
        @cf_sys.json_to_js({ "cached": "via-url" }),
        maybe_init=@cf_sys.ResponseInit::new(
          headers={ "cache-control": "public, max-age=60" },
        ).to_js_value(),
      )
      cache.put_url(url, response)
      let matched = match cache.match_url(url) {
        Some(r) => @cf_sys.js_to_json_lossy(r.json())
        None => Json::null()
      }
      let deleted = cache.delete_url(url)
      let after_none = cache.match_url(url) is None
      @http.Response::json({
        "matched": matched,
        "deleted": deleted,
        "after_none": after_none,
      })
    }
    "/ai" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let ai = @cf_sys.Ai::from_env(raw_env, "DEMO_AI")
      let log_id = ai.ai_gateway_log_id().unwrap_or("")
      let gw = ai.gateway("gw-1")
      let gw_present = !@cf_sys.js_is_nullish(gw.as_js_value())
      let run_res = ai.run(
        @cf_sys.js_from_string("model-x"),
        @cf_sys.json_to_js({ "prompt": "hi" }),
        options=@cf_sys.json_to_js({ "prefix": "p" }),
      )
      let models = ai.models(
        params=@cf_sys.AiModelsSearchParams::new(search="m"),
      )
      let md_val = ai.to_markdown(
        files=@cf_sys.json_to_js([{ "name": "doc", "blob": "x" }]),
        options=@cf_sys.json_to_js({ "extraHeaders": Json::empty_object() }),
      )
      let md = @cf_sys.await_promise(@cf_sys.JsPromise::from_js_value(md_val))
      @http.Response::json({
        "log_id": log_id,
        "gw_present": gw_present,
        "run": @cf_sys.js_to_json_lossy(run_res),
        "models": Json::array(models.map(fn(m) { { "id": m.id } })),
        "markdown": @cf_sys.js_to_json_lossy(md),
      })
    }
    "/vectorize" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let v = @cf_sys.Vectorize::from_env(raw_env, "DEMO_VECTORIZE")
      let desc = v.describe()
      let opts = @cf_sys.VectorizeQueryOptions::new(
        top_k=5.0,
        namespace_="demo",
        return_values=true,
        return_metadata="all",
        filter={ "kind": "doc" },
      )
      let query_res = v.query([0.1, 0.2], options=opts)
      let qby = v.query_by_id("vec-1", options=opts)
      let vectors : Array[@cf_sys.VectorizeVector] = [
        { id: "vec-1", values: [0.1], namespace_: None, metadata: None },
      ]
      let ins = v.insert(vectors)
      let ups = v.upsert(vectors)
      let del = v.delete_by_ids(["vec-1", "vec-2"])
      let got = v.get_by_ids(["vec-1"])
      @http.Response::json({
        "describe": {
          "vectorCount": desc.vector_count,
          "dimensions": desc.dimensions,
        },
        "query": vectorize_matches_json(query_res),
        "query_by_id": vectorize_matches_json(qby),
        "insert": { "mutationId": ins.mutation_id },
        "upsert": { "mutationId": ups.mutation_id },
        "delete": { "mutationId": del.mutation_id },
        "get": Json::array(got.map(fn(vec) { { "id": vec.id } })),
      })
    }
    "/queue" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let q = @cf_sys.Queue::from_env(raw_env, "DEMO_QUEUE")
      let sent = q.send_json(
        { "task": "a" },
        options=@cf_sys.QueueSendOptions::new(
          content_type=Json,
          delay_seconds=3.0,
        ),
      )
      let batch = q.send_batch_values(
        ["b"],
        options=@cf_sys.QueueSendBatchOptions::new(delay_seconds=1.0),
      )
      @http.Response::json({
        "sent": { "metadata": @cf_sys.js_to_json_lossy(sent.metadata) },
        "batch": { "metadata": @cf_sys.js_to_json_lossy(batch.metadata) },
      })
    }
    "/hyperdrive" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let hd = @cf_sys.Hyperdrive::from_env(raw_env, "DEMO_HYPERDRIVE")
      let socket = hd.connect()
      @http.Response::json({
        "connection_string": hd.connection_string(),
        "host": hd.host(),
        "ip": hd.ip(),
        "port": hd.port(),
        "user": hd.user(),
        "password": hd.password(),
        "database": hd.database(),
        "connected": !@cf_sys.js_is_nullish(socket.as_js_value()),
      })
    }
    "/analytics" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let ds = @cf_sys.AnalyticsEngineDataset::from_env(raw_env, "DEMO_ANALYTICS")
      ds.write_data_point(
        event=@cf_sys.AnalyticsEngineDataPoint::new(
          indexes=["idx-1"],
          doubles=[1.5, 2.5],
          blobs=["blob-1"],
        ),
      )
      @http.Response::json({ "written": true })
    }
    "/ratelimit" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let rl = @cf_sys.RateLimit::from_env(raw_env, "DEMO_RATELIMIT")
      let res = rl.limit(@cf_sys.RateLimitOptions::new(key="user-1", delta=1.0))
      @http.Response::json({ "success": res.success })
    }
    "/dispatch" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let ns = @cf_sys.DispatchNamespace::from_env(raw_env, "DEMO_DISPATCH")
      let fetcher = ns.get(
        "worker-a",
        args=@cf_sys.json_to_js({ "x": "1" }),
        options=@cf_sys.json_to_js({ "limits": { "cpuMs": 10 } }),
      )
      let resp = fetcher.fetch(
        @cf_sys.js_from_string("https://worker.test/hello"),
      )
      @http.Response::json({
        "fetched": !@cf_sys.js_is_nullish(resp.as_js_value()),
      })
    }
    "/email" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let mailer = @cf_sys.SendEmail::from_env(raw_env, "DEMO_EMAIL")
      let res = mailer.send_email(
        ({
          "from": "a@example.com",
          "to": "b@example.com",
          "subject": "Hi",
          "text": "hello",
        } : Json),
      )
      @http.Response::json({ "messageId": res.message_id })
    }
    "/container" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let c = @cf_sys.Container::from_env(raw_env, "DEMO_CONTAINER")
      c.start(
        options=@cf_sys.json_to_js({ "image": "img:1", "enableInternet": false }),
      )
      c.monitor()
      c.signal(15.0)
      let tcp = c.get_tcp_port(8080.0)
      let tcp_resp = tcp.fetch(
        @cf_sys.js_from_string("https://container.test/"),
      )
      c.set_inactivity_timeout(5000L)
      let exec_out = c.exec(
        ["echo", "hi"],
        options=@cf_sys.json_to_js({ "cwd": "/app" }),
      )
      let exec_json = @cf_sys.js_to_json_lossy(exec_out.as_js_value())
      let inspected : Json = match c.inspect() {
        Some(info) => {
          let labels_obj : Map[String, Json] = Map([])
          for k, v in info.labels {
            labels_obj.set(k, Json::string(v))
          }
          { "image": info.image, "labels": Json::object(labels_obj) }
        }
        None => Json::null()
      }
      c.destroy(error=@cf_sys.js_from_string("done"))
      let images_obj : Map[String, Json] = Map([])
      for k, v in c.images() {
        images_obj.set(k, Json::string(v))
      }
      @http.Response::json({
        "tcp_ok": !@cf_sys.js_is_nullish(tcp_resp.as_js_value()),
        "exec": exec_json,
        "inspect": inspected,
        "running": c.running(),
        "images": Json::object(images_obj),
      })
    }
    "/worker-loader" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let loader = @cf_sys.WorkerLoader::from_env(raw_env, "DEMO_WORKER_LOADER")
      let loaded = loader.load(
        @cf_sys.json_to_js({
          "compatibilityDate": "2024-01-01",
          "mainModule": "index.js",
          "modules": { "index.js": "export default {}" },
        }),
      )
      let got = loader.get(Some("named"), fn() {
        @cf_sys.js_from_string("worker-code")
      })
      @http.Response::json({
        "loaded": @cf_sys.js_to_json_lossy(loaded.as_js_value()),
        "got": @cf_sys.js_to_json_lossy(got.as_js_value()),
      })
    }
    "/email-message" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let mailer = @cf_sys.SendEmail::from_env(raw_env, "DEMO_EMAIL")
      let msg = @cf_sys.EmailMessage::new(
        "from@example.com",
        "to@example.com",
        "From: from@example.com\r\nTo: to@example.com\r\nSubject: Hello\r\n\r\nBody text",
      )
      let from_val = msg.from()
      let to_val = msg.to()
      let _raw_stream = msg.raw()
      let res = mailer.send_email(msg)
      @http.Response::json({
        "from": from_val,
        "to": to_val,
        "messageId": res.message_id,
      })
    }
    "/browser-run" => {
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let browser = @cf_sys.BrowserRun::from_env(raw_env, "DEMO_BROWSER")
      let fetched = browser.fetch(
        @cf_sys.js_from_string("https://example.com/"),
      )
      let fetched_text = fetched.text()
      let shot = browser.quick_action(
        "screenshot",
        @cf_sys.json_to_js({ "url": "https://example.com" }),
      )
      let shot_ct = shot.headers().get("content-type").unwrap_or("")
      let acq = browser.acquire(
        options=@cf_sys.BrowserRunAcquireOptions::new(keep_alive=60000.0),
      )
      let limits = browser.limits()
      let closed = browser.close_session(acq.session_id)
      @http.Response::json({
        "fetched_text": fetched_text,
        "shot_ct": shot_ct,
        "session_id": acq.session_id,
        "max_sessions": limits.max_concurrent_sessions,
        "closed": { "status": closed.status.to_string() },
      })
    }
    "/cf-1-2-bindings" => {
      // 1. AiSearchNamespace + AiSearchInstance + Items + Jobs
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let ai_ns = @cf_sys.AiSearchNamespace::from_env(
        raw_env,
        "DEMO_AI_SEARCH_NS",
      )
      let ai_inst = ai_ns.get("docs")
      let ai_search_res = ai_inst.search_query("moonbit workers")
      let ai_item = ai_inst.items().get("item-1")
      let ai_item_info = ai_item.info()
      let ai_job = ai_inst.jobs().create(
        params=@cf_sys.AiSearchCreateJobParams::new(description="reindex"),
      )

      // 2. AgentMemoryNamespace + AgentMemoryProfile
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let mem_ns = @cf_sys.AgentMemoryNamespace::from_env(
        raw_env,
        "DEMO_AGENT_MEMORY",
      )
      let profile = mem_ns.get_profile("user-42")
      let remembered = profile.remember(
        @cf_sys.AgentMemoryIncomingMemory::new(content="Prefers MoonBit"),
      )
      let recalled = profile.recall(
        "language",
        options=@cf_sys.AgentMemoryRecallOptions::new(
          thinking_level=Low,
          response_length=Short,
        ),
      )

      // 3. AnalyticsSQLBinding
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let sql = @cf_sys.AnalyticsSQLBinding::from_env(
        raw_env,
        "DEMO_ANALYTICS_SQL",
      )
      let sql_res = sql.query_sql("SELECT count() AS c FROM events")

      // 4. Artifacts + ArtifactsRepo
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let artifacts = @cf_sys.Artifacts::from_env(raw_env, "DEMO_ARTIFACTS")
      let repo = artifacts.get("my-repo")
      let repo_info = repo.info()
      let token = repo.create_token(scope="read", ttl=300.0)

      // 5. Flagship
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let flags = @cf_sys.Flagship::from_env(raw_env, "DEMO_FLAGSHIP")
      let flag_on = flags.get_boolean_value("new-ui", false)
      let flag_str = flags.get_string_value("theme", "light")

      // 6. MediaBinding
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let media = @cf_sys.MediaBinding::from_env(raw_env, "DEMO_MEDIA")
      let input_stream = @cf_sys.ReadableStream::from_bytes(b"mp4bytes")
      let media_res = media
        .input(input_stream)
        .transform(
          transform=@cf_sys.MediaTransformationInputOptions::new(
            fit=Cover,
            width=320.0,
          ),
        )
        .output(
          output=@cf_sys.MediaTransformationOutputOptions::new(
            mode=Frame,
            format=Jpg,
          ),
        )
      let media_ct = media_res.content_type()

      // 7. OidcTokenBinding
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let oidc = @cf_sys.OidcTokenBinding::from_env(raw_env, "DEMO_OIDC")
      let oidc_jwt = oidc.get_token()

      // 8. RealtimeKitBinding + RealtimeKitMeeting
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let rtk = @cf_sys.RealtimeKitBinding::from_env(raw_env, "DEMO_RTK")
      let meeting = rtk.create_meeting(
        options=@cf_sys.RealtimeKitCreateMeetingOptions::new(title="Standup"),
      )
      let meeting_id = meeting.id()
      let participant = meeting.add_participant(
        @cf_sys.RealtimeKitAddParticipantOptions::new(
          custom_participant_id="u-1",
          preset_name="host",
          name="Jeremy",
        ),
      )

      // 9. WorkerVersionMetadata
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let ver = @cf_sys.WorkerVersionMetadata::from_env(raw_env, "DEMO_VERSION")
      let ver_id = ver.id()
      let ver_tag = ver.tag()
      let ver_ts = ver.timestamp()

      // 10. K2Producer
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let k2 = @cf_sys.K2Producer::from_env(raw_env, "DEMO_K2")
      let k2_res = k2.send(
        @cf_sys.js_array_from_values([
          @cf_sys.K2Record::new(
            content=@cf_sys.js_from_bytes(b"hello-k2"),
            headers={ "x-key": "v1" },
          ).to_js_value(),
        ]),
      )

      // 11. OtlpIngester
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let otlp = @cf_sys.OtlpIngester::from_env(raw_env, "DEMO_OTLP")
      let otlp_resp = otlp.ingest(
        @cf_sys.js_from_bytes(b"\x0a\x00"),
        options=@cf_sys.OtlpIngestOptions::new(
          content_type=Protobuf,
        ),
      )
      let otlp_status = otlp_resp.status()

      // 12. FederatedCredentialBinding & AwsCredentialBinding
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let fed = @cf_sys.FederatedCredentialBinding::from_env(
        raw_env,
        "DEMO_FED",
      )
      let fed_resp = fed.fetch(
        @cf_sys.js_from_string("https://api.anthropic.com/v1/messages"),
      )
      let fed_status = fed_resp.status()
      // moonflare-lint-ignore unknown-binding -- injected in worker.test.ts
      let aws = @cf_sys.AwsCredentialBinding::from_env(raw_env, "DEMO_AWS")
      let aws_resp = aws.handle_response(
        @cf_sys.AwsCredentialBindingRequest::new(
          method_="GET",
          protocol="https:",
          hostname="s3.us-east-1.amazonaws.com",
          path="/bucket/key",
          headers={ "host": "s3.us-east-1.amazonaws.com" },
        ),
      )
      let aws_status = aws_resp.status_code()

      @http.Response::json({
        "ai_search": @cf_sys.js_to_json_lossy(ai_search_res),
        "ai_item": {
          "id": ai_item_info.id,
          "status": ai_item_info.status.to_string(),
        },
        "ai_job_id": ai_job.id,
        "memory_id": remembered.id,
        "recall_answer": recalled.answer,
        "sql_rows": sql_res.rows,
        "repo_name": repo_info.name,
        "token_id": token.id,
        "flag_on": flag_on,
        "flag_str": flag_str,
        "media_ct": media_ct,
        "oidc_jwt": oidc_jwt,
        "meeting_id": meeting_id,
        "participant_token": participant.token,
        "version": "\{ver_id}:\{ver_tag}:\{ver_ts}",
        "k2_ok": k2_res.success,
        "otlp_status": otlp_status,
        "fed_status": fed_status,
        "aws_status": aws_status,
      })
    }
    "/workers-builtins" => {
      // 1. Top-level wait_until without ctx.
      let kv = env.demo_kv()
      @cf_sys.wait_until(async fn() noraise {
        @workers.sleep_ms(10) catch {
          _ => ()
        }
        let handle_ok = try {
          let (readable, writer) = @http.create_stream_pair()
          writer.close()
          readable.cancel()
          true
        } catch {
          _ => false
        }
        let marker = if handle_ok { "done-cf-handle" } else { "handle-closed" }
        kv.put_text("cf-wait-until", marker) catch {
          _ => ()
        }
      })
      @workers.wait_until(async fn() noraise {
        @workers.sleep_ms(10) catch {
          _ => ()
        }
        kv.put_text("rt-wait-until", "done-rt") catch {
          _ => ()
        }
      })

      // 2. with_env + with_env_async + @cf_sys.env()
      let custom_env = @cf_sys.js_object_new()
      @cf_sys.js_object_set(
        custom_env,
        "GREETING",
        @cf_sys.js_from_string("from-with-env"),
      )
      @cf_sys.js_object_set(custom_env, "CUSTOM_KV", kv.as_js_value())
      let sync_env_val = @cf_sys.with_env(custom_env, () => {
        @cf_sys.js_as_string(@cf_sys.js_object_get(@cf_sys.env(), "GREETING"))
      })
      let async_env_val = @cf_sys.with_env_async(custom_env, async fn() {
        // moonflare-lint-ignore unknown-binding -- injected via synthetic custom_env above
        let scoped_kv = @cf_sys.KVNamespace::from_env(
          @cf_sys.env(),
          "CUSTOM_KV",
        )
        scoped_kv.put_text("scoped-key", "scoped-val")
        let after_await = @cf_sys.js_as_string(
          @cf_sys.js_object_get(@cf_sys.env(), "GREETING"),
        )
        let got = scoped_kv.get_text("scoped-key").unwrap_or("")
        "\{after_await}:\{got}"
      })

      // 3. with_exports + with_env_and_exports
      let custom_exports = @cf_sys.js_object_new()
      @cf_sys.js_object_set(
        custom_exports,
        "TAG",
        @cf_sys.js_from_string("exp-tag"),
      )
      let exports_val = @cf_sys.with_exports(custom_exports, () => {
        @cf_sys.js_as_string(@cf_sys.js_object_get(@cf_sys.exports(), "TAG"))
      })
      let both_val = @cf_sys.with_env_and_exports(
        custom_env,
        custom_exports,
        () => {
          let e = @cf_sys.js_as_string(
            @cf_sys.js_object_get(@cf_sys.env(), "GREETING"),
          )
          let x = @cf_sys.js_as_string(
            @cf_sys.js_object_get(@cf_sys.exports(), "TAG"),
          )
          "\{e}|\{x}"
        },
      )

      // 4. RpcStub interop (new, dup, call, dispose)
      let raw_target = @cf_sys.EnvLike::get_binding_js(
        raw_env,
        "DEMO_RPC_TARGET",
      )
      let is_target = @cf_sys.RpcTarget::is_instance(raw_target)
      let stub = @cf_sys.RpcStub::new(raw_target)
      let duped = stub.dup()
      let rpc_res = @cf_sys.js_as_string(
        duped.call("ping", args=[@cf_sys.js_from_string("moonflare")]),
      )
      duped.dispose()
      stub.dispose()
      @cf_sys.RpcTarget::from_js_value(raw_target).dispose()

      @http.Response::json({
        "sync_env": sync_env_val,
        "async_env": async_env_val,
        "exports_val": exports_val,
        "both_val": both_val,
        "is_target": is_target,
        "rpc_res": rpc_res,
      })
    }
    _ => @http.Response::not_found()
  }
}
