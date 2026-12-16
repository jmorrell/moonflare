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
      Some(raw) =>
        match @runtime.parse_int(raw) {
          Some(n) => n
          None => 1
        }
      None => 1
    }
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(name)
    let next = stub.rpc("increment", args=[Json::number(delta.to_double())])
    let body : Map[String, Json] = Map([])
    body.set("room", Json::string(name))
    body.set("count", next)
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
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(name)
    let stats = stub.rpc("get_stats", args=[Json::string(label)])
    @http.Response::json(stats)
  })
  .get("/rooms/:name", async fn(req, env, _ctx) {
    let name = match req.param("name") {
      Some(v) => v
      None => "default"
    }
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(name)
    let count = stub.rpc("get_count")
    let body : Map[String, Json] = Map([])
    body.set("room", Json::string(name))
    body.set("count", count)
    @http.Response::json(Json::object(body))
  })
}

///|
let app : @router.Router = build_router()

///|
/// Equivalent to JS's `export default { async fetch(req, env, ctx) { ... } }`.
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
