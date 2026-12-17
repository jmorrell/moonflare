///|
/// Demonstrates auto-generated `@cf_sys` bindings (Tracing, KVNamespace, ImagesBinding)
/// running identically on `--target js` and `--target wasm-gc` (via direct `externref`
/// + `wasm:js-string` + a single shared Promise -> CPS trampoline).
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
        .set_attribute("service.name", Json::string("moonflare"))
        .set_attributes(
          Json::object(
            Map([
              ("demo.count", Json::number(42.0)),
              ("demo.ok", Json::boolean(true)),
            ]),
          ),
        )
        .update_name("moonflare.cf_sys.traced")
        .set_status({ code: "ok", message: Some("completed") })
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
        options=Json::object(
          Map([
            (
              "metadata",
              Json::object(Map([("version", Json::number(1.0))])),
            ),
          ]),
        ),
      )
      let json_val = kv.get_json("cfg")
      let with_meta = kv.get_with_metadata_json("cfg")
      let listed = kv.list(
        options=Json::object(Map([("prefix", Json::string("g"))])),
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
          Json::object(
            Map([
              ("width", Json::number(320.0)),
              ("fit", Json::string("scale-down")),
            ]),
          ),
        )
        .output(
          Json::object(
            Map([
              ("format", Json::string("image/webp")),
              ("quality", Json::number(80.0)),
            ]),
          ),
        )
      let ct = transformed.content_type()
      let out : Map[String, Json] = Map([])
      out.set("info", info)
      out.set("content_type", Json::string(ct))
      @http.Response::json(Json::object(out))
    }
    _ => @http.Response::not_found()
  }
}
