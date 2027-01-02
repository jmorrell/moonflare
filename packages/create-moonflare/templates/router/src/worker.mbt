///|
#derive(FromJson)
priv struct GreetingInput {
  name : String
  excited : Bool?
}

///|
let app : @router.Router[AppEnv] = @router.Router::new()
  .use_cors(@http.Cors::permissive())
  .get("/", (_req, env : AppEnv, _ctx) => {
    let app_name = env.app_name()
    let doc = @http.Html::new()
    doc <+
      $|<!doctype html>
      $|<html lang="en">
      $|<head><meta charset="utf-8"><title>\{app_name}</title></head>
      $|<body>
      $|  <h1>\{app_name}</h1>
      $|  <p>Endpoints: <a href="/health">/health</a>, <code>POST /api/greet</code></p>
      $|</body>
      $|</html>
    @http.Response::html(doc)
  })
  .get("/health", (_req, env : AppEnv, _ctx) => {
    @http.Response::json({ "ok": true, "app": env.app_name() })
  })
  .post("/api/greet", async fn(req, env : AppEnv, _ctx) {
    let input : GreetingInput = req.json_as() catch {
      @json.JsonDecodeError((path, msg)) =>
        return @http.Response::json(
          { "error": "invalid body at \{path}: \{msg}" },
          status=400,
        )
      err =>
        return @http.Response::json(
          { "error": "invalid JSON: \{err}" },
          status=400,
        )
    }
    let trimmed = input.name.trim().to_owned()
    if trimmed.length() == 0 {
      return @http.Response::json(
        { "error": "name must be non-empty" },
        status=400,
      )
    }
    let suffix = if input.excited.unwrap_or(false) { "!" } else { "." }
    @http.Response::json({
      "app": env.app_name(),
      "message": "Hello, \{trimmed}\{suffix}",
    })
  })

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
