///|
/// Trait implemented by MoonBit values that can be bound as typed SQLite
/// parameters in `SqlQuery`, D1, and Durable Object `SqlStorage`.
pub(open) trait ToSqlValue {
  to_sql_value(Self) -> SqlValue
}

///|
pub impl ToSqlValue for SqlValue with to_sql_value(self) {
  self
}

///|
pub impl ToSqlValue for String with to_sql_value(self) {
  SqlValue::Text(self)
}

///|
pub impl ToSqlValue for Int with to_sql_value(self) {
  SqlValue::Int(self.to_int64())
}

///|
pub impl ToSqlValue for Int64 with to_sql_value(self) {
  SqlValue::Int(self)
}

///|
pub impl ToSqlValue for Double with to_sql_value(self) {
  SqlValue::Real(self)
}

///|
pub impl ToSqlValue for Bool with to_sql_value(self) {
  SqlValue::from_bool(self)
}

///|
pub impl ToSqlValue for Bytes with to_sql_value(self) {
  SqlValue::Blob(self)
}

///|
pub impl[T : ToSqlValue] ToSqlValue for T? with to_sql_value(self) {
  match self {
    Some(v) => v.to_sql_value()
    None => SqlValue::Null
  }
}

///|
/// Parameterized SQLite query builder supporting MoonBit 1.0 `<+` template
/// syntax. Shared by D1 (`D1Database`) and Durable Object SQLite (`SqlStorage`).
///
/// Every interpolated expression `\{expr}` emits a `?` placeholder and appends
/// `expr.to_sql_value()` to `params`, preventing SQL injection by construction.
///
/// ```moonbit
/// let q = @cf.SqlQuery::new()
/// q <+ $|SELECT id, name FROM users
///      $|WHERE active = \{true} AND id IN (\{q => q.write_in(ids)})
/// ```
pub struct SqlQuery {
  priv buf : StringBuilder
  priv params : Array[SqlValue]
}

///|
pub fn SqlQuery::new() -> SqlQuery {
  { buf: StringBuilder(), params: [] }
}

///|
/// Return the parameterized SQL text with `?` placeholders.
pub fn SqlQuery::sql(self : SqlQuery) -> String {
  self.buf.to_string()
}

///|
/// Return a copy of the collected typed bind parameters.
pub fn SqlQuery::params(self : SqlQuery) -> Array[SqlValue] {
  self.params.copy()
}

///|
/// Append literal SQL markup (invoked by MoonBit `<+`).
pub fn SqlQuery::write_string(self : SqlQuery, s : String) -> Unit {
  self.buf.write_string(s)
}

///|
/// Emit a `?` placeholder and push `value.to_sql_value()` onto the bind list
/// (invoked by MoonBit `<+` for every `\{expr}` interpolation).
pub fn[T : ToSqlValue] SqlQuery::write_string_interpolation(
  self : SqlQuery,
  value : T,
) -> Unit {
  self.buf.write_string("?")
  self.params.push(value.to_sql_value())
}

///|
/// Explicit escape hatch for appending dynamic trusted SQL identifiers or
/// clauses verbatim (never pass untrusted user input here).
pub fn SqlQuery::write_raw(self : SqlQuery, sql : String) -> Unit {
  self.buf.write_string(sql)
}

///|
/// Append a parameterized `IN (...)` value list:
/// - Non-empty: emits `?, ?, ...` and pushes each `v.to_sql_value()`.
/// - Empty `[]`: emits `SELECT NULL WHERE 0`, a valid SQLite empty-set subquery
///   that evaluates cleanly for both `col IN (...)` (false) and `col NOT IN (...)` (true).
pub fn[T : ToSqlValue] SqlQuery::write_in(
  self : SqlQuery,
  values : Array[T],
) -> Unit {
  if values.length() == 0 {
    self.buf.write_string("SELECT NULL WHERE 0")
  } else {
    for i = 0; i < values.length(); i = i + 1 {
      if i > 0 {
        self.buf.write_string(", ")
      }
      self.buf.write_string("?")
      self.params.push(values[i].to_sql_value())
    }
  }
}

///|
/// Bind a heterogeneous array of `ToSqlValue` parameters to a D1 prepared
/// statement (e.g. `stmt.bind_params(["alice", 42, true, (None : String?)])`).
pub fn D1PreparedStatement::bind_params(
  self : D1PreparedStatement,
  values : Array[&ToSqlValue],
) -> D1PreparedStatement raise CfError {
  let typed : Array[SqlValue] = Array(capacity=values.length())
  for v in values {
    typed.push(v.to_sql_value())
  }
  self.bind_typed(typed)
}

///|
/// Prepare a `SqlQuery` on D1 and bind its typed parameters.
pub fn D1Database::prepare_query(
  self : D1Database,
  q : SqlQuery,
) -> D1PreparedStatement raise CfError {
  let stmt = self.prepare(q.sql())
  if q.params.length() > 0 {
    stmt.bind_typed(q.params)
  } else {
    stmt
  }
}

///|
/// Prepare, bind, and execute a `SqlQuery` on D1, returning all rows (`all()`).
pub async fn D1Database::query(
  self : D1Database,
  q : SqlQuery,
) -> D1Result raise CfError {
  self.prepare_query(q).all()
}

///|
/// Execute a `SqlQuery` on D1 and decode every row into a typed MoonBit value.
pub async fn[T : @json.FromJson] D1Database::query_as(
  self : D1Database,
  q : SqlQuery,
) -> Array[T] raise Error {
  self.query(q).rows_as()
}

///|
/// Execute a `SqlQuery` on D1 and decode the first row into a typed MoonBit value.
pub async fn[T : @json.FromJson] D1Database::first_as(
  self : D1Database,
  q : SqlQuery,
) -> T? raise Error {
  self.prepare_query(q).first_as()
}

///|
/// Prepare, bind, and execute a mutating `SqlQuery` on D1 (`run()`).
pub async fn D1Database::run_query(
  self : D1Database,
  q : SqlQuery,
) -> D1Result raise CfError {
  self.prepare_query(q).run()
}
