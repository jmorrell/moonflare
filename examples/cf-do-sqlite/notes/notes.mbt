///|
/// SQLite-backed Durable Object defined in its own MoonBit package (`notes/`).
/// Re-exported from `worker.mbt` via `pub using @notes { type Notes }`.
pub struct Notes {
  ctx : @bindings.DurableObjectContext
}

///|
/// Runs once per Durable Object instance wake-up to initialize the SQLite schema.
pub async fn Notes::new(
  ctx : @bindings.DurableObjectContext,
) -> Notes raise Error {
  let _ = ctx.storage.sql.exec(
    "CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, body TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0)",
  )
  { ctx, }
}

///|
/// Insert a new note and return the created row.
pub async fn Notes::create_note(
  self : Notes,
  title : String,
  body : String,
) -> Json raise Error {
  let res = self.ctx.storage.sql.exec(
    "INSERT INTO notes (title, body) VALUES (?, ?) RETURNING id, title, body, done",
    params=[Json::string(title), Json::string(body)],
  )
  match res.one() {
    Some(row) => row
    None => Json::null()
  }
}

///|
/// Return all notes ordered by insertion ID.
pub async fn Notes::list_notes(self : Notes) -> Array[Json] raise Error {
  let res = self.ctx.storage.sql.exec(
    "SELECT id, title, body, done FROM notes ORDER BY id ASC",
  )
  res.to_array()
}

///|
/// Toggle a note's `done` flag and return the updated row (or `None` if missing).
pub async fn Notes::toggle_note(
  self : Notes,
  id : Int32,
) -> Json? raise Error {
  let res = self.ctx.storage.sql.exec(
    "UPDATE notes SET done = CASE WHEN done = 0 THEN 1 ELSE 0 END WHERE id = ? RETURNING id, title, body, done",
    params=[Json::number(id.to_double())],
  )
  res.one()
}

///|
/// Delete a note by ID and return whether a row was removed.
pub async fn Notes::delete_note(
  self : Notes,
  id : Int32,
) -> Bool raise Error {
  let res = self.ctx.storage.sql.exec(
    "DELETE FROM notes WHERE id = ? RETURNING id",
    params=[Json::number(id.to_double())],
  )
  res.rows.length() > 0
}

///|
/// Return row counts and the SQLite database size in bytes.
pub async fn Notes::stats(self : Notes) -> Json raise Error {
  let res = self.ctx.storage.sql.exec(
    "SELECT COUNT(*) AS total, COALESCE(SUM(done), 0) AS completed FROM notes",
  )
  let db_bytes = self.ctx.storage.sql.database_size()
  let out : Map[String, Json] = Map([])
  match res.one() {
    Some(Object(row)) => {
      match row.get("total") {
        Some(v) => out.set("total", v)
        None => out.set("total", Json::number(0.0))
      }
      match row.get("completed") {
        Some(v) => out.set("completed", v)
        None => out.set("completed", Json::number(0.0))
      }
    }
    _ => {
      out.set("total", Json::number(0.0))
      out.set("completed", Json::number(0.0))
    }
  }
  out.set("database_bytes", Json::number(db_bytes.to_double()))
  Json::object(out)
}
