///|
/// Row stored inside a user's SQLite-backed `UserArchive` Durable Object.
/// SQLite `NULL` columns decode cleanly into `Option[T]` via `decode_sql_row`
/// (shared by `one_as` and `rows_as`).
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ArchivedArticle {
  id : String
  url : String
  title : String
  status : String
  excerpt : String?
  starred : Int32
  updated_at : Int64
}

///|
/// Highlight row stored inside the user's `UserArchive` SQLite database.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct StoredHighlight {
  id : String
  article_id : String
  quote : String
  note : String?
  created_at : Int64
}

///|
/// Per-user Durable Object modeled on Magpie's `TenantLibrary`:
/// - Runs atomic SQLite + synchronous KV migrations in `init`
/// - Uses `SqlQuery <+` (`write_in`, `append`, `Option[T]`) for safe queries
/// - Accepts hibernatable WebSockets with lossless `StructuredValue` attachments
/// - Runs deferred search-index reconciliation in `alarm()`
pub struct UserArchive {
  ctx : @bindings.DurableObjectContext
  env : @runtime.Env
  mut cached_total : Int32
}

///|
pub impl @bindings.DurableObject for UserArchive with fn init(ctx, env) {
  ctx.storage.transaction_sync(() => {
    let version : Int32 = ctx.storage.kv.get_as("schema_version").unwrap_or(0)
    if version < 1 {
      let schema =
        #| CREATE TABLE IF NOT EXISTS articles (
        #|   id TEXT PRIMARY KEY NOT NULL,
        #|   url TEXT UNIQUE NOT NULL,
        #|   title TEXT NOT NULL,
        #|   status TEXT NOT NULL DEFAULT 'library',
        #|   excerpt TEXT,
        #|   starred INTEGER NOT NULL DEFAULT 0,
        #|   updated_at INTEGER NOT NULL
        #| );
        #| CREATE TABLE IF NOT EXISTS highlights (
        #|   id TEXT PRIMARY KEY NOT NULL,
        #|   article_id TEXT NOT NULL,
        #|   quote TEXT NOT NULL,
        #|   note TEXT,
        #|   created_at INTEGER NOT NULL
        #| );
        #| CREATE TABLE IF NOT EXISTS pending_search_sync (
        #|   article_id TEXT PRIMARY KEY NOT NULL,
        #|   queued_at INTEGER NOT NULL
        #| );
      let _ = ctx.storage.sql.exec(schema)
      ctx.storage.kv.put_value("schema_version", 1)
    }
  })
  // Hydrate async storage state under `block_concurrency_while` before serving
  // any incoming requests or RPC calls.
  let total = ctx.block_concurrency_while(async fn() {
    let seeded : Int32? = ctx.storage.get_as("cached_total")
    match seeded {
      Some(n) => n
      None => {
        let res = ctx.storage.sql.exec("SELECT COUNT(*) AS n FROM articles")
        let count = match res.one() {
          Some(Object(row)) =>
            match row.get("n") {
              Some(Number(n, ..)) => n.to_int()
              _ => 0
            }
          _ => 0
        }
        ctx.storage.put_value("cached_total", count)
        count
      }
    }
  })
  { ctx, env, cached_total: total, }
}

///|
/// Declare idempotent read RPC methods safe for Cloudflare `retryable()`.
/// Methods with optional labelled arguments use a typed arrow wrapper since
/// MoonBit requires direct application for labelled parameters.
pub impl @bindings.DurableObject for UserArchive with fn configure(cfg) {
  cfg.retryable(UserArchive::get_article)
  cfg.retryable(
    (
      UserArchive::find_articles_by_ids,
      (s : UserArchive) => s.search_articles(),
    ),
  )
}

///|
/// Insert or update an article using `SqlQuery <+`, track a pending search
/// re-index inside `transaction_sync`, and schedule the DO alarm.
pub async fn UserArchive::save_article(
  self : UserArchive,
  id : String,
  url : String,
  title : String,
  excerpt : String?,
  starred : Bool,
) -> ArchivedArticle raise Error {
  let now = @runtime.now_ms()
  let article = self.ctx.storage.transaction_sync(() => {
    let q = @bindings.SqlQuery::new()
    q <+
      $|INSERT INTO articles (id, url, title, status, excerpt, starred, updated_at)
      $|VALUES (\{id}, \{url}, \{title}, \{"library"}, \{excerpt}, \{starred}, \{now})
      $|ON CONFLICT(url) DO UPDATE SET
      $|  title = excluded.title,
      $|  excerpt = excluded.excerpt,
      $|  status = 'library',
      $|  updated_at = excluded.updated_at
      $|RETURNING id, url, title, status, excerpt, starred, updated_at
    let res = self.ctx.storage.sql.exec_query(q)
    let row : ArchivedArticle = match res.one_as() {
      Some(a) => a
      None => fail("article upsert returned no row")
    }
    let sync_q = @bindings.SqlQuery::new()
    sync_q <+
      $|INSERT OR REPLACE INTO pending_search_sync (article_id, queued_at)
      $|VALUES (\{row.id}, \{now})
    let _ = self.ctx.storage.sql.exec_query(sync_q)
    self.ctx.storage.kv.put_value("last_saved_id", row.id)
    row
  })
  self.cached_total = self.cached_total + 1
  if self.ctx.storage.get_alarm() is None {
    self.ctx.storage.set_alarm(now + 2_000L)
  }
  self.broadcast_sync_event("article.saved", article.id)
  article
}

///|
/// Fetch a single article by ID (`NULL` excerpt decodes cleanly to `None`).
pub fn UserArchive::get_article(
  self : UserArchive,
  id : String,
) -> ArchivedArticle? raise Error {
  let q = @bindings.SqlQuery::new()
  q <+
    $|SELECT id, url, title, status, excerpt, starred, updated_at
    $|FROM articles
    $|WHERE id = \{id}
  self.ctx.storage.sql.exec_query(q).one_as()
}

///|
/// Batch-fetch articles by ID list using `SqlQuery::write_in`.
/// Even when `ids` is empty `[]`, `write_in` emits `SELECT NULL WHERE 0` so
/// SQLite never sees an invalid `IN ()` syntax error.
pub fn UserArchive::find_articles_by_ids(
  self : UserArchive,
  ids : Array[String],
) -> Array[ArchivedArticle] raise Error {
  let q = @bindings.SqlQuery::new()
  q <+
    $|SELECT id, url, title, status, excerpt, starred, updated_at
    $|FROM articles
    $|WHERE id IN (\{q => q.write_in(ids)})
    $|ORDER BY updated_at DESC
  self.ctx.storage.sql.exec_query(q).rows_as()
}

///|
/// Compose dynamic optional filters safely with `SqlQuery::append` — zero
/// string concatenation of user input and safe `LIKE` parameter binding.
pub fn UserArchive::search_articles(
  self : UserArchive,
  status? : String,
  query_text? : String,
  starred_only? : Bool,
  limit? : Int32,
) -> Array[ArchivedArticle] raise Error {
  let q = @bindings.SqlQuery::new()
  q <+
    $|SELECT id, url, title, status, excerpt, starred, updated_at
    $|FROM articles
    $|WHERE 1 = 1

  match status {
    Some(st) => {
      let clause = @bindings.SqlQuery::new()
      clause <+ " AND status = \{st}"
      q.append(clause)
    }
    None => ()
  }
  match starred_only {
    Some(true) => {
      let clause = @bindings.SqlQuery::new()
      clause <+ " AND starred = \{true}"
      q.append(clause)
    }
    _ => ()
  }
  match query_text {
    Some(term) if term.length() > 0 => {
      let pattern = "%\{term}%"
      let clause = @bindings.SqlQuery::new()
      clause <+ " AND (title LIKE \{pattern} OR excerpt LIKE \{pattern})"
      q.append(clause)
    }
    _ => ()
  }
  let capped = match limit {
    Some(n) if n > 0 && n <= 100 => n
    _ => 25
  }
  q <+ " ORDER BY updated_at DESC LIMIT \{capped}"
  self.ctx.storage.sql.exec_query(q).rows_as()
}

///|
/// Inspect raw SQLite storage classes (`SqlValue`) via `exec_query_raw` and
/// `exec_params`, plus report database byte size.
pub fn UserArchive::storage_summary(
  self : UserArchive,
  status : String,
) -> Json raise Error {
  let raw = self.ctx.storage.sql.exec_params(
    "SELECT COUNT(*), COALESCE(MAX(updated_at), 0) FROM articles WHERE status = ?",
    [status],
  )
  let (count, latest_ts) = match raw.one() {
    Some([@cf.SqlValue::Int(c), @cf.SqlValue::Int(ts)]) => (c, ts)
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
pub impl @bindings.DurableObject for UserArchive with fn fetch(self, req) {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/ws") => {
      let is_upgrade = match req.header("upgrade") {
        Some(v) => v.to_lower() == "websocket"
        None => false
      }
      if !is_upgrade {
        return @http.Response::text("Expected Upgrade: websocket", status=426)
      }
      let device_id = req.query("device").unwrap_or("web")
      let (client, server) = @bindings.WebSocketPair::new()
      self.ctx.accept_websocket(server, tags=["sync", "device:" + device_id])
      self.ctx.set_websocket_auto_response("ping", "pong")
      // Store lossless structured metadata (Date + Bytes + Strings) across hibernation
      let attachment = @bindings.StructuredValue::Object({
        "device_id": @bindings.StructuredValue::String(device_id),
        "connected_at": @bindings.StructuredValue::Date(@runtime.now_ms()),
        "nonce": @bindings.StructuredValue::Bytes(b"\x01\x02\x03\x04"),
      })
      server.serialize_attachment_structured(attachment)
      @bindings.websocket_upgrade_response(client)
    }
    (@http.Method::Get, "/articles") => {
      let articles = self.search_articles(
        status?=req.query("status"),
        query_text?=req.query("q"),
      )
      @http.Response::json_value(articles)
    }
    _ => @http.Response::not_found()
  }
}

///|
fn UserArchive::broadcast_sync_event(
  self : UserArchive,
  event : String,
  article_id : String,
) -> Unit {
  let payload : Json = { "event": event, "article_id": article_id }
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
pub impl @bindings.DurableObject for UserArchive with fn web_socket_message(
  self,
  ws,
  message,
) {
  let device_id = match
    (ws.deserialize_attachment_structured() catch { _ => None }) {
    Some(@bindings.StructuredValue::Object(m)) =>
      match m.get("device_id") {
        Some(@bindings.StructuredValue::String(id)) => id
        _ => "unknown"
      }
    _ => "unknown"
  }
  match message {
    @bindings.WebSocketMessage::Text(text) => {
      let ack : Json = { "from": device_id, "echo": text }
      for peer in (self.ctx.get_websockets(tag="sync") catch { _ => [] }) {
        peer.send_text(ack.stringify()) catch {
          _ => ()
        }
      }
    }
    @bindings.WebSocketMessage::Binary(bytes) =>
      ws.send_bytes(bytes) catch {
        _ => ()
      }
  }
}

///|
pub impl @bindings.DurableObject for UserArchive with fn web_socket_close(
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
/// the `REINDEX_QUEUE` binding so heavy embedding work runs outside the DO.
pub impl @bindings.DurableObject for UserArchive with fn alarm(self) {
  let pending_q = @bindings.SqlQuery::new()
  pending_q <+
    "SELECT article_id FROM pending_search_sync ORDER BY queued_at ASC LIMIT \{20}"
  let raw = self.ctx.storage.sql.exec_query_raw(pending_q)
  let ids : Array[String] = []
  for row in raw.rows {
    match row.get(0) {
      Some(@cf.SqlValue::Text(id)) => ids.push(id)
      _ => ()
    }
  }
  if ids.length() == 0 {
    self.ctx.storage.delete_alarm()
    return
  }
  let queue = @cf.Queue::from_env(self.env, "REINDEX_QUEUE")
  let jobs : Array[ReindexJob] = ids.map(fn(id) {
    { user_id: self.ctx.do_name.unwrap_or(self.ctx.do_id), article_id: id, }
  })
  let _ = queue.send_batch_values(jobs)
  let clear_q = @bindings.SqlQuery::new()
  clear_q <+
    "DELETE FROM pending_search_sync WHERE article_id IN (\{q => q.write_in(ids)})"
  let _ = self.ctx.storage.sql.exec_query(clear_q)
}

///|
/// Outer-Worker helper showing both `DurableObjectStub::fetch_request` (e.g.
/// WebSocket upgrades or REST passthrough) and `rpc_structured` (lossless
/// binary/Date RPC arguments).
pub async fn forward_user_sync_socket(
  req : @http.Request,
  env : @runtime.Env,
  user_id : String,
) -> @http.Response raise Error {
  let stub = @bindings.durable_object(env, "USER_ARCHIVE").get_by_name(user_id)
  stub.fetch_request(req.with_pathname("/ws"))
}
