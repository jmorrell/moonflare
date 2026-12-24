///|
/// Re-export the `Counter` Durable Object defined in `./counter/counter.mbt`
/// — the MoonBit equivalent of JS's `export { Counter } from "./counter"`.
/// `moonflare/vite` automatically discovers `Counter`, generates a Cloudflare
/// `DurableObject` subclass with RPC methods (`increment`, `get_count`,
/// `get_stats`) + `alarm()`, and exports it with zero `register()` boilerplate.
pub using @counter { type Counter }

///|
fn build_router() -> @router.Router[AppEnv] {
  let router : @router.Router[AppEnv] = @router.Router::new()
  router
  .post("/rooms/:name/inc", async fn(req, env, _ctx) {
    let name = req.param("name").unwrap_or("default")
    let delta = match req.query("by") {
      None => 1
      Some(raw) =>
        match @runtime.parse_int(raw) {
          Some(n) => n
          None =>
            return @http.Response::json(
              { "error": "invalid integer parameter: by" },
              status=400,
            )
        }
    }
    // Typed AppEnv: `env.counter()` resolves the `COUNTER` binding to a typed
    // `CounterNamespace`, whose `get_by_name` yields a `CounterStub` with
    // strongly-typed RPC methods (no raw `stub.rpc("increment", args=...)`).
    let stub = env.counter().get_by_name(name)
    let next = stub.increment(delta)
    @http.Response::json({ "room": name, "count": next })
  })
  .get("/rooms/:name/stats", async fn(req, env, _ctx) {
    let name = req.param("name").unwrap_or("default")
    let label = req.query("label").unwrap_or("summary")
    let stub = env.counter().get_by_name(name)
    let stats = stub.get_stats(label)
    @http.Response::json(stats)
  })
  .get("/rooms/:name", async fn(req, env, _ctx) {
    let name = req.param("name").unwrap_or("default")
    let stub = env.counter().get_by_name(name)
    let count = stub.get_count()
    @http.Response::json({ "room": name, "count": count })
  })
}

///|
let app : @router.Router[AppEnv] = build_router()

///|
/// Equivalent to JS's `export default { async fetch(req, env, ctx) { ... } }`.
/// `env` is the generated typed `AppEnv`; `moonflare/vite` wraps it with
/// `AppEnv::from(raw_env)` automatically.
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
