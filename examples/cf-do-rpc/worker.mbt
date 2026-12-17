///|
/// Re-export the `Counter` Durable Object defined in `./counter/counter.mbt`
/// — the MoonBit equivalent of JS's `export { Counter } from "./counter"`.
/// `moonflare/vite` automatically discovers `Counter`, generates a Cloudflare
/// `DurableObject` subclass with RPC methods (`increment`, `get_count`,
/// `get_stats`) + `alarm()`, and exports it with zero `register()` boilerplate.
pub using @counter { type Counter }

///|
fn build_router() -> @router.Router {
  @router.Router::new()
  .post("/rooms/:name/inc", async fn(req, env, _ctx) {
    let name = match req.param("name") {
      Some(v) => v
      None => "default"
    }
    let delta = match req.query("by") {
      None => 1
      Some(raw) =>
        match @runtime.parse_int(raw) {
          Some(n) => n
          None =>
            return @http.Response::json(
              Json::object(
                Map([("error", Json::string("invalid integer parameter: by"))]),
              ),
              status=400,
            )
        }
    }
    // Typed AppEnv: `env.counter()` resolves the `COUNTER` binding to a typed
    // `CounterNamespace`, whose `get_by_name` yields a `CounterStub` with
    // strongly-typed RPC methods (no raw `stub.rpc("increment", args=...)`).
    let app = AppEnv::from(env)
    let stub = app.counter().get_by_name(name)
    let next = stub.increment(delta)
    let body : Map[String, Json] = Map([])
    body.set("room", Json::string(name))
    body.set("count", Json::number(next.to_double()))
    @http.Response::json(Json::object(body))
  })
  .get("/rooms/:name/stats", async fn(req, env, _ctx) {
    let name = match req.param("name") {
      Some(v) => v
      None => "default"
    }
    let label = match req.query("label") {
      Some(v) => v
      None => "summary"
    }
    let stub = AppEnv::from(env).counter().get_by_name(name)
    let stats = stub.get_stats(label)
    @http.Response::json(stats)
  })
  .get("/rooms/:name", async fn(req, env, _ctx) {
    let name = match req.param("name") {
      Some(v) => v
      None => "default"
    }
    let stub = AppEnv::from(env).counter().get_by_name(name)
    let count = stub.get_count()
    let body : Map[String, Json] = Map([])
    body.set("room", Json::string(name))
    body.set("count", Json::number(count.to_double()))
    @http.Response::json(Json::object(body))
  })
}

///|
let app : @router.Router = build_router()

///|
/// Equivalent to JS's `export default { async fetch(req, env, ctx) { ... } }`.
/// `env` is the generated typed `AppEnv`; `moonflare/vite` wraps it with
/// `AppEnv::from(raw_env)` automatically.
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  app.handle(req, env.env(), ctx)
}
