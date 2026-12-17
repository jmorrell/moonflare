///|
fn json_object(pairs : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for pair in pairs {
    map.set(pair.0, pair.1)
  }
  Json::object(map)
}

///|
fn opt_string_json(value : String?) -> Json {
  match value {
    Some(s) => Json::string(s)
    None => Json::null()
  }
}

///|
fn param_or_empty(req : @http.Request, name : String) -> String {
  match req.param(name) {
    Some(value) => value
    None => ""
  }
}

///|
fn do_json_response(
  status : Int32,
  value : Json,
) -> @bindings.DurableObjectResponse {
  @bindings.DurableObjectResponse::new(
    @utf8.encode(value.stringify()),
    status~,
    headers=[("content-type", "application/json; charset=utf-8")],
  )
}

///|
fn stored_count(value : Json?) -> Int32 {
  match value {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
}

///|
fn not_found_json(message : String) -> @http.Response {
  @http.Response::json(
    json_object([("error", Json::string(message))]),
    status=404,
  )
}

///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  let router = @router.Router::new()
  let _ = router.use_middleware(async fn(req, env, ctx, next) {
    let resp = next(req, env, ctx)
    resp.with_header("x-powered-by", "moonflare")
  })
  let _ = router.get("/health", fn(_req, _env, _ctx) {
    @http.Response::json(
      json_object([
        ("status", Json::string("ok")),
        ("service", Json::string("full-showcase")),
      ]),
    )
  })
  let _ = router.get("/env/:name", async fn(req, env, _ctx) {
    let name = param_or_empty(req, "name")
    let value = env.var_opt(name)
    @http.Response::json(
      json_object([
        ("name", Json::string(name)),
        ("value", opt_string_json(value)),
      ]),
    )
  })
  let _ = router.put("/kv/:key", async fn(req, env, _ctx) {
    let key = param_or_empty(req, "key")
    let kv = @cf_sys.KVNamespace::from_env(env, "SHOWCASE_KV")
    kv.put_text(key, req.text())
    @http.Response::json(
      json_object([("ok", Json::boolean(true)), ("key", Json::string(key))]),
    )
  })
  let _ = router.get("/kv/:key", async fn(req, env, _ctx) {
    let key = param_or_empty(req, "key")
    let kv = @cf_sys.KVNamespace::from_env(env, "SHOWCASE_KV")
    match kv.get_text(key) {
      Some(value) =>
        @http.Response::json(
          json_object([
            ("key", Json::string(key)),
            ("value", Json::string(value)),
          ]),
        )
      None => not_found_json("kv key not found")
    }
  })
  let _ = router.delete("/kv/:key", async fn(req, env, _ctx) {
    let key = param_or_empty(req, "key")
    let kv = @cf_sys.KVNamespace::from_env(env, "SHOWCASE_KV")
    kv.delete(key)
    @http.Response::json(
      json_object([("ok", Json::boolean(true)), ("key", Json::string(key))]),
    )
  })
  let _ = router.post("/d1/init", async fn(_req, env, _ctx) {
    let db = @cf_sys.D1Database::from_env(env, "SHOWCASE_DB")
    let result = db.exec(
      "CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL)",
    )
    @http.Response::json(
      json_object([
        ("ok", Json::boolean(true)),
        ("count", Json::number(result.count)),
      ]),
    )
  })
  let _ = router.post("/d1/items", async fn(req, env, _ctx) {
    let raw = req.text()
    let parsed = @json.parse(raw) catch { _ => Json::null() }
    let name = match parsed {
      Object(obj) =>
        match obj.get("name") {
          Some(String(s)) => s
          _ => raw
        }
      _ => raw
    }
    let db = @cf_sys.D1Database::from_env(env, "SHOWCASE_DB")
    let result = db
      .prepare("INSERT INTO items (name) VALUES (?)")
      .bind_one(Json::string(name))
      .run()
    @http.Response::json(
      json_object([
        ("ok", Json::boolean(true)),
        ("name", Json::string(name)),
        ("changes", Json::number(result.meta.changes)),
      ]),
    )
  })
  let _ = router.get("/d1/items", async fn(_req, env, _ctx) {
    let db = @cf_sys.D1Database::from_env(env, "SHOWCASE_DB")
    let result = db.prepare("SELECT id, name FROM items ORDER BY id").all()
    @http.Response::json(
      json_object([
        ("items", Json::array(result.results)),
        ("count", Json::number(result.results.length().to_double())),
      ]),
    )
  })
  let _ = router.put("/r2/:key", async fn(req, env, _ctx) {
    let key = param_or_empty(req, "key")
    let bucket = @cf_sys.R2Bucket::from_env(env, "SHOWCASE_BUCKET")
    let content_type = match req.header("content-type") {
      Some(value) => value
      None => "application/octet-stream"
    }
    let options = Json::object(
      Map([
        (
          "httpMetadata",
          Json::object(Map([("contentType", Json::string(content_type))])),
        ),
      ]),
    )
    let head = bucket.put_bytes(key, req.bytes(), options~)
    @http.Response::json(
      json_object([
        ("ok", Json::boolean(true)),
        ("key", Json::string(head.key())),
        ("size", Json::number(head.size())),
        ("etag", Json::string(head.etag())),
      ]),
    )
  })
  let _ = router.get("/r2/:key", async fn(req, env, _ctx) {
    let key = param_or_empty(req, "key")
    let bucket = @cf_sys.R2Bucket::from_env(env, "SHOWCASE_BUCKET")
    match bucket.get(key) {
      Some(obj) => {
        let content_type = match obj.http_metadata() {
          Some(Object(meta)) =>
            match meta.get("contentType") {
              Some(String(value)) => value
              _ => "application/octet-stream"
            }
          _ => "application/octet-stream"
        }
        @http.Response::bytes(obj.read_bytes(), content_type~)
      }
      None => not_found_json("r2 object not found")
    }
  })
  let _ = router.delete("/r2/:key", async fn(req, env, _ctx) {
    let key = param_or_empty(req, "key")
    let bucket = @cf_sys.R2Bucket::from_env(env, "SHOWCASE_BUCKET")
    bucket.delete(key)
    @http.Response::json(
      json_object([("ok", Json::boolean(true)), ("key", Json::string(key))]),
    )
  })
  let _ = router.post("/do/:name/inc", async fn(req, env, _ctx) {
    let name = param_or_empty(req, "name")
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(name)
    let response = stub.fetch("https://do/inc", http_method="POST")
    @http.Response::json_str(response.text(), status=response.status)
  })
  let _ = router.get("/do/:name", async fn(req, env, _ctx) {
    let name = param_or_empty(req, "name")
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(name)
    let response = stub.fetch("https://do/")
    @http.Response::json_str(response.text(), status=response.status)
  })
  let _ = router.post("/queue/send", async fn(req, env, _ctx) {
    let raw = req.text()
    let body = @json.parse(raw) catch {
      _ => json_object([("message", Json::string(raw))])
    }
    let producer = @cf_sys.Queue::from_env(env, "SHOWCASE_QUEUE")
    let _ = producer.send(body)
    @http.Response::json(
      json_object([("ok", Json::boolean(true)), ("sent", body)]),
    )
  })
  let _ = router.get("/proxy", async fn(req, _env, _ctx) {
    let url = match req.query("url") {
      Some(value) => value
      None => ""
    }
    if url.length() == 0 {
      @http.Response::json(
        json_object([("error", Json::string("missing url query parameter"))]),
        status=400,
      )
    } else {
      let response = @bindings.fetch(url)
      let headers = @http.Headers::new()
      for pair in response.headers {
        headers.append(pair.0, pair.1)
      }
      @http.Response::new(response.body, status=response.status, headers~)
    }
  })
  let _ = router.get("/concurrent", async fn(req, env, _ctx) {
    let key_a = match req.query("a") {
      Some(value) => value
      None => "concurrent:a"
    }
    let key_b = match req.query("b") {
      Some(value) => value
      None => "concurrent:b"
    }
    let kv = @cf_sys.KVNamespace::from_env(env, "SHOWCASE_KV")
    let a = kv.get_text(key_a)
    let b = kv.get_text(key_b)
    @http.Response::json(
      json_object([("a", opt_string_json(a)), ("b", opt_string_json(b))]),
    )
  })
  router.register()
  @bindings.on_durable_object_fetch("Counter", async fn(ctx, req) {
    let path = @http.Url::parse(req.url).pathname
    let verb = req.http_method.to_upper()
    if verb == "POST" && path == "/inc" {
      let next = stored_count(ctx.storage.get("count")) + 1
      ctx.storage.put("count", Json::number(next.to_double()))
      do_json_response(
        200,
        json_object([("count", Json::number(next.to_double()))]),
      )
    } else if verb == "GET" {
      let current = stored_count(ctx.storage.get("count"))
      do_json_response(
        200,
        json_object([("count", Json::number(current.to_double()))]),
      )
    } else {
      do_json_response(404, json_object([("error", Json::string("not found"))]))
    }
  })
  @bindings.on_durable_object_alarm("Counter", async fn(ctx) {
    ctx.storage.put("alarm_fired", Json::boolean(true))
  })
  @bindings.on_queue(fn(batch, _env, _ctx) {
    for msg in batch.messages {
      let should_retry = match msg.body {
        Object(obj) =>
          match obj.get("retry") {
            Some(True) => true
            _ => false
          }
        _ => false
      }
      if should_retry {
        batch.retry(msg.id, delay_seconds=15)
      } else {
        batch.ack(msg.id)
      }
    }
  })
  @bindings.on_scheduled(async fn(event, env, _ctx) {
    let kv = @cf_sys.KVNamespace::from_env(env, "SHOWCASE_KV")
    kv.put_text("last_cron", event.cron)
  })
}

///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}

///|
#export_name("mf_cf_sys_resolve")
pub fn mf_cf_sys_resolve(
  call_id : Int32,
  ok : Int32,
  val : @cf_sys.JsValue,
) -> Unit {
  @cf_sys.resolve_promise(call_id, ok, val)
}

///|
#export_name("mf_cf_sys_invoke_cb")
pub fn mf_cf_sys_invoke_cb(
  cb_id : Int32,
  arg : @cf_sys.JsValue,
) -> @cf_sys.JsValue {
  @cf_sys.invoke_callback(cb_id, arg)
}
