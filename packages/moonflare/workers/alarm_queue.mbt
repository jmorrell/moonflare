///|
/// Row payload handed to `AlarmQueue::drain`.
pub(all) struct AlarmTask {
  key : String
  kind : String
  due_at_ms : Int64
  attempts : Int32
  payload : @json.Json
}

///|
/// Disposition returned by an `AlarmQueue::drain` handler for a leased task.
pub(all) enum AlarmTaskOutcome {
  Done
  Retry(delay_ms~ : Int64)
  DeadLetter
}

///|
/// Lean SQLite-backed Durable Object alarm queue.
///
/// Multiple logical tasks are multiplexed onto the single Durable Object alarm
/// slot via a private `_mf_alarm_queue` table initialized with `migrate_sql`
/// using `version_key="_mf_alarm_queue_version"` so it never collides with
/// user `"schema_version"` migrations.
struct AlarmQueue {
  ctx : DurableObjectContext
  mut schema_ready : Bool
}

///|
let alarm_queue_version_key : String = "_mf_alarm_queue_version"

///|
let alarm_queue_migrations : Array[(Int32, String)] = [
  (
    1,
    "CREATE TABLE IF NOT EXISTS _mf_alarm_queue (key TEXT PRIMARY KEY, kind TEXT NOT NULL, due_at_ms INTEGER NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, payload TEXT NOT NULL DEFAULT 'null'); CREATE INDEX IF NOT EXISTS _mf_alarm_queue_due_idx ON _mf_alarm_queue (due_at_ms);",
  ),
]

///|
pub fn AlarmQueue::new(ctx : DurableObjectContext) -> AlarmQueue {
  { ctx, schema_ready: false }
}

///|
fn AlarmQueue::ensure_schema(self : AlarmQueue) -> Unit raise Error {
  if !self.schema_ready {
    let _ = self.ctx.storage.migrate_sql(
      alarm_queue_migrations,
      version_key=alarm_queue_version_key,
    )
    self.schema_ready = true
  }
}

///|
fn AlarmQueue::ensure_schema_cf(self : AlarmQueue) -> Unit raise @cf_sys.CfError {
  self.ensure_schema() catch {
    @cf_sys.CfError::_ as err => raise err
    err => raise @cf_sys.CfError::from_message("\{err}")
  }
}

///|
fn AlarmQueue::next_due_ms(self : AlarmQueue) -> Int64? raise @cf_sys.CfError {
  let q = SqlQuery::new()
  q <+ "SELECT MIN(due_at_ms) AS next_due FROM _mf_alarm_queue"
  self.ctx.storage.sql.scalar_int64(q)
}

///|
/// Enqueue or reschedule a logical task synchronously (safe inside
/// `storage.transaction_sync`). Call `arm()` after committing to ensure the
/// Durable Object alarm wakes up on time.
pub fn AlarmQueue::schedule_sync(
  self : AlarmQueue,
  key~ : String,
  kind~ : String,
  due_at_ms~ : Int64,
  payload~ : @json.Json = @json.Json::null(),
) -> Unit raise Error {
  self.ensure_schema()
  let encoded = stringify_json(payload)
  let q = SqlQuery::new()
  q <+ "INSERT INTO _mf_alarm_queue (key, kind, due_at_ms, attempts, payload) VALUES (\{key}, \{kind}, \{due_at_ms}, 0, \{encoded}) ON CONFLICT(key) DO UPDATE SET kind = excluded.kind, due_at_ms = excluded.due_at_ms, attempts = 0, payload = excluded.payload"
  let _ = self.ctx.storage.sql.exec_query(q)
  ()
}

///|
/// Remove a queued task synchronously (safe inside `storage.transaction_sync`).
pub fn AlarmQueue::cancel_sync(
  self : AlarmQueue,
  key : String,
) -> Unit raise Error {
  self.ensure_schema()
  let q = SqlQuery::new()
  q <+ "DELETE FROM _mf_alarm_queue WHERE key = \{key}"
  let _ = self.ctx.storage.sql.exec_query(q)
  ()
}

///|
/// Read `MIN(due_at_ms)` from `_mf_alarm_queue` and call `set_alarm_if_earlier`.
pub async fn AlarmQueue::arm(self : AlarmQueue) -> Unit raise @cf_sys.CfError {
  self.ensure_schema_cf()
  match self.next_due_ms() {
    Some(next_due) => {
      let _ = self.ctx.storage.set_alarm_if_earlier(next_due)
      ()
    }
    None => ()
  }
}

///|
fn alarm_queue_row_to_task(row : Array[SqlValue]) -> AlarmTask raise Error {
  if row.length() < 5 {
    raise @cf_sys.CfError::from_message(
      "AlarmQueue row expected 5 columns, got \{row.length()}",
    )
  }
  let key = match row[0] {
    SqlValue::Text(s) => s
    other =>
      raise @cf_sys.CfError::from_message(
        "AlarmQueue key expected text, got \{other.to_json().stringify()}",
      )
  }
  let kind = match row[1] {
    SqlValue::Text(s) => s
    other =>
      raise @cf_sys.CfError::from_message(
        "AlarmQueue kind expected text, got \{other.to_json().stringify()}",
      )
  }
  let due_at_ms = match row[2] {
    SqlValue::Int(n) => n
    other =>
      raise @cf_sys.CfError::from_message(
        "AlarmQueue due_at_ms expected int, got \{other.to_json().stringify()}",
      )
  }
  let attempts = match row[3] {
    SqlValue::Int(n) => n.to_int()
    other =>
      raise @cf_sys.CfError::from_message(
        "AlarmQueue attempts expected int, got \{other.to_json().stringify()}",
      )
  }
  let payload = match row[4] {
    SqlValue::Null => @json.Json::null()
    SqlValue::Text(s) => parse_json(s) catch { _ => @json.Json::null() }
    other => other.to_json()
  }
  { key, kind, due_at_ms, attempts, payload }
}

///|
fn alarm_queue_retry_backoff_ms(attempts : Int32, lease_ms : Int64) -> Int64 {
  let base : Int64 = if lease_ms > 0L { lease_ms } else { 1000L }
  let shift = if attempts <= 1 {
    0
  } else if attempts - 1 > 5 {
    5
  } else {
    attempts - 1
  }
  let computed = base * (1L << shift)
  if computed > 300_000L {
    300_000L
  } else {
    computed
  }
}

///|
async fn AlarmQueue::rearm_after_drain(
  self : AlarmQueue,
  drain_started_ms : Int64,
) -> Unit raise @cf_sys.CfError {
  match self.next_due_ms() {
    Some(next_due) =>
      match self.ctx.storage.get_alarm() {
        None => self.ctx.storage.set_alarm(next_due)
        Some(existing) if existing <= drain_started_ms || next_due < existing =>
          self.ctx.storage.set_alarm(next_due)
        _ => ()
      }
    None => ()
  }
}

///|
/// Lease due rows from `_mf_alarm_queue`, invoke `handler` for each, delete
/// ONLY on `Done` or `DeadLetter` (or when `attempts >= max_attempts`),
/// reschedule on `Retry` or raised error, and ALWAYS re-arm the DO alarm to
/// `MIN(due_at_ms)` before returning. Returns the number of tasks processed.
pub async fn AlarmQueue::drain(
  self : AlarmQueue,
  limit~ : Int32 = 10,
  max_attempts~ : Int32 = 5,
  lease_ms~ : Int64 = 30000L,
  handler : async (AlarmTask) -> AlarmTaskOutcome raise Error,
) -> Int32 raise Error {
  self.ensure_schema()
  let now = now_ms()
  let safe_limit = if limit < 1 { 1 } else { limit }
  let safe_lease = if lease_ms < 0L { 0L } else { lease_ms }
  let leased : Array[AlarmTask] = self.ctx.storage.transaction_sync(() => {
    let sel = SqlQuery::new()
    sel <+ "SELECT key, kind, due_at_ms, attempts, payload FROM _mf_alarm_queue WHERE due_at_ms <= \{now} ORDER BY due_at_ms ASC LIMIT \{safe_limit}"
    let raw = self.ctx.storage.sql.exec_query_raw(sel)
    let tasks : Array[AlarmTask] = Array(capacity=raw.rows.length())
    let lease_until = now + safe_lease
    for row in raw.rows {
      let base_task = alarm_queue_row_to_task(row)
      let next_attempts = base_task.attempts + 1
      let upd = SqlQuery::new()
      upd <+ "UPDATE _mf_alarm_queue SET attempts = \{next_attempts}, due_at_ms = \{lease_until} WHERE key = \{base_task.key}"
      let _ = self.ctx.storage.sql.exec_query(upd)
      tasks.push({ ..base_task, attempts: next_attempts })
    }
    tasks
  })
  let mut processed = 0
  let drain_err : Ref[Error?] = { val: None }
  for task in leased {
    let outcome : AlarmTaskOutcome = handler(task) catch {
      _err =>
        AlarmTaskOutcome::Retry(
          delay_ms=alarm_queue_retry_backoff_ms(task.attempts, safe_lease),
        )
    }
    let step_res : Result[Unit, Error] = try {
      match outcome {
        Done | DeadLetter => self.cancel_sync(task.key)
        Retry(delay_ms~) =>
          if task.attempts >= max_attempts {
            self.cancel_sync(task.key)
          } else {
            let delay = if delay_ms > 0L { delay_ms } else { 0L }
            let next_due = now_ms() + delay
            let upd = SqlQuery::new()
            upd <+ "UPDATE _mf_alarm_queue SET due_at_ms = \{next_due} WHERE key = \{task.key}"
            let _ = self.ctx.storage.sql.exec_query(upd)
            ()
          }
      }
      processed = processed + 1
      Ok(())
    } catch {
      e => Err(e)
    }
    match step_res {
      Ok(_) => ()
      Err(e) => {
        drain_err.val = Some(e)
        break
      }
    }
  }
  self.rearm_after_drain(now) catch {
    rearm_err =>
      match drain_err.val {
        Some(orig) => raise orig
        None => raise rearm_err
      }
  }
  match drain_err.val {
    Some(orig) => raise orig
    None => ()
  }
  processed
}
