///|
#derive(Eq)
pub(all) struct D1Database {
  binding : String
}

///|
pub fn d1(env : @runtime.Env, binding : String) -> D1Database {
  let _ = env
  { binding, }
}

///|
pub(all) struct D1PreparedStatement {
  binding : String
  sql : String
  params : Array[Json]
}

///|
pub fn D1Database::prepare(
  self : D1Database,
  sql : String,
) -> D1PreparedStatement {
  { binding: self.binding, sql, params: [], }
}

///|
pub fn D1PreparedStatement::bind(
  self : D1PreparedStatement,
  params : Array[Json],
) -> D1PreparedStatement {
  { binding: self.binding, sql: self.sql, params, }
}

///|
pub fn D1PreparedStatement::bind_one(
  self : D1PreparedStatement,
  param : Json,
) -> D1PreparedStatement {
  let params : Array[Json] = []
  for p in self.params {
    params.push(p)
  }
  params.push(param)
  { binding: self.binding, sql: self.sql, params, }
}

///|
pub(all) struct D1Meta {
  changes : Int32
  last_row_id : Int64
  duration : Double
}

///|
pub(all) struct D1Result {
  results : Array[Json]
  success : Bool
  meta : D1Meta
}

///|
pub(all) struct D1ExecResult {
  count : Int32
  duration : Double
}

///|
fn d1_stmt_meta(self : D1PreparedStatement, extra : Map[String, Json]?) -> Json {
  let m = match extra {
    Some(e) => e
    None => meta_map()
  }
  m.set("binding", Json::string(self.binding))
  m.set("sql", Json::string(self.sql))
  m.set("params", Json::array(self.params))
  Json::object(m)
}

///|
fn default_d1_meta() -> D1Meta {
  { changes: 0, last_row_id: 0L, duration: 0.0, }
}

///|
fn parse_d1_meta(obj : Map[String, Json]) -> D1Meta {
  let m = match obj.get("meta") {
    Some(Object(inner)) => inner
    _ => Map([])
  }
  {
    changes: obj_get_int_or(m, "changes", 0),
    last_row_id: obj_get_int64_or(m, "last_row_id", 0L),
    duration: obj_get_double_or(m, "duration", 0.0),
  }
}

///|
fn parse_d1_result_obj(obj : Map[String, Json]) -> D1Result {
  let results : Array[Json] = []
  match obj.get("results") {
    Some(Array(arr)) =>
      for item in arr {
        results.push(item)
      }
    _ => ()
  }
  {
    results,
    success: obj_get_bool_or(obj, "success", true),
    meta: parse_d1_meta(obj),
  }
}

///|
pub async fn D1PreparedStatement::all(
  self : D1PreparedStatement,
) -> D1Result raise @runtime.HostError {
  let resp = @runtime.host_call("d1.all", d1_stmt_meta(self, None))
  let obj = parse_meta_object(resp.meta)
  parse_d1_result_obj(obj)
}

///|
pub async fn D1PreparedStatement::first(
  self : D1PreparedStatement,
  column? : String,
) -> Json? raise @runtime.HostError {
  let extra = meta_map()
  extra.set("column", opt_string_json(column))
  let resp = @runtime.host_call("d1.first", d1_stmt_meta(self, Some(extra)))
  let obj = parse_meta_object(resp.meta)
  if !obj_get_bool_or(obj, "found", true) {
    None
  } else {
    obj.get("result")
  }
}

///|
pub async fn D1PreparedStatement::run(
  self : D1PreparedStatement,
) -> D1Result raise @runtime.HostError {
  let resp = @runtime.host_call("d1.run", d1_stmt_meta(self, None))
  let obj = parse_meta_object(resp.meta)
  parse_d1_result_obj(obj)
}

///|
pub async fn D1Database::exec(
  self : D1Database,
  sql : String,
) -> D1ExecResult raise @runtime.HostError {
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("sql", Json::string(sql))
  let resp = @runtime.host_call("d1.exec", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  {
    count: obj_get_int_or(obj, "count", 0),
    duration: obj_get_double_or(obj, "duration", 0.0),
  }
}

///|
pub async fn D1Database::batch(
  self : D1Database,
  stmts : Array[D1PreparedStatement],
) -> Array[D1Result] raise @runtime.HostError {
  let statements : Array[Json] = []
  for stmt in stmts {
    let s = meta_map()
    s.set("sql", Json::string(stmt.sql))
    s.set("params", Json::array(stmt.params))
    statements.push(Json::object(s))
  }
  let m = meta_map()
  m.set("binding", Json::string(self.binding))
  m.set("statements", Json::array(statements))
  let resp = @runtime.host_call("d1.batch", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  let out : Array[D1Result] = []
  match obj.get("results") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Object(entry) => out.push(parse_d1_result_obj(entry))
          _ =>
            out.push({ results: [], success: false, meta: default_d1_meta(), })
        }
      }
    _ => ()
  }
  out
}
