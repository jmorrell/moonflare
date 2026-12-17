///|
const MAX_SSE_COUNT : Int32 = 1000

///|
const MAX_SSE_PAD : Int32 = 65536

///|
priv struct SseRunState {
  mut sent : Int32
  mut aborted : Bool
}

///|
let latest_sse_run : Ref[SseRunState?] = Ref(None)

///|
fn json_error(message : String, status~ : Int32 = 400) -> @http.Response {
  @http.Response::json(
    Json::object(Map([("error", Json::string(message))])),
    status~,
  )
}

///|
fn query_int_strict(
  url : @http.Url,
  key : String,
  default_val : Int32,
) -> Int32? {
  match url.query_get(key) {
    None => Some(default_val)
    Some(raw) => @runtime.parse_int(raw)
  }
}

///|
fn make_padding(len : Int32) -> String {
  if len <= 0 {
    return ""
  }
  let buf = StringBuilder()
  let mut i : Int32 = 0
  while i < len {
    buf.write_char('x')
    i = i + 1
  }
  buf.to_string()
}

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
      let count = match query_int_strict(req.url, "count", 3) {
        Some(n) if n >= 1 && n <= MAX_SSE_COUNT => n
        _ =>
          return json_error(
            "count must be an integer between 1 and \{MAX_SSE_COUNT}",
          )
      }
      let pad = match query_int_strict(req.url, "pad", 0) {
        Some(n) if n >= 0 && n <= MAX_SSE_PAD => n
        _ =>
          return json_error(
            "pad must be an integer between 0 and \{MAX_SSE_PAD}",
          )
      }
      let padding = make_padding(pad)
      let state : SseRunState = { sent: 0, aborted: false }
      latest_sse_run.val = Some(state)
      // `Response::sse` runs the producer as a detached background task and
      // closes (or aborts) the writer when it finishes, so client cancellation
      // never leaks into the next request. Each stream owns its own state so
      // cancelling an older stream never corrupts a newer stream's status.
      @http.Response::sse(async fn(sse) {
        errdefer {
          state.aborted = true
        }
        let mut i : Int32 = 1
        while i <= count {
          let payload = if pad > 0 {
            "{\"n\":\{i},\"pad\":\"\{padding}\"}"
          } else {
            "{\"n\":\{i}}"
          }
          sse.send(payload, event="tick", id="\{i}")
          state.sent = i
          if i == count {
            break
          }
          i = i + 1
        }
      })
    }
    (@http.Method::Get, "/sse-status") => {
      let (sent, aborted) = match latest_sse_run.val {
        Some(s) => (s.sent, s.aborted)
        None => (0, false)
      }
      @http.Response::json(
        Json::object(
          Map([
            ("sent", Json::number(sent.to_double())),
            ("aborted", Json::boolean(aborted)),
          ]),
        ),
      )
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
      // Explicitly reject unsupported media types with HTTP 400 (comparing exact
      // media type before any `; charset=...` / `; boundary=...` parameters).
      let media_type = match req.header("content-type") {
        Some(v) => {
          let lower = v.to_lower()
          match lower.split_once(";") {
            Some((m, _)) => m.trim().to_owned()
            None => lower.trim().to_owned()
          }
        }
        None => ""
      }
      if media_type != "multipart/form-data" &&
        media_type != "application/x-www-form-urlencoded" {
        return json_error(
          "Content-Type must be multipart/form-data or application/x-www-form-urlencoded",
        )
      }
      // `Request::form_data` handles both `application/x-www-form-urlencoded`
      // and `multipart/form-data` (text fields + uploaded files).
      let form = req.form_data() catch {
        @runtime.HostError(msg) =>
          return json_error("invalid form data: \{msg}")
      }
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
      let has_demo_session = cookies.contains("demo_session")
      let demo_pref = match cookies.get("demo_pref") {
        Some(v) => v
        None => "none"
      }
      @http.Response::json(
        Json::object(
          Map([
            ("has_demo_session", Json::boolean(has_demo_session)),
            ("demo_pref", Json::string(demo_pref)),
          ]),
        ),
      )
        .with_cookie(
          @http.SetCookie::new(
            "demo_token",
            "demo-v1",
            path="/",
            http_only=true,
            secure=true,
            same_site="Lax",
          ),
        )
        .with_cookie(
          @http.SetCookie::new(
            "demo_pref",
            "dark",
            path="/",
            secure=true,
            same_site="Lax",
          ),
        )
    }
    (@http.Method::Get, "/cf") => {
      // Cloudflare request metadata (colo, country, tlsVersion, ...).
      let cf = req.cf()
      @http.Response::json(cf.raw)
    }
    _ => @http.Response::not_found()
  }
}
