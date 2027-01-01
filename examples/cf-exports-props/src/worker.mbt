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
  ctx : @bindings.DurableObjectContext
}

///|
pub impl @bindings.DurableObject for Counter with init(ctx, _env) {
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
  let q = @bindings.SqlQuery::new()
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
  ctx : @runtime.ExecutionContext
}

///|
pub impl @bindings.WorkerEntrypoint for Greeter with init(ctx, _env) {
  { ctx, }
}

///|
fn props_prefix(props : Json) -> String {
  let parsed : GreeterProps? = Some(@json.from_json(props)) catch { _ => None }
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
    "message": "\{props_prefix(props)} from Greeter fetch",
    "props": props,
  })
}

///|
pub fn Greeter::greet(self : Greeter, name : String) -> String {
  let props = self.ctx.props()
  "\{props_prefix(props)}, \{name}!"
}

///|
fn json_error(message : String, status~ : Int = 400) -> @http.Response {
  @http.Response::json({ "error": message }, status~)
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  let app_exports = AppExports::from(ctx)
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/flags") => {
      let flags = env.feature_flags() catch {
        err => return json_error(err.message(), status=500)
      }
      @http.Response::json(flags.unwrap_or(Json::null()))
    }
    (@http.Method::Get, "/counter/inc") => {
      let name = req.query("name").unwrap_or("default")
      let delta = match
        @runtime.parse_int(req.query("delta").unwrap_or("1")) {
        Some(n) => n
        None => return json_error("invalid delta")
      }
      let stub = app_exports.counter().get_by_name(name)
      let value = stub.increment(delta) catch {
        err => return json_error("\{err}", status=500)
      }
      @http.Response::json({ "name": name, "value": value })
    }
    (@http.Method::Get, "/counter/get") => {
      let name = req.query("name").unwrap_or("default")
      let stub = app_exports.counter().get_by_name(name)
      let value = stub.get() catch {
        err => return json_error("\{err}", status=500)
      }
      @http.Response::json({ "name": name, "value": value })
    }
    (@http.Method::Get, "/greeter/fetch") => {
      let prefix = req.query("prefix").unwrap_or("Hello")
      let client = app_exports.greeter(props={ "prefix": prefix })
      client.fetch("http://internal/greeting") catch {
        err => json_error("greeter fetch failed: \{err}", status=502)
      }
    }
    (@http.Method::Get, "/greeter/fetch-no-props") => {
      let client = app_exports.greeter()
      client.fetch("http://internal/greeting") catch {
        err => json_error("greeter fetch failed: \{err}", status=502)
      }
    }
    (@http.Method::Get, "/greeter/greet") => {
      let name = req.query("name").unwrap_or("MoonBit")
      let prefix = req.query("prefix").unwrap_or("Hello")
      let client = app_exports.greeter(props={ "prefix": prefix })
      let greeting = client.greet(name) catch {
        err => return json_error("\{err}", status=502)
      }
      @http.Response::json({ "greeting": greeting })
    }
    (@http.Method::Get, "/greeter/greet-no-props") => {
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
