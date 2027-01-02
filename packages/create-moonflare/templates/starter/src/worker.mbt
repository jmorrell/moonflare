///|
pub fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @workers.ExecutionContext,
) -> @http.Response raise Error {
  match (req.http_method, req.url.pathname) {
    (Get, "/") => {
      let greeting = env.greeting()
      let doc = @http.Html::new()
      doc <+
        $|<!doctype html>
        $|<html lang="en">
        $|<head><meta charset="utf-8"><title>{{WORKER_NAME}}</title></head>
        $|<body>
        $|  <h1>\{greeting}</h1>
        $|  <p>Try <a href="/api/hello">/api/hello</a>.</p>
        $|</body>
        $|</html>
      @http.Response::html(doc)
    }
    (Get, "/api/hello") => {
      let name = req.query("name").unwrap_or("MoonBit")
      @http.Response::json({
        "ok": true,
        "greeting": env.greeting(),
        "name": name,
      })
    }
    _ => @http.Response::not_found()
  }
}
