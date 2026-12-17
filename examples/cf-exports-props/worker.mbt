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
pub fn Counter::increment(self : Counter, delta : Int32) -> Int32 raise Error {
  let sql =
    #| UPDATE counter_state
    #| SET value = value + ?
    #| WHERE id = 1
    #| RETURNING value
  let res = self.ctx.storage.sql.exec(
    sql,
    params=[Json::number(delta.to_double())],
  )
  match res.one() {
    Some(Object(row)) =>
      match row.get("value") {
        Some(Number(n, ..)) => n.to_int()
        _ => fail("counter value missing")
      }
    _ => fail("counter update returned no row")
  }
}

///|
pub fn Counter::get(self : Counter) -> Int32 raise Error {
  let sql =
    #| SELECT value FROM counter_state WHERE id = 1
  let res = self.ctx.storage.sql.exec(sql)
  match res.one() {
    Some(Object(row)) =>
      match row.get("value") {
        Some(Number(n, ..)) => n.to_int()
        _ => fail("counter value missing")
      }
    _ => 0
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
  match props {
    Object(m) =>
      match m.get("prefix") {
        Some(String(s)) => s
        _ => "Hello"
      }
    _ => "Hello"
  }
}

///|
pub fn Greeter::fetch(
  self : Greeter,
  _req : @http.Request,
) -> @http.Response {
  let props = self.ctx.props()
  let out : Map[String, Json] = Map([])
  out.set(
    "message",
    Json::string("\{props_prefix(props)} from Greeter fetch"),
  )
  out.set("props", props)
  @http.Response::json(Json::object(out))
}

///|
pub fn Greeter::greet(self : Greeter, name : String) -> String {
  let props = self.ctx.props()
  "\{props_prefix(props)}, \{name}!"
}

///|
fn json_error(message : String, status~ : Int32 = 400) -> @http.Response {
  @http.Response::json(
    Json::object(Map([("error", Json::string(message))])),
    status~,
  )
}

///|
fn query_or(req : @http.Request, key : String, fallback : String) -> String {
  match req.query(key) {
    Some(v) => v
    None => fallback
  }
}

///|
fn props_with_prefix(prefix : String) -> Json {
  Json::object(Map([("prefix", Json::string(prefix))]))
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
        @runtime.HostError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(match flags {
        Some(j) => j
        None => Json::null()
      })
    }
    (@http.Method::Get, "/counter/inc") => {
      let name = query_or(req, "name", "default")
      let delta = match @runtime.parse_int(query_or(req, "delta", "1")) {
        Some(n) => n
        None => return json_error("invalid delta")
      }
      let stub = app_exports.counter().get_by_name(name)
      let value = stub.increment(delta) catch {
        err => return json_error("\{err}", status=500)
      }
      @http.Response::json(
        Json::object(
          Map([
            ("name", Json::string(name)),
            ("value", Json::number(value.to_double())),
          ]),
        ),
      )
    }
    (@http.Method::Get, "/counter/get") => {
      let name = query_or(req, "name", "default")
      let stub = app_exports.counter().get_by_name(name)
      let value = stub.get() catch {
        err => return json_error("\{err}", status=500)
      }
      @http.Response::json(
        Json::object(
          Map([
            ("name", Json::string(name)),
            ("value", Json::number(value.to_double())),
          ]),
        ),
      )
    }
    (@http.Method::Get, "/greeter/fetch") => {
      let prefix = query_or(req, "prefix", "Hello")
      let client = app_exports.greeter(props=props_with_prefix(prefix))
      client.fetch("http://internal/greeting") catch {
        @runtime.HostError(msg) => json_error("greeter fetch failed: \{msg}", status=502)
      }
    }
    (@http.Method::Get, "/greeter/fetch-no-props") => {
      let client = app_exports.greeter()
      client.fetch("http://internal/greeting") catch {
        @runtime.HostError(msg) => json_error("greeter fetch failed: \{msg}", status=502)
      }
    }
    (@http.Method::Get, "/greeter/greet") => {
      let name = query_or(req, "name", "MoonBit")
      let prefix = query_or(req, "prefix", "Hello")
      let client = app_exports.greeter(props=props_with_prefix(prefix))
      let greeting = client.greet(name) catch {
        err => return json_error("\{err}", status=502)
      }
      @http.Response::json(
        Json::object(Map([("greeting", Json::string(greeting))])),
      )
    }
    (@http.Method::Get, "/greeter/greet-no-props") => {
      let name = query_or(req, "name", "MoonBit")
      let client = app_exports.greeter()
      let greeting = client.greet(name) catch {
        err => return json_error("\{err}", status=502)
      }
      @http.Response::json(
        Json::object(Map([("greeting", Json::string(greeting))])),
      )
    }
    _ => @http.Response::not_found()
  }
}
