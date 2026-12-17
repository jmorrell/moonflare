///|
/// Strongly-typed note model shared across the SQLite Durable Object RPC
/// boundary. `#derive(ToJson, FromJson)` lets `moonflare/vite` marshal `Note`
/// and `Array[Note]` over Workers RPC with zero manual JSON string building.
#derive(ToJson, FromJson, Eq)
pub(all) struct Note {
  id : Int32
  title : String
  body : String
  done : Int32
}

///|
/// SQLite-backed Durable Object defined in its own MoonBit package (`notes/`).
/// Re-exported from `worker.mbt` via `pub using @notes { type Notes }`.
pub struct Notes {
  ctx : @bindings.DurableObjectContext
}

///|
/// Explicit opt-in: marks `Notes` as a Cloudflare Durable Object and runs
/// once per instance wake-up to initialize the SQLite schema atomically inside
/// `ctx.storage.transaction_sync`, tracking `schema_version` in sync `storage.kv`.
pub impl @bindings.DurableObject for Notes with init(ctx, _env) {
  ctx.storage.transaction_sync(() => {
    let version : Int32 = match ctx.storage.kv.get_as("schema_version") {
      Some(v) => v
      None => 0
    }
    if version < 1 {
      let schema =
        #| CREATE TABLE IF NOT EXISTS notes (
        #|   id INTEGER PRIMARY KEY AUTOINCREMENT,
        #|   title TEXT NOT NULL,
        #|   body TEXT NOT NULL,
        #|   done INTEGER NOT NULL DEFAULT 0
        #| )
      let _ = ctx.storage.sql.exec(schema)
      ctx.storage.kv.put_value("schema_version", 1)
    }
  })
  { ctx, }
}

///|
/// Return the schema version recorded synchronously in `storage.kv`.
pub fn Notes::schema_version(self : Notes) -> Int32 raise Error {
  match self.ctx.storage.kv.get_as("schema_version") {
    Some(v) => v
    None => 0
  }
}

///|
/// Atomically insert two notes inside `ctx.storage.transaction_sync`.
/// If `fail_second` is true, raises after the first insert so SQLite rolls back
/// both the first insert and the KV update.
pub fn Notes::create_pair_atomic(
  self : Notes,
  first_title : String,
  second_title : String,
  fail_second : Bool,
) -> Int32 raise Error {
  self.ctx.storage.transaction_sync(() => {
    let insert_sql =
      #| INSERT INTO notes (title, body)
      #| VALUES (?, ?)
    let _ = self.ctx.storage.sql.exec(
      insert_sql,
      params=[Json::string(first_title), Json::string("tx-1")],
    )
    self.ctx.storage.kv.put("last_batch", Json::string(first_title))
    if fail_second {
      fail("simulated transaction_sync failure")
    }
    let _ = self.ctx.storage.sql.exec(
      insert_sql,
      params=[Json::string(second_title), Json::string("tx-2")],
    )
    self.ctx.storage.kv.put("last_batch", Json::string(second_title))
    2
  })
}

///|
/// Insert a new note and return the created row.
pub fn Notes::create_note(
  self : Notes,
  title : String,
  body : String,
) -> Json raise Error {
  let query =
    #| INSERT INTO notes (title, body)
    #| VALUES (?, ?)
    #| RETURNING id, title, body, done
  let res = self.ctx.storage.sql.exec(
    query,
    params=[Json::string(title), Json::string(body)],
  )
  match res.one() {
    Some(row) => row
    None => fail("failed to create note")
  }
}

///|
fn normalize_pagination(limit : Int32?, offset : Int32?) -> (Int32, Int32) {
  let effective_limit = match limit {
    Some(n) => if n < 1 { 1 } else if n > 200 { 200 } else { n }
    None => 50
  }
  let effective_offset = match offset {
    Some(n) => if n < 0 { 0 } else { n }
    None => 0
  }
  (effective_limit, effective_offset)
}

///|
/// Return notes ordered by insertion ID with bounded pagination
/// (`limit` defaults to 50, max 200; `offset` defaults to 0).
pub fn Notes::list_notes(
  self : Notes,
  limit? : Int32,
  offset? : Int32,
) -> Array[Json] raise Error {
  let (effective_limit, effective_offset) = normalize_pagination(limit, offset)
  let query =
    #| SELECT id, title, body, done
    #| FROM notes
    #| ORDER BY id ASC
    #| LIMIT ? OFFSET ?
  let res = self.ctx.storage.sql.exec(
    query,
    params=[
      Json::number(effective_limit.to_double()),
      Json::number(effective_offset.to_double()),
    ],
  )
  res.to_array()
}

///|
/// Toggle a note's `done` flag and return the updated row (or `None` if missing).
pub fn Notes::toggle_note(
  self : Notes,
  id : Int32,
) -> Json? raise Error {
  let query =
    #| UPDATE notes
    #| SET done = CASE WHEN done = 0 THEN 1 ELSE 0 END
    #| WHERE id = ?
    #| RETURNING id, title, body, done
  let res = self.ctx.storage.sql.exec(
    query,
    params=[Json::number(id.to_double())],
  )
  res.one()
}

///|
/// Delete a note by ID and return whether a row was removed.
pub fn Notes::delete_note(
  self : Notes,
  id : Int32,
) -> Bool raise Error {
  let query =
    #| DELETE FROM notes
    #| WHERE id = ?
    #| RETURNING id
  let res = self.ctx.storage.sql.exec(
    query,
    params=[Json::number(id.to_double())],
  )
  res.rows.length() > 0
}

///|
/// Return row counts and the SQLite database size in bytes.
pub fn Notes::stats(self : Notes) -> Json raise Error {
  let query =
    #| SELECT
    #|   COUNT(*) AS total,
    #|   COALESCE(SUM(done), 0) AS completed
    #| FROM notes
  let res = self.ctx.storage.sql.exec(query)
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

///|
/// Typed Workers RPC: fetch a single note by id as a strongly-typed `Note`
/// (`moonflare/vite` decodes the wire JSON back into `Note` via `FromJson`).
pub fn Notes::find_note(self : Notes, id : Int32) -> Note? raise Error {
  let query =
    #| SELECT id, title, body, done
    #| FROM notes
    #| WHERE id = ?
  let res = self.ctx.storage.sql.exec(
    query,
    params=[Json::number(id.to_double())],
  )
  res.one_as()
}

///|
/// Typed Workers RPC: return notes as a strongly-typed `Array[Note]` with
/// bounded pagination (`moonflare/vite` decodes the wire JSON back into
/// `Array[Note]`).
pub fn Notes::all_notes(
  self : Notes,
  limit? : Int32,
  offset? : Int32,
) -> Array[Note] raise Error {
  let (effective_limit, effective_offset) = normalize_pagination(limit, offset)
  let query =
    #| SELECT id, title, body, done
    #| FROM notes
    #| ORDER BY id ASC
    #| LIMIT ? OFFSET ?
  let res = self.ctx.storage.sql.exec(
    query,
    params=[
      Json::number(effective_limit.to_double()),
      Json::number(effective_offset.to_double()),
    ],
  )
  res.rows_as()
}
