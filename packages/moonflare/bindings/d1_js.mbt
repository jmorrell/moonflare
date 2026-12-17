///|
extern "js" fn js_d1_prepare_bind(
  db : @runtime.JsAny,
  sql : String,
  params : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (db, sql, params) => {
  #|   const stmt = db.prepare(sql);
  #|   return params.length > 0 ? stmt.bind(...params) : stmt;
  #| }

///|
extern "js" fn js_d1_stmt_all(stmt : @runtime.JsAny) -> @runtime.JsAny =
  #| (stmt) => stmt.all()

///|
extern "js" fn js_d1_stmt_run(stmt : @runtime.JsAny) -> @runtime.JsAny =
  #| (stmt) => stmt.run()

///|
extern "js" fn js_d1_stmt_first(
  stmt : @runtime.JsAny,
  col : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (stmt, col) => col != null ? stmt.first(col) : stmt.first()

///|
extern "js" fn js_d1_exec(db : @runtime.JsAny, sql : String) -> @runtime.JsAny =
  #| (db, sql) => db.exec(sql)

///|
extern "js" fn js_d1_batch(
  db : @runtime.JsAny,
  stmts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (db, stmts) => db.batch(stmts)

///|
pub struct D1Database {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn d1(env : @runtime.Env, binding : String) -> D1Database {
  { binding, env, }
}

///|
pub struct D1PreparedStatement {
  binding : String
  sql : String
  params : Array[Json]
  priv env : @runtime.Env
}

///|
pub fn D1Database::prepare(
  self : D1Database,
  sql : String,
) -> D1PreparedStatement {
  { binding: self.binding, sql, params: [], env: self.env, }
}

///|
pub fn D1PreparedStatement::bind(
  self : D1PreparedStatement,
  params : Array[Json],
) -> D1PreparedStatement {
  { binding: self.binding, sql: self.sql, params, env: self.env, }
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
  { binding: self.binding, sql: self.sql, params, env: self.env, }
}

///|
fn d1_params_to_js(params : Array[Json]) -> @runtime.JsAny {
  let arr = js_array_new()
  for p in params {
    js_array_push(arr, @runtime.json_to_js_val(p))
  }
  arr
}

///|
fn parse_js_d1_result(res : @runtime.JsAny) -> D1Result {
  let js_rows = js_obj_prop(res, "results")
  let results : Array[Json] = []
  let len = js_array_len(js_rows)
  for i = 0; i < len; i = i + 1 {
    results.push(@runtime.js_val_to_json(js_array_get(js_rows, i)))
  }
  let meta_obj = js_obj_prop(res, "meta")
  let meta : D1Meta = {
    changes: js_prop_int_or(meta_obj, "changes", 0),
    last_row_id: js_prop_int64_or(meta_obj, "last_row_id", 0L),
    duration: js_prop_double_or(meta_obj, "duration", 0.0),
  }
  { results, success: js_prop_bool_or(res, "success", true), meta, }
}

///|
pub async fn D1PreparedStatement::all(
  self : D1PreparedStatement,
) -> D1Result raise @runtime.HostError {
  let db = self.env.js_binding(self.binding)
  let stmt = js_d1_prepare_bind(db, self.sql, d1_params_to_js(self.params))
  let res = @runtime.await_js(js_d1_stmt_all(stmt))
  parse_js_d1_result(res)
}

///|
pub async fn D1PreparedStatement::first(
  self : D1PreparedStatement,
  column? : String,
) -> Json? raise @runtime.HostError {
  let db = self.env.js_binding(self.binding)
  let stmt = js_d1_prepare_bind(db, self.sql, d1_params_to_js(self.params))
  let col_arg = match column {
    Some(c) => js_from_string(c)
    None => @runtime.js_undefined()
  }
  let res = @runtime.await_js(js_d1_stmt_first(stmt, col_arg))
  if @runtime.js_is_nullish(res) {
    None
  } else {
    Some(@runtime.js_val_to_json(res))
  }
}

///|
pub async fn D1PreparedStatement::run(
  self : D1PreparedStatement,
) -> D1Result raise @runtime.HostError {
  let db = self.env.js_binding(self.binding)
  let stmt = js_d1_prepare_bind(db, self.sql, d1_params_to_js(self.params))
  let res = @runtime.await_js(js_d1_stmt_run(stmt))
  parse_js_d1_result(res)
}

///|
pub async fn D1Database::exec(
  self : D1Database,
  sql : String,
) -> D1ExecResult raise @runtime.HostError {
  let db = self.env.js_binding(self.binding)
  let res = @runtime.await_js(js_d1_exec(db, sql))
  {
    count: js_prop_int_or(res, "count", 0),
    duration: js_prop_double_or(res, "duration", 0.0),
  }
}

///|
pub async fn D1Database::batch(
  self : D1Database,
  stmts : Array[D1PreparedStatement],
) -> Array[D1Result] raise @runtime.HostError {
  let db = self.env.js_binding(self.binding)
  let js_stmts = js_array_new()
  for s in stmts {
    js_array_push(
      js_stmts,
      js_d1_prepare_bind(db, s.sql, d1_params_to_js(s.params)),
    )
  }
  let res = @runtime.await_js(js_d1_batch(db, js_stmts))
  let out : Array[D1Result] = []
  let len = js_array_len(res)
  for i = 0; i < len; i = i + 1 {
    out.push(parse_js_d1_result(js_array_get(res, i)))
  }
  out
}
