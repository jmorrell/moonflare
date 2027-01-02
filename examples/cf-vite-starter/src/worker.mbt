///|
/// Zero-boilerplate Moonflare Worker for `cf` + `@cloudflare/vite-plugin` v2.
/// Point `cloudflare.config.ts` directly at `./src/worker.mbt` and run
/// `cf dev`, `cf build`, or `cf deploy`.
let app : @router.Router[AppEnv] = @router.Router::new()
  .get("/", fn(_req, _env : AppEnv, _ctx) {
    @http.Response::text("Hello from Moonflare + cf + Vite!")
  })
  .get("/json", (_req, env, _ctx) => {
    let greeting = env.greeting()
    @http.Response::json({ "ok": true, "greeting": greeting })
  })
  .post("/echo", async fn(req, _env, _ctx) { @http.Response::bytes(req.bytes()) })

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
