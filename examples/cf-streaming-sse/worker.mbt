///|
/// Cloudflare Workers streaming showcase: Server-Sent Events, streaming
/// request/response bodies, `multipart/form-data`, cookies, and `request.cf`.
pub async fn fetch(
  req : @http.Request,
  _env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/sse") => {
      let count = req.url.query_int("count", 3)
      // `Response::sse` runs the producer as a detached background task and
      // closes (or aborts) the writer when it finishes, so client cancellation
      // never leaks into the next request.
      @http.Response::sse(async fn(sse) {
        for i = 1; i <= count; i = i + 1 {
          sse.send("{\"n\":\{i}}", event="tick", id="\{i}")
        }
      })
    }
    (@http.Method::Post, "/echo-stream") =>
      // Stream the request body straight back out (native ReadableStream).
      match req.body_stream() {
        Some(stream) =>
          @http.Response::stream(stream, content_type="application/octet-stream")
        None => @http.Response::text("", status=200)
      }
    (@http.Method::Get, "/chunks") => {
      // `create_stream_pair` + `StreamWriter`: a manually chunked response.
      let (stream, writer) = @http.create_stream_pair()
      @runtime.spawn_background(async fn() {
        try {
          writer.write_text("chunk-1\n")
          writer.write_text("chunk-2\n")
          writer.write_text("chunk-3\n")
          writer.close()
        } catch {
          _ => {
            let _ = writer.abort(reason="stream aborted") catch { _ => () }
          }
        }
      })
      @http.Response::stream(stream, content_type="text/plain")
    }
    (@http.Method::Post, "/form") => {
      // `Request::form_data` handles both `application/x-www-form-urlencoded`
      // and `multipart/form-data` (text fields + uploaded files).
      let form = req.form_data()
      let fields : Array[Json] = []
      let files : Array[Json] = []
      for pair in form.entries {
        let (field_name, field) = pair
        match field {
          @http.FormField::Text(text) =>
            fields.push(
              Json::object(
                Map([
                  ("name", Json::string(field_name)),
                  ("value", Json::string(text)),
                ]),
              ),
            )
          @http.FormField::File(name~, content_type~, data~) =>
            files.push(
              Json::object(
                Map([
                  ("name", Json::string(field_name)),
                  ("filename", Json::string(name)),
                  ("content_type", Json::string(content_type)),
                  ("size", Json::number(data.length().to_double())),
                ]),
              ),
            )
        }
      }
      @http.Response::json(
        Json::object(
          Map([
            ("fields", Json::array(fields)),
            ("files", Json::array(files)),
          ]),
        ),
      )
    }
    (@http.Method::Get, "/cookies") => {
      let cookies = match req.header("cookie") {
        Some(raw) => @http.parse_cookies(raw)
        None => Map([])
      }
      let session = match cookies.get("session") {
        Some(v) => v
        None => "none"
      }
      let theme = match cookies.get("theme") {
        Some(v) => v
        None => "none"
      }
      @http.Response::json(
        Json::object(
          Map([
            ("session", Json::string(session)),
            ("theme", Json::string(theme)),
          ]),
        ),
      )
        .with_cookie(
          @http.SetCookie::new(
            "session",
            "abc123",
            http_only=true,
            same_site="lax",
          ),
        )
        .with_cookie(@http.SetCookie::new("theme", "dark", path="/"))
    }
    (@http.Method::Get, "/cf") => {
      // Cloudflare request metadata (colo, country, tlsVersion, ...).
      let cf = req.cf()
      @http.Response::json(cf.raw)
    }
    _ => @http.Response::not_found()
  }
}
