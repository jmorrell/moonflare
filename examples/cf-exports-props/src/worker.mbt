///|
#derive(FromJson)
priv struct CounterRow {
  value : Int
}

///|
#derive(FromJson)
priv struct GreeterProps {
  prefix : String?
}

///|
/// SQLite-backed Durable Object invoked through `ctx.exports` (`AppExports`).
pub struct Counter {
  ctx : @workers.DurableObjectContext
}

///|
pub impl @workers.DurableObject for Counter

///|
pub fn Counter::init(
  ctx : @workers.DurableObjectContext,
  _env : AppEnv,
) -> Counter raise Error {
  let init_sql =
    #| CREATE TABLE IF NOT EXISTS counter_state (
    #|   id INTEGER PRIMARY KEY,
    #|   value INTEGER NOT NULL
    #| )
  let _ = ctx.storage.sql.exec(init_sql)
  let seed_sql =
    #| INSERT OR IGNORE INTO counter_state (id, value) VALUES (1, 0)
  let _ = ctx.storage.sql.exec(seed_sql)
  { ctx, }
}

///|
pub fn Counter::increment(self : Counter, delta : Int) -> Int raise Error {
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
pub fn Counter::get(self : Counter) -> Int raise Error {
  let row : CounterRow? = self.ctx.storage.sql
    .exec("SELECT value FROM counter_state WHERE id = 1")
    .one_as()
  match row {
    Some(r) => r.value
    None => 0
  }
}

///|
/// WorkerEntrypoint implementing BOTH `fetch()` (reading `ctx.props`) and RPC.
pub struct Greeter {
  ctx : @workers.ExecutionContext
}

///|
pub impl @workers.WorkerEntrypoint for Greeter

///|
pub fn Greeter::init(
  ctx : @workers.ExecutionContext,
  _env : AppEnv,
) -> Greeter {
  { ctx, }
}

///|
fn props_prefix(ctx : @workers.ExecutionContext) -> String {
  let parsed : GreeterProps? = Some(ctx.props_as()) catch { _ => None }
  match parsed {
    Some({ prefix: Some(s) }) => s
    _ => "Hello"
  }
}

///|
pub fn Greeter::fetch(
  self : Greeter,
  _req : @http.Request,
) -> @http.Response {
  let props = self.ctx.props()
  @http.Response::json({
    "message": "\{props_prefix(self.ctx)} from Greeter fetch",
    "props": props,
  })
}

///|
pub fn Greeter::greet(self : Greeter, name : String) -> String {
  "\{props_prefix(self.ctx)}, \{name}!"
}

///|
fn json_error(message : String, status~ : Int = 400) -> @http.Response {
  @http.Response::json({ "error": message }, status~)
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  let app_exports = AppExports::from(ctx)
  match (req.http_method, req.url.pathname) {
    (Get, "/flags") => {
      let flags = env.feature_flags() catch {
        err => return json_error(err.message(), status=500)
      }
      @http.Response::json(flags.unwrap_or(Json::null()))
    }
    (Get, "/counter/inc") => {
      let name = req.query("name").unwrap_or("default")
      let delta = match
        @workers.parse_int(req.query("delta").unwrap_or("1")) {
        Some(n) => n
        None => return json_error("invalid delta")
      }
      let stub = app_exports.counter().get_by_name(name)
      let value = stub.increment(delta) catch {
        err => return json_error("\{err}", status=500)
      }
      @http.Response::json({ "name": name, "value": value })
    }
    (Get, "/counter/get") => {
      let name = req.query("name").unwrap_or("default")
      let stub = app_exports.counter().get_by_name(name)
      let value = stub.get() catch {
        err => return json_error("\{err}", status=500)
      }
      @http.Response::json({ "name": name, "value": value })
    }
    (Get, "/greeter/fetch") => {
      let prefix = req.query("prefix").unwrap_or("Hello")
      let client = app_exports.greeter(props={ "prefix": prefix })
      client.fetch("http://internal/greeting") catch {
        err => json_error("greeter fetch failed: \{err}", status=502)
      }
    }
    (Get, "/greeter/fetch-no-props") => {
      let client = app_exports.greeter()
      client.fetch("http://internal/greeting") catch {
        err => json_error("greeter fetch failed: \{err}", status=502)
      }
    }
    (Get, "/greeter/greet") => {
      let name = req.query("name").unwrap_or("MoonBit")
      let prefix = req.query("prefix").unwrap_or("Hello")
      let client = app_exports.greeter(props={ "prefix": prefix })
      let greeting = client.greet(name) catch {
        err => return json_error("\{err}", status=502)
      }
      @http.Response::json({ "greeting": greeting })
    }
    (Get, "/greeter/greet-no-props") => {
      let name = req.query("name").unwrap_or("MoonBit")
      let client = app_exports.greeter()
      let greeting = client.greet(name) catch {
        err => return json_error("\{err}", status=502)
      }
      @http.Response::json({ "greeting": greeting })
    }
    _ => @http.Response::not_found()
  }
}
