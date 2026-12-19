///|
/// Demonstrates auto-generated `@cf_sys` bindings running identically on
/// `--target js` and `--target wasm-gc` (via direct `externref` + `wasm:js-string`
/// + a single shared Promise -> CPS trampoline).
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match req.url.pathname {
    "/tracing" => {
      let tr = @cf_sys.tracing()
      let has_active = match tr.get_active_span() {
        Some(_) => true
        None => false
      }
      let span = tr.start_span("moonflare.cf_sys.demo")
      let _ = span
        .set_attribute("service.name", "moonflare")
        .set_attribute("http.status_code", 200)
        .set_attribute("cache.hit", true)
        .set_attribute("tags", ["edge", "moonbit"])
        .set_attributes(
          Json::object(
            Map([
              ("demo.count", Json::number(42.0)),
              ("demo.ok", Json::boolean(true)),
            ]),
          ),
        )
        .update_name("moonflare.cf_sys.traced")
        .set_status({ code: @cf_sys.TracingSpanStatusCode::Ok, message: Some("completed") })
      let is_traced = span.is_traced()
      let span_ctx = span.span_context()
      span.end()
      let out : Map[String, Json] = Map([])
      out.set("has_active_span", Json::boolean(has_active))
      out.set("is_traced", Json::boolean(is_traced))
      out.set("trace_id_len", Json::number(span_ctx.trace_id.length().to_double()))
      out.set("span_id_len", Json::number(span_ctx.span_id.length().to_double()))
      @http.Response::json(Json::object(out))
    }
    "/tracing-enter" => {
      let tr = @cf_sys.tracing()
      let kv = @cf_sys.KVNamespace::from_env(env, "DEMO_KV")
      let sync_val = tr.enter_span("moonflare.enter.sync", (span) => {
        let _ = span.set_attribute("mode", "sync")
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
        let _ = span.set_attribute("mode", "async")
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
      let out : Map[String, Json] = Map([])
      out.set("sync_val", Json::string(sync_val))
      out.set("sync_err_caught", Json::boolean(sync_err_caught))
      out.set("async_val", Json::string(async_val))
      out.set("async_err_caught", Json::boolean(async_err_caught))
      out.set("with_sync", Json::string(with_sync))
      out.set("with_async", Json::string(with_async))
      @http.Response::json(Json::object(out))
    }
    "/kv" => {
      let kv = @cf_sys.KVNamespace::from_env(env, "DEMO_KV")
      kv.put_text("greeting", "hello from cf_sys")
      let text_val = kv.get_text("greeting")
      kv.put_text(
        "cfg",
        "{\"mode\":\"auto\",\"n\":7}",
        options=@cf_sys.KVNamespacePutOptions::new(
          expiration_ttl=3600.0,
          metadata=Json::object(Map([("version", Json::number(1.0))])),
        ),
      )
      let json_val = kv.get_json("cfg")
      let with_meta = kv.get_with_metadata_json("cfg")
      let listed = kv.list(
        options=@cf_sys.KVNamespaceListOptions::new(prefix="g", limit=10.0),
      )
      kv.delete("greeting")
      let after_del = kv.get_text("greeting")
      let out : Map[String, Json] = Map([])
      out.set(
        "text",
        match text_val {
          Some(s) => Json::string(s)
          None => Json::null()
        },
      )
      out.set(
        "json",
        match json_val {
          Some(j) => j
          None => Json::null()
        },
      )
      out.set("with_meta", with_meta)
      out.set("listed", ToJson::to_json(listed))
      out.set("deleted", Json::boolean(after_del is None))
      @http.Response::json(Json::object(out))
    }
    "/kv-ergonomic" => {
      let kv = @cf_sys.KVNamespace::from_env(env, "DEMO_KV")
      let binary = b"\x00\x01\xffhello\xfe\x00"
      kv.put_bytes("ergo-bin", binary)
      let got_bytes = kv.get_bytes("ergo-bin")
      let bytes_ok = match got_bytes {
        Some(b) => b == binary
        None => false
      }
      let doc : Map[String, Json] = Map([
        ("mode", Json::string("typed")),
        ("count", Json::number(42.0)),
      ])
      kv.put_value("ergo-typed", doc)
      let loaded : Map[String, Json]? = kv.get_as("ergo-typed")
      let typed_ok = match loaded {
        Some(m) =>
          match (m.get("mode"), m.get("count")) {
            (Some(String(s)), Some(Number(n, ..))) => s == "typed" &&
              n == 42.0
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
      let out : Map[String, Json] = Map([])
      out.set("bytes_ok", Json::boolean(bytes_ok))
      out.set("typed_ok", Json::boolean(typed_ok))
      out.set("listed", ToJson::to_json(listed))
      out.set("listed_ok", Json::boolean(listed_ok))
      @http.Response::json(Json::object(out))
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
      let out : Map[String, Json] = Map([])
      out.set("roundtrip_ok", Json::boolean(roundtrip_ok))
      out.set("len", Json::number(back.length().to_double()))
      out.set("non_binary_rejected", Json::boolean(non_binary_rejected))
      @http.Response::json(Json::object(out))
    }
    "/images" => {
      let images = @cf_sys.ImagesBinding::from_env(env, "IMAGES")
      let dummy_stream = @cf_sys.js_from_string("fake-png-stream")
      let info = images.info(dummy_stream)
      let transformed = images
        .input(dummy_stream)
        .transform(
          @cf_sys.ImageTransform::new(
            width=320.0,
            fit=ScaleDown,
            rotate=Deg90,
          ),
        )
        .output(
          @cf_sys.ImageOutputOptions::new(
            format=Webp,
            quality=80.0,
          ),
        )
      let ct = transformed.content_type()
      let out : Map[String, Json] = Map([])
      out.set("info", info)
      out.set("content_type", Json::string(ct))
      @http.Response::json(Json::object(out))
    }
    "/cache" => {
      let result = @cf_sys.cache().purge(
        @cf_sys.CachePurgeOptions::new(
          tags=["demo-tag"],
          purge_everything=false,
        ),
      )
      @http.Response::json(result)
    }
    "/workflow" => {
      let wf = @cf_sys.Workflow::from_env(env, "DEMO_WORKFLOW")
      let created = wf.create(
        options=@cf_sys.WorkflowInstanceCreateOptions::new(
          id="wf-1",
          params=Json::object(Map([("n", Json::number(1.0))])),
        ),
      )
      let created_id = created.id()
      let existing = wf.get("wf-1")
      let existing_id = existing.id()
      let batch = wf.create_batch(
        Json::object(
          Map([
            ("count", Json::number(2.0)),
            ("params", Json::object(Map([("n", Json::number(2.0))]))),
          ]),
        ),
      )
      let status = created.status()
      created.send_event(
        @cf_sys.WorkflowSendEventOptions::new(
          type_="tick",
          payload=Json::object(Map([("x", Json::number(5.0))])),
        ),
      )
      created.pause()
      created.resume_()
      created.restart(
        options=Json::object(
          Map([
            (
              "from",
              Json::object(Map([("name", Json::string("step-1"))])),
            ),
          ]),
        ),
      )
      created.terminate(
        options=Json::object(Map([("rollback", Json::boolean(true))])),
      )
      let out : Map[String, Json] = Map([])
      out.set("created_id", Json::string(created_id))
      out.set("existing_id", Json::string(existing_id))
      out.set("batch", batch)
      out.set("status", ToJson::to_json(status))
      @http.Response::json(Json::object(out))
    }
    "/secrets" => {
      let secret = @cf_sys.SecretsStoreSecret::from_env(env, "DEMO_SECRET")
      let value = secret.get()
      let out : Map[String, Json] = Map([])
      out.set("value", Json::string(value))
      @http.Response::json(Json::object(out))
    }
    "/pipeline" => {
      let pipeline = @cf_sys.Pipeline::from_env(env, "DEMO_PIPELINE")
      pipeline.send(
        Json::array([
          Json::object(
            Map([
              ("event", Json::string("demo")),
              ("n", Json::number(1.0)),
            ]),
          ),
        ]),
      )
      let out : Map[String, Json] = Map([])
      out.set("sent", Json::boolean(true))
      @http.Response::json(Json::object(out))
    }
    "/r2" => {
      let bucket = @cf_sys.R2Bucket::from_env(env, "DEMO_R2")
      let _ = bucket.put("greeting", @cf_sys.js_from_string("hello r2"))
      let _ = bucket.put(
        "cfg",
        @cf_sys.js_from_string("{\"mode\":\"r2\",\"n\":2}"),
      )
      let text_val = match bucket.get("greeting") {
        Some(body) => body.text()
        None => ""
      }
      let body_present = match bucket.get("greeting") {
        Some(body) => !@cf_sys.js_is_nullish(body.body().as_js_value())
        None => false
      }
      let json_val = match bucket.get("cfg") {
        Some(body) => body.json()
        None => Json::null()
      }
      let meta = match bucket.head("greeting") {
        Some(obj) => {
          let m : Map[String, Json] = Map([])
          m.set("key", Json::string(obj.key()))
          m.set("size", Json::number(obj.size()))
          m.set("etag", Json::string(obj.etag()))
          m.set("http_etag", Json::string(obj.http_etag()))
          Json::object(m)
        }
        None => Json::null()
      }
      let listed = bucket.list()
      bucket.delete("greeting")
      let after_del = match bucket.get("greeting") {
        None => true
        Some(_) => false
      }
      let out : Map[String, Json] = Map([])
      out.set("text", Json::string(text_val))
      out.set("body_present", Json::boolean(body_present))
      out.set("json", json_val)
      out.set("meta", meta)
      out.set("listed", listed)
      out.set("deleted", Json::boolean(after_del))
      @http.Response::json(Json::object(out))
    }
    "/r2-stream" => {
      let bucket = @cf_sys.R2Bucket::from_env(env, "DEMO_R2")
      let upload = @http.ReadableStream::from_bytes(
        @runtime.encode_utf8("stream-body-preserved"),
      )
      let cf_upload = upload.to_cf_sys()
      let cf_resp = @cf_sys.Response::new(
        body=cf_upload.as_js_value(),
      )
      match cf_resp.body() {
        Some(cf_body) => {
          let roundtrip = @http.ReadableStream::from_cf_sys(cf_body)
          let bytes = roundtrip.read_all()
          let _ = bucket.put_bytes("stream.txt", bytes)
          match bucket.get("stream.txt") {
            Some(obj) => {
              let stream = @http.ReadableStream::from_cf_sys(obj.body())
              @http.Response::stream(stream, content_type="text/plain")
            }
            None => @http.Response::not_found()
          }
        }
        None => @http.Response::not_found()
      }
    }
    "/d1-e2e" => {
      let db = @cf_sys.D1Database::from_env(env, "DEMO_DB")
      let _ = db.exec("DROP TABLE IF EXISTS demo_e2e")
      let _ = db.exec(
        "CREATE TABLE demo_e2e (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL)",
      )
      let _ = db
        .prepare("INSERT INTO demo_e2e (name) VALUES (?)")
        .bind_values([Json::string("ada")])
        .run()
      let all = db.prepare("SELECT id, name FROM demo_e2e ORDER BY id").all()
      let out : Map[String, Json] = Map([])
      out.set("rows", Json::array(all.results))
      out.set("success", Json::boolean(all.success))
      @http.Response::json(Json::object(out))
    }
    "/d1" => {
      let db = @cf_sys.D1Database::from_env(env, "DEMO_DB")
      let prepared = db.prepare("SELECT id FROM users WHERE name = ?")
      let bound = prepared.bind(Json::array([Json::string("ada")]))
      let all = bound.all()
      let first = bound.first()
      let run = bound.run()
      let raw = bound.raw()
      let batch = db.batch([bound, db.prepare("INSERT INTO log VALUES (1)")])
      let exec = db.exec("CREATE TABLE IF NOT EXISTS log (id INTEGER)")
      let out : Map[String, Json] = Map([])
      out.set("all", ToJson::to_json(all))
      out.set(
        "first",
        match first {
          Some(v) => v
          None => Json::null()
        },
      )
      out.set("run", ToJson::to_json(run))
      out.set("raw", raw)
      out.set("batch", ToJson::to_json(batch))
      out.set("exec", ToJson::to_json(exec))
      @http.Response::json(Json::object(out))
    }
    "/fetcher" => {
      let fetcher = @cf_sys.Fetcher::from_env(env, "DEMO_FETCHER")
      let resp = fetcher.fetch(
        @cf_sys.js_from_string("https://demo.test/ping"),
        init=Json::object(Map([("method", Json::string("POST"))])),
      )
      let ok = !@cf_sys.js_is_nullish(resp)
      let out : Map[String, Json] = Map([])
      out.set("fetched", Json::boolean(ok))
      @http.Response::json(Json::object(out))
    }
    "/web" => {
      let headers = @cf_sys.Headers::new(
        init=Map([("x-init", "v1")]),
      )
      let init_value = match headers.get("x-init") {
        Some(v) => v
        None => ""
      }
      headers.set("x-alpha", "one")
      headers.append("x-alpha", "two")
      let alpha_value = match headers.get("x-alpha") {
        Some(v) => v
        None => ""
      }
      let all = headers.get_all("Set-Cookie")
      let has_before = headers.has("x-alpha")
      headers.delete("x-alpha")
      let has_after = headers.has("x-alpha")
      let cookies = headers.get_set_cookie()

      let req = @cf_sys.Request::new(
        "https://demo.test/api",
        init=@cf_sys.RequestInit::new(
          method_="POST",
          headers=Map([("x-req", "yes")]),
          body=Json::string("hi-body"),
        ),
      )
      let req_clone = req.clone()
      let req_method = req.http_method()
      let req_url = req.url()
      let req_redirect = req.redirect()
      let req_header = match req.headers().get("x-req") {
        Some(v) => v
        None => ""
      }
      let req_text = req.text()
      let req_clone_text = req_clone.text()

      let resp = @cf_sys.Response::from_json(
        Json::object(Map([("hello", Json::string("world"))])),
        init=@cf_sys.ResponseInit::new(
          status=201.0,
          headers=Map([("x-resp", "ok")]),
        ),
      )
      let resp_clone = resp.clone()
      let resp_status = resp.status()
      let resp_ok = resp.ok()
      let resp_header = match resp.headers().get("x-resp") {
        Some(v) => v
        None => ""
      }
      let resp_json = resp.json()
      let resp_clone_text = resp_clone.text()

      let rnew = @cf_sys.Response::new(
        body=@cf_sys.js_from_string("plain-text"),
        init=@cf_sys.ResponseInit::new(
          status=200.0,
          status_text="OK",
          headers=Map([("content-type", "text/plain")]),
        ),
      )
      let rnew_text = rnew.text()

      let redir = @cf_sys.Response::redirect(
        "https://demo.test/elsewhere",
        status=302.0,
      )
      let redir_status = redir.status()
      let redir_location = match redir.headers().get("location") {
        Some(v) => v
        None => ""
      }

      let out : Map[String, Json] = Map([])
      out.set("init_value", Json::string(init_value))
      out.set("alpha_value", Json::string(alpha_value))
      out.set("all", Json::array(all.map(fn(v) { Json::string(v) })))
      out.set("has_before", Json::boolean(has_before))
      out.set("has_after", Json::boolean(has_after))
      out.set("cookie_count", Json::number(cookies.length().to_double()))
      out.set("req_method", Json::string(req_method))
      out.set("req_url", Json::string(req_url))
      out.set("req_redirect", Json::string(req_redirect))
      out.set("req_header", Json::string(req_header))
      out.set("req_text", Json::string(req_text))
      out.set("req_clone_text", Json::string(req_clone_text))
      out.set("resp_status", Json::number(resp_status))
      out.set("resp_ok", Json::boolean(resp_ok))
      out.set("resp_header", Json::string(resp_header))
      out.set("resp_json", resp_json)
      out.set("resp_clone_text", Json::string(resp_clone_text))
      out.set("rnew_text", Json::string(rnew_text))
      out.set("redir_status", Json::number(redir_status))
      out.set("redir_location", Json::string(redir_location))
      @http.Response::json(Json::object(out))
    }
    "/fetch-target" => {
      let out : Map[String, Json] = Map([])
      out.set("fetched", Json::boolean(true))
      @http.Response::json(Json::object(out))
    }
    "/global-fetch" => {
      let resp = @cf_sys.fetch("http://example.com/fetch-target")
      let data = resp.json()
      let req = @cf_sys.Request::new(
        "http://example.com/fetch-target",
        init=@cf_sys.RequestInit::new(method_="GET"),
      )
      let resp2 = @cf_sys.fetch_request(req)
      let data2 = resp2.json()
      let out : Map[String, Json] = Map([])
      out.set("resp", data)
      out.set("resp2", data2)
      @http.Response::json(Json::object(out))
    }
    "/crypto" => {
      let c = @cf_sys.crypto()
      let uuid = c.random_uuid()
      let subtle = c.subtle()
      let data_resp = @cf_sys.Response::new(
        body=@cf_sys.js_from_string("hello crypto"),
      )
      let buf = data_resp.array_buffer()
      let d1 = subtle.digest("SHA-256", buf)
      let d2 = subtle.digest("SHA-256", buf)
      let same = subtle.timing_safe_equal(d1, d2)
      let out : Map[String, Json] = Map([])
      out.set("uuid", Json::string(uuid))
      out.set("uuid_len", Json::number(uuid.length().to_double()))
      out.set("digest_present", Json::boolean(!@cf_sys.js_is_nullish(d1)))
      out.set("digest_same", Json::boolean(same))
      @http.Response::json(Json::object(out))
    }
    "/caches" => {
      let storage = @cf_sys.caches()
      let default_present = !@cf_sys.js_is_nullish(
        storage.default_().as_js_value(),
      )
      let cache = storage.open("demo")
      let req = @cf_sys.Request::new("https://demo.test/cached")
      let resp = @cf_sys.Response::from_json(
        Json::object(Map([("cached", Json::boolean(true))])),
        init=@cf_sys.ResponseInit::new(
          headers=Map([("cache-control", "public, max-age=60")]),
        ),
      )
      cache.put(req.as_js_value(), resp)
      let matched = match cache.match_(req.as_js_value()) {
        Some(r) => r.json()
        None => Json::null()
      }
      let deleted = cache.delete(req.as_js_value())
      let after_none = match cache.match_(req.as_js_value()) {
        Some(_) => false
        None => true
      }
      let out : Map[String, Json] = Map([])
      out.set("default_present", Json::boolean(default_present))
      out.set("matched", matched)
      out.set("deleted", Json::boolean(deleted))
      out.set("after_none", Json::boolean(after_none))
      @http.Response::json(Json::object(out))
    }
    "/cache-url" => {
      let cache = @cf_sys.caches().open("demo-url")
      let url = "https://demo.test/cache-url"
      let response = @cf_sys.Response::from_json(
        Json::object(Map([("cached", Json::string("via-url"))])),
        init=@cf_sys.ResponseInit::new(
          headers=Map([("cache-control", "public, max-age=60")]),
        ),
      )
      cache.put_url(url, response)
      let matched = match cache.match_url(url) {
        Some(r) => r.json()
        None => Json::null()
      }
      let deleted = cache.delete_url(url)
      let after_none = match cache.match_url(url) {
        Some(_) => false
        None => true
      }
      let out : Map[String, Json] = Map([])
      out.set("matched", matched)
      out.set("deleted", Json::boolean(deleted))
      out.set("after_none", Json::boolean(after_none))
      @http.Response::json(Json::object(out))
    }
    "/ai" => {
      let ai = @cf_sys.Ai::from_env(env, "DEMO_AI")
      let log_id = match ai.ai_gateway_log_id() {
        Some(v) => v
        None => ""
      }
      let gw = ai.gateway("gw-1")
      let gw_present = !@cf_sys.js_is_nullish(gw)
      let run_res = ai.run(
        "model-x",
        Json::object(Map([("prompt", Json::string("hi"))])),
        options=Json::object(Map([("prefix", Json::string("p"))])),
      )
      let models = ai.models(
        params=Json::object(Map([("search", Json::string("m"))])),
      )
      let md = ai.to_markdown(
        Json::array([
          Json::object(Map([
            ("name", Json::string("doc")),
            ("blob", Json::string("x")),
          ])),
        ]),
        options=Json::object(Map([("extraHeaders", Json::object(Map([])))])),
      )
      let out : Map[String, Json] = Map([])
      out.set("log_id", Json::string(log_id))
      out.set("gw_present", Json::boolean(gw_present))
      out.set("run", run_res)
      out.set("models", models)
      out.set("markdown", md)
      @http.Response::json(Json::object(out))
    }
    "/vectorize" => {
      let v = @cf_sys.Vectorize::from_env(env, "DEMO_VECTORIZE")
      let desc = v.describe()
      let opts = @cf_sys.VectorizeQueryOptions::new(
        top_k=5.0,
        namespace_="demo",
        return_values=true,
        return_metadata=@cf_sys.VectorizeReturnMetadata::All,
        filter=Json::object(Map([("kind", Json::string("doc"))])),
      )
      let query_res = v.query(
        [0.1, 0.2],
        options=opts,
      )
      let qby = v.query_by_id("vec-1", options=opts)
      let vectors = Json::array([
        Json::object(Map([
          ("id", Json::string("vec-1")),
          ("values", Json::array([Json::number(0.1)])),
        ])),
      ])
      let ins = v.insert(vectors)
      let ups = v.upsert(vectors)
      let del = v.delete_by_ids(["vec-1", "vec-2"])
      let got = v.get_by_ids(["vec-1"])
      let out : Map[String, Json] = Map([])
      out.set("describe", desc)
      out.set("query", ToJson::to_json(query_res))
      out.set("query_by_id", ToJson::to_json(qby))
      out.set("insert", ToJson::to_json(ins))
      out.set("upsert", ToJson::to_json(ups))
      out.set("delete", ToJson::to_json(del))
      out.set("get", got)
      @http.Response::json(Json::object(out))
    }
    "/queue" => {
      let q = @cf_sys.Queue::from_env(env, "DEMO_QUEUE")
      let sent = q.send(
        Json::object(Map([("task", Json::string("a"))])),
        options=@cf_sys.QueueSendOptions::new(
          content_type=@cf_sys.QueueContentType::Json,
          delay_seconds=3.0,
        ),
      )
      let batch = q.send_batch(
        Json::array([
          Json::object(Map([("body", Json::string("b"))])),
        ]),
        options=Json::object(Map([("delaySeconds", Json::number(1.0))])),
      )
      let out : Map[String, Json] = Map([])
      out.set("sent", sent)
      out.set("batch", batch)
      @http.Response::json(Json::object(out))
    }
    "/hyperdrive" => {
      let hd = @cf_sys.Hyperdrive::from_env(env, "DEMO_HYPERDRIVE")
      let socket = hd.connect()
      let out : Map[String, Json] = Map([])
      out.set("connection_string", Json::string(hd.connection_string()))
      out.set("host", Json::string(hd.host()))
      out.set("ip", Json::string(hd.ip()))
      out.set("port", Json::number(hd.port()))
      out.set("user", Json::string(hd.user()))
      out.set("password", Json::string(hd.password()))
      out.set("database", Json::string(hd.database()))
      out.set("connected", Json::boolean(!@cf_sys.js_is_nullish(socket)))
      @http.Response::json(Json::object(out))
    }
    "/analytics" => {
      let ds = @cf_sys.AnalyticsEngineDataset::from_env(
        env,
        "DEMO_ANALYTICS",
      )
      ds.write_data_point(
        event=@cf_sys.AnalyticsEngineDataPoint::new(
          indexes=["idx-1"],
          doubles=[1.5, 2.5],
          blobs=["blob-1"],
        ),
      )
      let out : Map[String, Json] = Map([])
      out.set("written", Json::boolean(true))
      @http.Response::json(Json::object(out))
    }
    "/ratelimit" => {
      let rl = @cf_sys.RateLimit::from_env(env, "DEMO_RATELIMIT")
      let res = rl.limit(
        @cf_sys.RateLimitOptions::new(key="user-1", delta=1.0),
      )
      @http.Response::json(ToJson::to_json(res))
    }
    "/dispatch" => {
      let ns = @cf_sys.DispatchNamespace::from_env(env, "DEMO_DISPATCH")
      let fetcher = ns.get(
        "worker-a",
        args=Json::object(Map([("x", Json::string("1"))])),
        options=Json::object(Map([
          (
            "limits",
            Json::object(Map([("cpuMs", Json::number(10.0))])),
          ),
        ])),
      )
      let resp = fetcher.fetch(
        @cf_sys.js_from_string("https://worker.test/hello"),
      )
      let out : Map[String, Json] = Map([])
      out.set("fetched", Json::boolean(!@cf_sys.js_is_nullish(resp)))
      @http.Response::json(Json::object(out))
    }
    "/email" => {
      let mailer = @cf_sys.SendEmail::from_env(env, "DEMO_EMAIL")
      let res = mailer.send(
        Json::object(Map([
          ("from", Json::string("a@example.com")),
          ("to", Json::string("b@example.com")),
          ("subject", Json::string("Hi")),
          ("text", Json::string("hello")),
        ])),
      )
      @http.Response::json(ToJson::to_json(res))
    }
    "/container" => {
      let c = @cf_sys.Container::from_env(env, "DEMO_CONTAINER")
      c.start(
        options=Json::object(Map([
          ("image", Json::string("img:1")),
          ("enableInternet", Json::boolean(false)),
        ])),
      )
      c.monitor()
      c.signal(15.0)
      let tcp = c.get_tcp_port(8080.0)
      let tcp_resp = tcp.fetch(
        @cf_sys.js_from_string("https://container.test/"),
      )
      c.set_inactivity_timeout(5000.0)
      let exec_out = c.exec(
        ["echo", "hi"],
        options=Json::object(Map([("cwd", Json::string("/app"))])),
      )
      let exec_json = @cf_sys.js_to_json(exec_out)
      let inspected = match c.inspect() {
        Some(v) => v
        None => Json::null()
      }
      c.destroy(error="done")
      let out : Map[String, Json] = Map([])
      out.set("tcp_ok", Json::boolean(!@cf_sys.js_is_nullish(tcp_resp)))
      out.set("exec", exec_json)
      out.set("inspect", inspected)
      out.set("running", Json::boolean(c.running()))
      out.set("images", c.images())
      @http.Response::json(Json::object(out))
    }
    "/worker-loader" => {
      let loader = @cf_sys.WorkerLoader::from_env(
        env,
        "DEMO_WORKER_LOADER",
      )
      let loaded = loader.load(
        Json::object(Map([
          ("compatibilityDate", Json::string("2024-01-01")),
          ("mainModule", Json::string("index.js")),
          (
            "modules",
            Json::object(Map([
              ("index.js", Json::string("export default {}")),
            ])),
          ),
        ])),
      )
      let got = loader.get(
        Some("named"),
        @cf_sys.js_from_string("worker-code"),
      )
      let out : Map[String, Json] = Map([])
      out.set("loaded", loaded)
      out.set("got", got)
      @http.Response::json(Json::object(out))
    }
    "/email-message" => {
      let mailer = @cf_sys.SendEmail::from_env(env, "DEMO_EMAIL")
      let msg = @cf_sys.EmailMessage::new(
        "from@example.com",
        "to@example.com",
        "From: from@example.com\r\nTo: to@example.com\r\nSubject: Hello\r\n\r\nBody text",
      )
      let from_val = msg.from()
      let to_val = msg.to()
      let _raw_stream = msg.raw()
      let res = mailer.send(msg)
      let out : Map[String, Json] = Map([])
      out.set("from", Json::string(from_val))
      out.set("to", Json::string(to_val))
      out.set("messageId", Json::string(res.message_id))
      @http.Response::json(Json::object(out))
    }
    "/browser-run" => {
      let browser = @cf_sys.BrowserRun::from_env(env, "DEMO_BROWSER")
      let fetched = browser.fetch("https://example.com/")
      let fetched_text = fetched.text()
      let shot = browser.quick_action(
        @cf_sys.BrowserRunQuickAction::Screenshot,
        Json::object(Map([("url", Json::string("https://example.com"))])),
      )
      let shot_ct = shot.headers().get("content-type").unwrap_or("")
      let acq = browser.acquire(
        options=@cf_sys.BrowserRunAcquireOptions::new(keep_alive=60000.0),
      )
      let limits = browser.limits()
      let closed = browser.close_session(acq.session_id)
      let out : Map[String, Json] = Map([])
      out.set("fetched_text", Json::string(fetched_text))
      out.set("shot_ct", Json::string(shot_ct))
      out.set("session_id", Json::string(acq.session_id))
      out.set(
        "max_sessions",
        Json::number(limits.max_concurrent_sessions),
      )
      out.set("closed", ToJson::to_json(closed))
      @http.Response::json(Json::object(out))
    }
    "/cf-1-2-bindings" => {
      // 1. AiSearchNamespace + AiSearchInstance + Items + Jobs
      let ai_ns = @cf_sys.AiSearchNamespace::from_env(env, "DEMO_AI_SEARCH_NS")
      let ai_inst = ai_ns.get("docs")
      let ai_search_res = ai_inst.search_query("moonbit workers")
      let ai_item = ai_inst.items().get("item-1")
      let ai_item_info = ai_item.info()
      let ai_job = ai_inst.jobs().create(
        params=@cf_sys.AiSearchCreateJobParams::new(description="reindex"),
      )

      // 2. AgentMemoryNamespace + AgentMemoryProfile
      let mem_ns = @cf_sys.AgentMemoryNamespace::from_env(env, "DEMO_AGENT_MEMORY")
      let profile = mem_ns.get_profile("user-42")
      let remembered = profile.remember(
        @cf_sys.AgentMemoryIncomingMemory::new(content="Prefers MoonBit"),
      )
      let recalled = profile.recall(
        "language",
        options=@cf_sys.AgentMemoryRecallOptions::new(
          thinking_level=@cf_sys.AgentMemoryThinkingLevel::Low,
          response_length=@cf_sys.AgentMemoryResponseLength::Short,
        ),
      )

      // 3. AnalyticsSQLBinding
      let sql = @cf_sys.AnalyticsSQLBinding::from_env(env, "DEMO_ANALYTICS_SQL")
      let sql_res = sql.query_sql("SELECT count() AS c FROM events")

      // 4. Artifacts + ArtifactsRepo
      let artifacts = @cf_sys.Artifacts::from_env(env, "DEMO_ARTIFACTS")
      let repo = artifacts.get("my-repo")
      let repo_info = repo.info()
      let token = repo.create_token(
        scope=@cf_sys.ArtifactsTokenScope::Read,
        ttl=300.0,
      )

      // 5. Flagship
      let flags = @cf_sys.Flagship::from_env(env, "DEMO_FLAGSHIP")
      let flag_on = flags.get_boolean_value("new-ui", false)
      let flag_str = flags.get_string_value("theme", "light")

      // 6. MediaBinding
      let media = @cf_sys.MediaBinding::from_env(env, "DEMO_MEDIA")
      let input_stream = @cf_sys.ReadableStream::from_bytes(b"mp4bytes")
      let media_res = media
        .input(input_stream)
        .transform(
          transform=@cf_sys.MediaTransformationInputOptions::new(
            fit=@cf_sys.MediaFit::Cover,
            width=320.0,
          ),
        )
        .output(
          output=@cf_sys.MediaTransformationOutputOptions::new(
            mode=@cf_sys.MediaOutputMode::Frame,
            format=@cf_sys.MediaOutputFormat::Jpg,
          ),
        )
      let media_ct = media_res.content_type()

      // 7. OidcTokenBinding
      let oidc = @cf_sys.OidcTokenBinding::from_env(env, "DEMO_OIDC")
      let oidc_jwt = oidc.get_token()

      // 8. RealtimeKitBinding + RealtimeKitMeeting
      let rtk = @cf_sys.RealtimeKitBinding::from_env(env, "DEMO_RTK")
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
      let ver = @cf_sys.WorkerVersionMetadata::from_env(env, "DEMO_VERSION")
      let ver_id = ver.id()
      let ver_tag = ver.tag()
      let ver_ts = ver.timestamp()

      // 10. K2Producer
      let k2 = @cf_sys.K2Producer::from_env(env, "DEMO_K2")
      let k2_res = k2.send([
        @cf_sys.K2Record::new(
          content=b"hello-k2",
          headers=Map([("x-key", "v1")]),
        ),
      ])

      // 11. OtlpIngester
      let otlp = @cf_sys.OtlpIngester::from_env(env, "DEMO_OTLP")
      let otlp_resp = otlp.ingest_bytes(
        b"\x0a\x00",
        options=@cf_sys.OtlpIngestOptions::new(
          content_type=@cf_sys.OtlpContentType::Protobuf,
        ),
      )
      let otlp_status = otlp_resp.status()

      // 12. FederatedCredentialBinding & AwsCredentialBinding
      let fed = @cf_sys.FederatedCredentialBinding::from_env(env, "DEMO_FED")
      let fed_resp = fed.fetch("https://api.anthropic.com/v1/messages")
      let fed_status = fed_resp.status()
      let aws = @cf_sys.AwsCredentialBinding::from_env(env, "DEMO_AWS")
      let aws_resp = aws.handle_response(
        @cf_sys.AwsCredentialBindingRequest::new(
          method_="GET",
          protocol="https:",
          hostname="s3.us-east-1.amazonaws.com",
          path="/bucket/key",
          headers=Map([("host", "s3.us-east-1.amazonaws.com")]),
        ),
      )
      let aws_status = aws_resp.status_code()

      let out : Map[String, Json] = Map([])
      out.set("ai_search", ai_search_res)
      out.set("ai_item", ai_item_info)
      out.set("ai_job_id", Json::string(ai_job.id))
      out.set("memory_id", Json::string(remembered.id))
      out.set("recall_answer", Json::string(recalled.answer))
      out.set("sql_rows", Json::number(sql_res.rows))
      out.set("repo_name", Json::string(repo_info.name))
      out.set("token_id", Json::string(token.id))
      out.set("flag_on", Json::boolean(flag_on))
      out.set("flag_str", Json::string(flag_str))
      out.set("media_ct", Json::string(media_ct))
      out.set("oidc_jwt", Json::string(oidc_jwt))
      out.set("meeting_id", Json::string(meeting_id))
      out.set("participant_token", Json::string(participant.token))
      out.set("version", Json::string("\{ver_id}:\{ver_tag}:\{ver_ts}"))
      out.set("k2_ok", Json::boolean(k2_res.success))
      out.set("otlp_status", Json::number(otlp_status))
      out.set("fed_status", Json::number(fed_status))
      out.set("aws_status", Json::number(aws_status))
      @http.Response::json(Json::object(out))
    }
    "/workers-builtins" => {
      // 1. Top-level wait_until without ctx (also verifies WasmGC keeps request
      //    handleScope open across @cf_sys.wait_until after fetch returns).
      let kv = @cf_sys.KVNamespace::from_env(env, "DEMO_KV")
      @cf_sys.wait_until(async fn() noraise {
        @runtime.sleep_ms(10) catch { _ => () }
        let handle_ok = try {
          let (readable, writer) = @http.create_stream_pair()
          writer.close()
          readable.cancel()
          true
        } catch {
          _ => false
        }
        let marker = if handle_ok { "done-cf-handle" } else { "handle-closed" }
        kv.put_text("cf-wait-until", marker) catch { _ => () }
      })
      @runtime.wait_until(async fn() noraise {
        @runtime.sleep_ms(10) catch { _ => () }
        kv.put_text("rt-wait-until", "done-rt") catch { _ => () }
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
        @cf_sys.js_as_string(
          @cf_sys.js_object_get(@cf_sys.env(), "GREETING"),
        )
      })
      let async_env_val = @cf_sys.with_env_async(custom_env, async fn() {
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
      let raw_target = @cf_sys.EnvLike::get_binding_js(env, "DEMO_RPC_TARGET")
      let is_target = @cf_sys.RpcTarget::is_instance(raw_target)
      let stub = @cf_sys.RpcStub::new(raw_target)
      let duped = stub.dup()
      let rpc_res = @cf_sys.js_as_string(
        duped.call("ping", args=[@cf_sys.js_from_string("moonflare")]),
      )
      duped.dispose()
      stub.dispose()
      @cf_sys.RpcTarget::from_js_value(raw_target).dispose()

      let out : Map[String, Json] = Map([])
      out.set("sync_env", Json::string(sync_env_val))
      out.set("async_env", Json::string(async_env_val))
      out.set("exports_val", Json::string(exports_val))
      out.set("both_val", Json::string(both_val))
      out.set("is_target", Json::boolean(is_target))
      out.set("rpc_res", Json::string(rpc_res))
      @http.Response::json(Json::object(out))
    }
    _ => @http.Response::not_found()
  }
}
