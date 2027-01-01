///|
/// Row stored inside a user's SQLite-backed `UserVault` Durable Object.
/// SQLite `NULL` columns decode cleanly into `Option[T]` via `decode_sql_row`
/// (shared by `one_as` and `rows_as`).
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct StoredBookmark {
  id : String
  url : String
  title : String
  status : String
  excerpt : String?
  starred : Int32
  updated_at : Int64
}

///|
/// Note row stored inside the user's `UserVault` SQLite database.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct StoredNote {
  id : String
  bookmark_id : String
  quote : String
  comment : String?
  created_at : Int64
}

///|
/// Per-user SQLite Durable Object:
/// - Runs atomic SQLite + synchronous KV (`ctx.storage.kv`) migrations in `init`
/// - Uses `SqlQuery <+` (`write_in`, dynamic `<+` filters, `Option[T]`) for safe SQL
/// - Declares retry-safe RPC methods via `configure(cfg)`
/// - Accepts hibernatable WebSockets with lossless `StructuredValue` attachments
/// - Drains pending search-index work in `alarm()`
pub struct UserVault {
  ctx : @workers.DurableObjectContext
  env : AppEnv
  mut cached_total : Int32
}

///|
pub fn UserVault::init(
  ctx : @workers.DurableObjectContext,
  env : AppEnv,
) -> UserVault raise Error {
  let total = ctx.storage.transaction_sync(() => {
    let version : Int32 = ctx.storage.kv.get_as("schema_version").unwrap_or(0)
    if version < 1 {
      let schema =
        #| CREATE TABLE IF NOT EXISTS bookmarks (
        #|   id TEXT PRIMARY KEY NOT NULL,
        #|   url TEXT UNIQUE NOT NULL,
        #|   title TEXT NOT NULL,
        #|   status TEXT NOT NULL DEFAULT 'inbox',
        #|   excerpt TEXT,
        #|   starred INTEGER NOT NULL DEFAULT 0,
        #|   updated_at INTEGER NOT NULL
        #| );
        #| CREATE TABLE IF NOT EXISTS notes (
        #|   id TEXT PRIMARY KEY NOT NULL,
        #|   bookmark_id TEXT NOT NULL,
        #|   quote TEXT NOT NULL,
        #|   comment TEXT,
        #|   created_at INTEGER NOT NULL
        #| );
        #| CREATE TABLE IF NOT EXISTS pending_index_sync (
        #|   bookmark_id TEXT PRIMARY KEY NOT NULL,
        #|   queued_at INTEGER NOT NULL
        #| );
      let _ = ctx.storage.sql.exec(schema)
      ctx.storage.kv.put_value("schema_version", 1)
    }
    match (ctx.storage.kv.get_as("cached_total") : Int32?) {
      Some(n) => n
      None => {
        let count = match
          ctx.storage.sql.exec_raw("SELECT COUNT(*) FROM bookmarks").one() {
          Some([Int(n)]) => n.to_int()
          _ => 0
        }
        ctx.storage.kv.put_value("cached_total", count)
        count
      }
    }
  })
  { ctx, env, cached_total: total, }
}

///|
/// Declare idempotent read RPC methods safe for Cloudflare `retryable()`.
/// Methods with optional labelled arguments use a typed arrow wrapper
/// (eta-expansion) because MoonBit requires direct application for labelled
/// parameters.
pub impl @workers.DurableObject for UserVault with fn configure(cfg) {
  cfg.retryable(UserVault::get_bookmark)
  cfg.retryable(
    (
      UserVault::find_bookmarks_by_ids,
      (s : UserVault) => s.search_bookmarks(),
    ),
  )
}

///|
/// Insert or update a bookmark using `SqlQuery <+`, enqueue a pending index
/// row inside `transaction_sync`, and schedule the DO alarm.
pub async fn UserVault::save_bookmark(
  self : UserVault,
  id : String,
  url : String,
  title : String,
  excerpt : String?,
  starred : Bool,
) -> StoredBookmark raise Error {
  let now = @workers.now_ms()
  let (bookmark, total) = self.ctx.storage.transaction_sync(() => {
    let q = @cf.SqlQuery::new()
    q <+
      $|INSERT INTO bookmarks (id, url, title, status, excerpt, starred, updated_at)
      $|VALUES (\{id}, \{url}, \{title}, \{"inbox"}, \{excerpt}, \{starred}, \{now})
      $|ON CONFLICT(url) DO UPDATE SET
      $|  title = excluded.title,
      $|  excerpt = excluded.excerpt,
      $|  status = 'inbox',
      $|  updated_at = excluded.updated_at
      $|RETURNING id, url, title, status, excerpt, starred, updated_at
    let res = self.ctx.storage.sql.exec_query(q)
    let row : StoredBookmark = match res.one_as() {
      Some(b) => b
      None => fail("bookmark upsert returned no row")
    }
    let sync_q = @cf.SqlQuery::new()
    sync_q <+
      $|INSERT OR REPLACE INTO pending_index_sync (bookmark_id, queued_at)
      $|VALUES (\{row.id}, \{now})
    let _ = self.ctx.storage.sql.exec_query(sync_q)
    self.ctx.storage.kv.put_value("last_saved_id", row.id)
    let count = match
      self.ctx.storage.sql.exec_raw("SELECT COUNT(*) FROM bookmarks").one() {
      Some([Int(n)]) => n.to_int()
      _ => 0
    }
    self.ctx.storage.kv.put_value("cached_total", count)
    (row, count)
  })
  self.cached_total = total
  if self.ctx.storage.get_alarm() is None {
    self.ctx.storage.set_alarm(now + 2_000L)
  }
  self.broadcast_sync_event("bookmark.saved", bookmark.id)
  bookmark
}

///|
/// Fetch a single bookmark by ID (`NULL` excerpt decodes cleanly to `None`).
pub fn UserVault::get_bookmark(
  self : UserVault,
  id : String,
) -> StoredBookmark? raise Error {
  let q = @cf.SqlQuery::new()
  q <+
    $|SELECT id, url, title, status, excerpt, starred, updated_at
    $|FROM bookmarks
    $|WHERE id = \{id}
  self.ctx.storage.sql.exec_query(q).one_as()
}

///|
/// Batch-fetch bookmarks by ID list using `SqlQuery::write_in`.
/// Even when `ids` is empty `[]`, `write_in` emits `SELECT NULL WHERE 0` so
/// SQLite never sees an invalid `IN ()` syntax error.
pub fn UserVault::find_bookmarks_by_ids(
  self : UserVault,
  ids : Array[String],
) -> Array[StoredBookmark] raise Error {
  let q = @cf.SqlQuery::new()
  q <+
    $|SELECT id, url, title, status, excerpt, starred, updated_at
    $|FROM bookmarks
    $|WHERE id IN (\{q => q.write_in(ids)})
    $|ORDER BY updated_at DESC
  self.ctx.storage.sql.exec_query(q).rows_as()
}

///|
/// Build a dynamic parameterized `SqlQuery <+` directly with `if ... { q <+ ... }`.
/// Notice the `LIKE` pattern is assembled outside SQL quotes (`let pattern = "%\{term}%"`)
/// so the value binds as `?` (enforced by both the build-time lint and `SqlQuery::validate`).
pub fn build_bookmark_search_query(
  status? : String,
  query_text? : String,
  starred_only? : Bool,
  limit? : Int32,
) -> @cf.SqlQuery {
  let q = @cf.SqlQuery::new()
  q <+
    $|SELECT id, url, title, status, excerpt, starred, updated_at
    $|FROM bookmarks
    $|WHERE 1 = 1

  if status is Some(st) {
    q <+ " AND status = \{st}"
  }
  if starred_only is Some(true) {
    q <+ " AND starred = \{true}"
  }
  if query_text is Some(term) && term.length() > 0 {
    let pattern = "%\{term}%"
    q <+ " AND (title LIKE \{pattern} OR excerpt LIKE \{pattern})"
  }
  let capped = match limit {
    Some(n) if n > 0 && n <= 100 => n
    _ => 25
  }
  q <+ " ORDER BY updated_at DESC LIMIT \{capped}"
  q
}

///|
/// Execute the dynamic parameterized search query against DO SQLite.
pub fn UserVault::search_bookmarks(
  self : UserVault,
  status? : String,
  query_text? : String,
  starred_only? : Bool,
  limit? : Int32,
) -> Array[StoredBookmark] raise Error {
  let q = build_bookmark_search_query(status?, query_text?, starred_only?, limit?)
  self.ctx.storage.sql.exec_query(q).rows_as()
}

///|
/// Inspect raw SQLite storage classes (`SqlValue`) via `exec_params`, plus
/// report database byte size.
pub fn UserVault::storage_summary(
  self : UserVault,
  status : String,
) -> Json raise Error {
  let raw = self.ctx.storage.sql.exec_params(
    "SELECT COUNT(*), COALESCE(MAX(updated_at), 0) FROM bookmarks WHERE status = ?",
    [status],
  )
  let (count, latest_ts) = match raw.one() {
    Some([Int(c), Int(ts)]) => (c, ts)
    _ => (0L, 0L)
  }
  let db_bytes = self.ctx.storage.sql.database_size()
  {
    "status": status,
    "count": count.to_double(),
    "latest_updated_at": latest_ts.to_double(),
    "database_bytes": db_bytes.to_double(),
  }
}

///|
/// Unified `@http.Request -> @http.Response` handler directly on the Durable
/// Object, supporting both WebSocket Hibernation upgrades and REST calls.
pub impl @workers.DurableObject for UserVault with fn fetch(self, req) {
  match (req.http_method, req.url.pathname) {
    (Get, "/ws") => {
      let is_upgrade = match req.header("upgrade") {
        Some(v) => v.to_lower() == "websocket"
        None => false
      }
      if !is_upgrade {
        return @http.Response::text(
          "Expected Upgrade: websocket",
          status=426,
          headers={ "upgrade": "websocket" },
        )
      }
      let device_id = req.query("device").unwrap_or("web")
      let (client, server) = @http.WebSocketPair::new()
      self.ctx.accept_websocket(server, tags=["sync", "device:" + device_id])
      self.ctx.set_websocket_auto_response("ping", "pong")
      // Store lossless structured metadata (Date + Bytes + Strings) across hibernation
      let attachment : @workers.StructuredValue = Object({
        "device_id": String(device_id),
        "connected_at": Date(@workers.now_ms()),
        "nonce": Bytes(b"\x01\x02\x03\x04"),
      })
      server.serialize_attachment_structured(attachment)
      @http.websocket_upgrade_response(client)
    }
    (Get, "/bookmarks") => {
      let bookmarks = self.search_bookmarks(
        status?=req.query("status"),
        query_text?=req.query("q"),
      )
      @http.Response::json_value(bookmarks)
    }
    _ => @http.Response::not_found()
  }
}

///|
fn UserVault::broadcast_sync_event(
  self : UserVault,
  event : String,
  bookmark_id : String,
) -> Unit {
  let payload : Json = { "event": event, "bookmark_id": bookmark_id }
  let text = payload.stringify()
  let sockets = self.ctx.get_websockets(tag="sync") catch { _ => return }
  for ws in sockets {
    ws.send_text(text) catch {
      _ => ()
    }
  }
}

///|
/// Handle incoming frames on hibernated sync sockets, restoring lossless
/// `StructuredValue` device metadata across evictions.
pub impl @workers.DurableObject for UserVault with fn web_socket_message(
  self,
  ws,
  message,
) {
  let device_id = match
    (ws.deserialize_attachment_structured() catch { _ => None }) {
    Some(Object(m)) =>
      match m.get("device_id") {
        Some(String(id)) => id
        _ => "unknown"
      }
    _ => "unknown"
  }
  match message {
    Text(text) => {
      let ack : Json = { "from": device_id, "echo": text }
      for peer in (self.ctx.get_websockets(tag="sync") catch { _ => [] }) {
        peer.send_text(ack.stringify()) catch {
          _ => ()
        }
      }
    }
    Binary(bytes) => ws.send_bytes(bytes) catch { _ => () }
  }
}

///|
pub impl @workers.DurableObject for UserVault with fn web_socket_close(
  _self,
  ws,
  code,
  reason,
  _was_clean,
) {
  ws.close(code~, reason~) catch {
    _ => ws.close(code=1000, reason="") catch { _ => () }
  }
}

///|
/// Background alarm: drain pending search re-indexing work and push a batch to
/// the `INDEX_QUEUE` binding so heavy embedding work runs outside the DO.
pub impl @workers.DurableObject for UserVault with fn alarm(self) {
  let pending_q = @cf.SqlQuery::new()
  pending_q <+
    "SELECT bookmark_id FROM pending_index_sync ORDER BY queued_at ASC LIMIT \{20}"
  let raw = self.ctx.storage.sql.exec_query_raw(pending_q)
  let ids : Array[String] = []
  for row in raw.rows {
    match row.get(0) {
      Some(Text(id)) => ids.push(id)
      _ => ()
    }
  }
  if ids.length() == 0 {
    self.ctx.storage.delete_alarm()
    return
  }
  let queue = self.env.index_queue()
  let jobs : Array[IndexJob] = ids.map(fn(id) {
    { user_id: self.ctx.do_name.unwrap_or(self.ctx.do_id), bookmark_id: id, }
  })
  let _ = queue.send_batch_values(jobs)
  let clear_q = @cf.SqlQuery::new()
  clear_q <+
    "DELETE FROM pending_index_sync WHERE bookmark_id IN (\{q => q.write_in(ids)})"
  let _ = self.ctx.storage.sql.exec_query(clear_q)
}

///|
/// Outer-Worker helper showing typed `UserVaultStub::fetch` via `ctx.exports`
/// (e.g. WebSocket upgrades or REST passthrough).
pub async fn forward_user_sync_socket(
  req : @http.Request,
  ctx : @workers.ExecutionContext,
  user_id : String,
) -> @http.Response raise Error {
  let vault = AppExports::from(ctx).user_vault().get_by_name(user_id)
  vault.fetch(req.with_pathname("/ws"))
}
