///|
#derive(FromJson)
priv struct CounterRow {
  value : Int32
}

///|
/// SQLite-backed Durable Object using `AppEnv` directly via `@workers.FromEnv`.
pub struct Counter {
  ctx : @workers.DurableObjectContext
  app_name : String
}

///|
pub fn Counter::init(
  ctx : @workers.DurableObjectContext,
  env : AppEnv,
) -> Counter raise Error {
  let app_name = env.app_name()
  ctx.storage.transaction_sync(() => {
    let init_sql =
      #|CREATE TABLE IF NOT EXISTS counter_state (
      #|  id INTEGER PRIMARY KEY,
      #|  value INTEGER NOT NULL
      #|)
    let _ = ctx.storage.sql.exec(init_sql)
    let _ = ctx.storage.sql.exec(
      "INSERT OR IGNORE INTO counter_state (id, value) VALUES (1, 0)",
    )
  })
  { ctx, app_name, }
}

///|
pub fn Counter::get(self : Counter) -> Int32 raise Error {
  let q = @workers.SqlQuery::new()
  q <+ "SELECT value FROM counter_state WHERE id = \{1}"
  let row : CounterRow? = self.ctx.storage.sql.exec_query(q).one_as()
  match row {
    Some(r) => r.value
    None => 0
  }
}

///|
pub fn Counter::increment(self : Counter, delta : Int32) -> Int32 raise Error {
  let q = @workers.SqlQuery::new()
  q <+
    $|UPDATE counter_state
    $|SET value = value + \{delta}
    $|WHERE id = 1
    $|RETURNING value
  let row : CounterRow? = self.ctx.storage.sql.exec_query(q).one_as()
  match row {
    Some(r) => r.value
    None => fail("counter update returned no row")
  }
}

///|
pub fn Counter::status(self : Counter) -> Json raise Error {
  { "app": self.app_name, "value": self.get() }
}

///|
pub impl @workers.DurableObject for Counter with fn configure(cfg) {
  cfg.retryable((Counter::get, Counter::status))
}

///|
let app : @router.Router[AppEnv] = @router.Router::new()
  .get("/", (_req, env : AppEnv, _ctx) => {
    @http.Response::json({
      "app": env.app_name(),
      "routes": ["GET /counters/:name", "POST /counters/:name/inc?delta=1"],
    })
  })
  .get("/counters/:name", async fn(req, _env : AppEnv, ctx) {
    let name = req.param("name").unwrap_or("default")
    let stub = AppExports::from(ctx).counter().get_by_name(name)
    @http.Response::json(stub.status())
  })
  .post("/counters/:name/inc", async fn(req, _env : AppEnv, ctx) {
    let name = req.param("name").unwrap_or("default")
    let delta = req.query_int("delta", 1)
    let stub = AppExports::from(ctx).counter().get_by_name(name)
    let value = stub.increment(delta)
    @http.Response::json({ "name": name, "value": value })
  })

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
