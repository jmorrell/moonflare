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
      out.set("listed", listed)
      out.set("deleted", Json::boolean(after_del is None))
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
        Json::object(
          Map([
            ("type", Json::string("tick")),
            ("payload", Json::object(Map([("x", Json::number(5.0))]))),
          ]),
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
      out.set("status", status)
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
        Some(body) => !@cf_sys.js_is_nullish(body.body())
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
    "/d1" => {
      let db = @cf_sys.D1Database::from_env(env, "DEMO_D1")
      let prepared = db.prepare("SELECT id FROM users WHERE name = ?")
      let bound = prepared.bind(Json::array([Json::string("ada")]))
      let all = bound.all()
      let first = bound.first()
      let run = bound.run()
      let raw = bound.raw()
      let batch = db.batch([bound, db.prepare("INSERT INTO log VALUES (1)")])
      let exec = db.exec("CREATE TABLE IF NOT EXISTS log (id INTEGER)")
      let out : Map[String, Json] = Map([])
      out.set("all", all)
      out.set(
        "first",
        match first {
          Some(v) => v
          None => Json::null()
        },
      )
      out.set("run", run)
      out.set("raw", raw)
      out.set("batch", batch)
      out.set("exec", exec)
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
    _ => @http.Response::not_found()
  }
}
