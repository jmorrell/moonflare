///|
/// Zero-boilerplate MoonFlare Worker for `cf` + `@cloudflare/vite-plugin` v2.
/// Point `cloudflare.config.ts` directly at `./worker.mbt` and run `cf dev`,
/// `cf build`, or `cf deploy`.
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/") =>
      @http.Response::text("Hello from MoonFlare + cf + Vite!")
    (@http.Method::Get, "/json") => {
      let greeting = match (env.var_opt("GREETING") catch { _ => None }) {
        Some(v) => v
        None => "moonflare"
      }
      let body : Map[String, Json] = Map([])
      body.set("ok", Json::boolean(true))
      body.set("greeting", Json::string(greeting))
      @http.Response::json(Json::object(body))
    }
    (@http.Method::Post, "/echo") => @http.Response::bytes(req.bytes())
    _ => @http.Response::not_found()
  }
}
