///|
#derive(FromJson, ToJson, Eq, Debug)
priv struct P1Item {
  id : Int32
  name : String
}

///|
extern "js" fn js_p1_make_stub_ns() -> @cf_sys.JsValue =
  #| () => {
  #|   const state = { resolves: 0, fetchCalls: 0, rpcCalls: 0, failNextFetch: true, failNextRpc: true };
  #|   const makeStub = (gen) => ({
  #|     async fetch(input) {
  #|       state.fetchCalls += 1;
  #|       if (state.failNextFetch) {
  #|         state.failNextFetch = false;
  #|         throw new Error("stale-stub-fetch-" + gen);
  #|       }
  #|       return new Response("ok-gen-" + gen + ":" + String(input.url || input));
  #|     },
  #|     async ping() {
  #|       state.rpcCalls += 1;
  #|       if (state.failNextRpc) {
  #|         state.failNextRpc = false;
  #|         throw new Error("stale-stub-rpc-" + gen);
  #|       }
  #|       return { gen };
  #|     },
  #|   });
  #|   const ns = {
  #|     idFromName: (n) => "id:" + n,
  #|     idFromString: (s) => s,
  #|     get: () => {
  #|       state.resolves += 1;
  #|       return makeStub(state.resolves);
  #|     },
  #|   };
  #|   return { env: { MY_DO: ns }, state };
  #| }

///|
async test "P1: DurableObjectStub evicts cached_stub on fetch and rpc_js failure" {
  let holder = js_p1_make_stub_ns()
  let env = Env::from_js(@cf_sys.js_object_get(holder, "env"))
  let st = @cf_sys.js_object_get(holder, "state")
  let stub = durable_object(env, "MY_DO").get_by_name("room")
  assert_eq(@cf_sys.js_as_int(@cf_sys.js_object_get(st, "resolves")), 1)

  let err1 : Ref[String?] = { val: None }
  let _ = try {
    let _ = stub.fetch("https://do/1")
    ()
  } catch {
    err => err1.val = Some(err.message())
  }
  assert_eq(err1.val, Some("stale-stub-fetch-1"))

  let resp = stub.fetch("https://do/2")
  assert_true(resp.read_text().contains("ok-gen-2:"))
  assert_eq(@cf_sys.js_as_int(@cf_sys.js_object_get(st, "resolves")), 2)

  let err2 : Ref[String?] = { val: None }
  let _ = try {
    let _ = stub.rpc_js("ping")
    ()
  } catch {
    err => err2.val = Some(err.message())
  }
  assert_eq(err2.val, Some("stale-stub-rpc-2"))

  let res = stub.rpc("ping")
  assert_eq(res.stringify(), "{\"gen\":3}")
  assert_eq(@cf_sys.js_as_int(@cf_sys.js_object_get(st, "resolves")), 3)
}

///|
async test "P1: retry_do_rpc retries only retryable && !overloaded CfError" {
  let calls : Ref[Int32] = { val: 0 }
  let ok = retry_do_rpc(max_attempts=3, base_delay_ms=1, () => {
    calls.val = calls.val + 1
    if calls.val < 3 {
      raise @cf_sys.CfError::new("transient", retryable=true, overloaded=false)
    }
    "recovered"
  })
  assert_eq(ok, "recovered")
  assert_eq(calls.val, 3)

  // Overloaded error must NOT retry.
  let ov_calls : Ref[Int32] = { val: 0 }
  let ov_err : Ref[Bool] = { val: false }
  let _ = try {
    retry_do_rpc(max_attempts=3, base_delay_ms=1, () => {
      ov_calls.val = ov_calls.val + 1
      raise @cf_sys.CfError::new("busy", retryable=true, overloaded=true)
    })
  } catch {
    @cf_sys.CfError::_ as err if err.is_overloaded() => {
      ov_err.val = true
      ""
    }
    err => raise err
  }
  assert_eq(ov_calls.val, 1)
  assert_eq(ov_err.val, true)

  // Non-retryable CfError must NOT retry.
  let nr_calls : Ref[Int32] = { val: 0 }
  let nr_err : Ref[Bool] = { val: false }
  let _ = try {
    retry_do_rpc(max_attempts=3, base_delay_ms=1, () => {
      nr_calls.val = nr_calls.val + 1
      raise @cf_sys.CfError::new("bad input", retryable=false, overloaded=false)
    })
  } catch {
    @cf_sys.CfError::_ => {
      nr_err.val = true
      ""
    }
    err => raise err
  }
  assert_eq(nr_calls.val, 1)
  assert_eq(nr_err.val, true)

  // Non-CfError must NOT retry.
  let other_calls : Ref[Int32] = { val: 0 }
  let other_err : Ref[Bool] = { val: false }
  let _ = try {
    retry_do_rpc(max_attempts=3, base_delay_ms=1, () => {
      other_calls.val = other_calls.val + 1
      raise NonRetryableError("nope")
    })
  } catch {
    NonRetryableError(_) => {
      other_err.val = true
      ""
    }
    err => raise err
  }
  assert_eq(other_calls.val, 1)
  assert_eq(other_err.val, true)
}

///|
extern "js" fn js_p1_make_rich_do_state() -> @cf_sys.JsValue =
  #| () => {
  #|   const kvMap = new Map();
  #|   const tables = {
  #|     alarmQueue: new Map(),
  #|     items: [],
  #|   };
  #|   let alarm = null;
  #|   let aborted = null;
  #|   let eventTimeout = null;
  #|   const ops = [];
  #|   const sockets = [];
  #|   const execSql = (query, ...params) => {
  #|     const q = String(query).trim();
  #|     ops.push({ kind: "sql", query: q, params });
  #|     if (q.includes("FAIL_MIGRATION")) {
  #|       throw new Error("migration failed");
  #|     }
  #|     if (q.startsWith("CREATE TABLE") || q.startsWith("CREATE INDEX")) {
  #|       return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: 0 };
  #|     }
  #|     if (q.startsWith("INSERT INTO _mf_alarm_queue")) {
  #|       const [key, kind, due_at_ms, payload] = params;
  #|       tables.alarmQueue.set(key, { key, kind, due_at_ms: Number(due_at_ms), attempts: 0, payload: String(payload) });
  #|       return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: 1 };
  #|     }
  #|     if (q.startsWith("DELETE FROM _mf_alarm_queue WHERE key =")) {
  #|       const deleted = tables.alarmQueue.delete(params[0]) ? 1 : 0;
  #|       return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: deleted };
  #|     }
  #|     if (q.startsWith("SELECT MIN(due_at_ms)")) {
  #|       let min = null;
  #|       for (const row of tables.alarmQueue.values()) {
  #|         if (min === null || row.due_at_ms < min) min = row.due_at_ms;
  #|       }
  #|       return {
  #|         toArray: () => [{ next_due: min }],
  #|         raw: () => [[min]][Symbol.iterator](),
  #|         columnNames: ["next_due"],
  #|         rowsRead: tables.alarmQueue.size,
  #|         rowsWritten: 0,
  #|       };
  #|     }
  #|     if (q.startsWith("SELECT key, kind, due_at_ms, attempts, payload FROM _mf_alarm_queue")) {
  #|       const now = Number(params[0]);
  #|       const limit = Number(params[1]);
  #|       const due = Array.from(tables.alarmQueue.values())
  #|         .filter((r) => r.due_at_ms <= now)
  #|         .sort((a, b) => a.due_at_ms - b.due_at_ms)
  #|         .slice(0, limit);
  #|       const rawRows = due.map((r) => [r.key, r.kind, r.due_at_ms, r.attempts, r.payload]);
  #|       return {
  #|         toArray: () => due.map((r) => ({ ...r })),
  #|         raw: () => rawRows[Symbol.iterator](),
  #|         columnNames: ["key", "kind", "due_at_ms", "attempts", "payload"],
  #|         rowsRead: rawRows.length,
  #|         rowsWritten: 0,
  #|       };
  #|     }
  #|     if (q.startsWith("UPDATE _mf_alarm_queue SET attempts =")) {
  #|       const [attempts, due_at_ms, key] = params;
  #|       const row = tables.alarmQueue.get(key);
  #|       if (row) {
  #|         row.attempts = Number(attempts);
  #|         row.due_at_ms = Number(due_at_ms);
  #|       }
  #|       return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: row ? 1 : 0 };
  #|     }
  #|     if (q.startsWith("UPDATE _mf_alarm_queue SET due_at_ms =")) {
  #|       const [due_at_ms, key] = params;
  #|       const row = tables.alarmQueue.get(key);
  #|       if (row) row.due_at_ms = Number(due_at_ms);
  #|       return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: row ? 1 : 0 };
  #|     }
  #|     if (q.startsWith("SELECT id, name FROM items")) {
  #|       const rows = [{ id: 1, name: "one" }, { id: 2, name: "two" }];
  #|       return {
  #|         toArray: () => rows,
  #|         raw: () => rows.map((r) => [r.id, r.name])[Symbol.iterator](),
  #|         columnNames: ["id", "name"],
  #|         rowsRead: 2,
  #|         rowsWritten: 0,
  #|       };
  #|     }
  #|     if (q.startsWith("SELECT COUNT(*)")) {
  #|       return { toArray: () => [{ c: 42 }], raw: () => [[42]][Symbol.iterator](), columnNames: ["c"], rowsRead: 1, rowsWritten: 0 };
  #|     }
  #|     if (q.startsWith("SELECT BIG")) {
  #|       return { toArray: () => [{ c: 9007199254740993n }], raw: () => [[9007199254740993n]][Symbol.iterator](), columnNames: ["c"], rowsRead: 1, rowsWritten: 0 };
  #|     }
  #|     if (q.startsWith("SELECT TEXT_VAL")) {
  #|       return { toArray: () => [{ v: "hello" }], raw: () => [["hello"]][Symbol.iterator](), columnNames: ["v"], rowsRead: 1, rowsWritten: 0 };
  #|     }
  #|     if (q.startsWith("SELECT NULL_VAL")) {
  #|       return { toArray: () => [{ v: null }], raw: () => [[null]][Symbol.iterator](), columnNames: ["v"], rowsRead: 1, rowsWritten: 0 };
  #|     }
  #|     if (q.startsWith("SELECT EMPTY")) {
  #|       return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: 0 };
  #|     }
  #|     return { toArray: () => [], raw: () => [][Symbol.iterator](), columnNames: [], rowsRead: 0, rowsWritten: 0 };
  #|   };
  #|   const storage = {
  #|     async delete(keyOrKeys, opts) {
  #|       ops.push({ kind: "delete", keyOrKeys, opts });
  #|       if (Array.isArray(keyOrKeys)) {
  #|         let count = 0;
  #|         for (const k of keyOrKeys) if (kvMap.delete(k)) count += 1;
  #|         return count;
  #|       }
  #|       return kvMap.delete(keyOrKeys);
  #|     },
  #|     async deleteAll(opts) {
  #|       ops.push({ kind: "deleteAll", opts });
  #|       kvMap.clear();
  #|     },
  #|     async setAlarm(ms, opts) {
  #|       ops.push({ kind: "setAlarm", ms: Number(ms), opts });
  #|       alarm = Number(ms);
  #|     },
  #|     async getAlarm(opts) {
  #|       ops.push({ kind: "getAlarm", opts });
  #|       return alarm;
  #|     },
  #|     async deleteAlarm(opts) {
  #|       ops.push({ kind: "deleteAlarm", opts });
  #|       alarm = null;
  #|     },
  #|     kv: {
  #|       get: (k) => kvMap.get(k),
  #|       put: (k, v) => { kvMap.set(k, v); },
  #|       delete: (k) => kvMap.delete(k),
  #|       list: (opts) => {
  #|         const prefix = opts && opts.prefix ? opts.prefix : "";
  #|         const entries = Array.from(kvMap.entries())
  #|           .filter(([k]) => !prefix || k.startsWith(prefix))
  #|           .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
  #|         if (opts && opts.reverse) entries.reverse();
  #|         return opts && opts.limit != null ? entries.slice(0, opts.limit) : entries;
  #|       },
  #|     },
  #|     sql: { exec: execSql },
  #|     transactionSync(cb) {
  #|       const snapKv = new Map(kvMap);
  #|       const snapQ = new Map(Array.from(tables.alarmQueue.entries()).map(([k, v]) => [k, { ...v }]));
  #|       try {
  #|         return cb();
  #|       } catch (err) {
  #|         kvMap.clear();
  #|         for (const [k, v] of snapKv) kvMap.set(k, v);
  #|         tables.alarmQueue = snapQ;
  #|         throw err;
  #|       }
  #|     },
  #|   };
  #|   const makeWs = (id, tags, failSend) => {
  #|     const sent = [];
  #|     const ws = {
  #|       id,
  #|       tags,
  #|       sent,
  #|       send(msg) {
  #|         if (failSend) throw new Error("socket closed");
  #|         sent.push(msg);
  #|       },
  #|     };
  #|     sockets.push(ws);
  #|     return ws;
  #|   };
  #|   const ws1 = makeWs("ws1", ["room-a"], false);
  #|   const ws2 = makeWs("ws2", ["room-a"], true);
  #|   const ws3 = makeWs("ws3", ["room-a", "room-b"], false);
  #|   const autoTs = new Date(1700000001234);
  #|   const state = {
  #|     id: { toString: () => "rich-p1-do", name: "p1" },
  #|     storage,
  #|     abort(reason) { aborted = reason === undefined ? "__none__" : String(reason); },
  #|     getWebSockets(tag) {
  #|       return tag ? sockets.filter((w) => w.tags.includes(tag)) : sockets;
  #|     },
  #|     getWebSocketAutoResponseTimestamp(ws) {
  #|       return ws === ws1 ? autoTs : null;
  #|     },
  #|     setHibernatableWebSocketEventTimeout(ms) {
  #|       eventTimeout = ms;
  #|     },
  #|   };
  #|   return {
  #|     state,
  #|     ws1,
  #|     ws2,
  #|     ws3,
  #|     ops,
  #|     getAborted: () => aborted,
  #|     getEventTimeout: () => eventTimeout,
  #|     getQueueSize: () => tables.alarmQueue.size,
  #|     getQueueRow: (k) => tables.alarmQueue.get(k) || null,
  #|     getWsSent: (ws) => ws.sent,
  #|   };
  #| }

///|
async test "P1: DO storage delete_many/delete_all, alarm opts, set_alarm_if_earlier, migrate_sql, SQL helpers, SyncKv helpers" {
  let h = js_p1_make_rich_do_state()
  let state = @cf_sys.js_object_get(h, "state")
  let ctx = DurableObjectContext::from_js_state("P1Do", state)

  ctx.storage.kv.put_value("item:1", ({ id: 1, name: "one" } : P1Item))
  ctx.storage.kv.put_value("item:2", ({ id: 2, name: "two" } : P1Item))
  ctx.storage.kv.put("other:1", Json::string("keep"))
  let typed_items : Array[(String, P1Item)] = ctx.storage.kv.list_as(
    prefix="item:",
  )
  assert_eq(typed_items.length(), 2)
  assert_eq(typed_items[0], ("item:1", { id: 1, name: "one" }))
  assert_eq(typed_items[1], ("item:2", { id: 2, name: "two" }))

  assert_eq(ctx.storage.kv.delete_many(["item:1", "missing"]), 1)
  assert_eq(ctx.storage.delete_many([], allow_concurrency=true), 0)
  assert_eq(
    ctx.storage.delete_many(
      ["item:2", "missing"],
      allow_concurrency=true,
      allow_unconfirmed=false,
    ),
    1,
  )
  ctx.storage.delete_all(allow_concurrency=false, allow_unconfirmed=true)
  assert_eq(ctx.storage.kv.list().length(), 0)

  // Alarm opts + set_alarm_if_earlier
  assert_eq(ctx.storage.get_alarm(allow_concurrency=true), None)
  assert_eq(ctx.storage.set_alarm_if_earlier(5000L), true)
  assert_eq(ctx.storage.get_alarm(), Some(5000L))
  assert_eq(ctx.storage.set_alarm_if_earlier(6000L), false)
  assert_eq(ctx.storage.set_alarm_if_earlier(4000L), true)
  assert_eq(ctx.storage.get_alarm(), Some(4000L))
  ctx.storage.delete_alarm(allow_unconfirmed=true)
  assert_eq(ctx.storage.get_alarm(), None)

  // migrate_sql runs ordered migrations once atomically
  let applied1 = ctx.storage.migrate_sql([
    (2, "CREATE TABLE t2 (id INTEGER)"),
    (1, "CREATE TABLE t1 (id INTEGER)"),
  ])
  assert_eq(applied1, 2)
  assert_eq(ctx.storage.kv.get("schema_version"), Some(Json::number(2.0)))
  let applied2 = ctx.storage.migrate_sql([
    (1, "CREATE TABLE t1 (id INTEGER)"),
    (2, "CREATE TABLE t2 (id INTEGER)"),
  ])
  assert_eq(applied2, 0)
  let rolled_back : Ref[Bool] = { val: false }
  let _ = try {
    let _ = ctx.storage.migrate_sql([(3, "FAIL_MIGRATION")])
    ()
  } catch {
    _ => rolled_back.val = true
  }
  assert_eq(rolled_back.val, true)
  assert_eq(ctx.storage.kv.get("schema_version"), Some(Json::number(2.0)))

  // SQL verb parity & scalar helpers
  let q_items = SqlQuery::new()
  q_items <+ "SELECT id, name FROM items"
  let items : Array[P1Item] = ctx.storage.sql.query_as(q_items)
  assert_eq(items, [{ id: 1, name: "one" }, { id: 2, name: "two" }])
  let first : P1Item? = ctx.storage.sql.first_as(q_items)
  assert_eq(first, Some({ id: 1, name: "one" }))
  assert_eq(ctx.storage.sql.run_query(q_items).rows.length(), 2)

  let q_count = SqlQuery::new()
  q_count <+ "SELECT COUNT(*) FROM items"
  assert_eq(ctx.storage.sql.scalar_int64(q_count), Some(42L))
  assert_eq(ctx.storage.sql.scalar_int(q_count), Some(42))

  let q_big = SqlQuery::new()
  q_big <+ "SELECT BIG"
  assert_eq(ctx.storage.sql.scalar_int64(q_big), Some(9007199254740993L))
  let overflow : Ref[Bool] = { val: false }
  let _ = try {
    let _ = ctx.storage.sql.scalar_int(q_big)
    ()
  } catch {
    _ => overflow.val = true
  }
  assert_eq(overflow.val, true)

  let q_text = SqlQuery::new()
  q_text <+ "SELECT TEXT_VAL"
  assert_eq(ctx.storage.sql.scalar_text(q_text), Some("hello"))

  let q_null = SqlQuery::new()
  q_null <+ "SELECT NULL_VAL"
  assert_eq(ctx.storage.sql.scalar_int64(q_null), None)
  assert_eq(ctx.storage.sql.scalar_text(q_null), None)

  let q_empty = SqlQuery::new()
  q_empty <+ "SELECT EMPTY"
  assert_eq(ctx.storage.sql.scalar_int64(q_empty), None)
  assert_eq(ctx.storage.sql.scalar_text(q_empty), None)
}

///|
extern "js" fn js_p1_call_noarg(
  obj : @cf_sys.JsValue,
  method_name : String,
) -> @cf_sys.JsValue =
  #| (obj, name) => obj[name]()

///|
extern "js" fn js_p1_call_onearg(
  obj : @cf_sys.JsValue,
  method_name : String,
  arg : String,
) -> @cf_sys.JsValue =
  #| (obj, name, arg) => obj[name](arg)

///|
test "P1: DurableObjectContext get_or_init_sync, abort, ws auto-response ts, event timeout, broadcast" {
  let h = js_p1_make_rich_do_state()
  let state = @cf_sys.js_object_get(h, "state")
  let ws1 = @http.WebSocket::from_js(@cf_sys.js_object_get(h, "ws1"))
  let ws3 = @http.WebSocket::from_js(@cf_sys.js_object_get(h, "ws3"))
  let ctx = DurableObjectContext::from_js_state("WsBroadcastDo", state)

  let inits : Ref[Int32] = { val: 0 }
  let a = ctx.get_or_init_sync(fn() {
    inits.val = inits.val + 1
    inits.val
  })
  let b = ctx.get_or_init_sync(fn() {
    inits.val = inits.val + 1
    inits.val
  })
  assert_eq(a, 1)
  assert_eq(b, 1)
  assert_eq(inits.val, 1)

  assert_eq(
    ctx.get_websocket_auto_response_timestamp(ws1),
    Some(1700000001234L),
  )
  assert_eq(ctx.get_websocket_auto_response_timestamp(ws3), None)

  ctx.set_hibernatable_websocket_event_timeout(15000)
  assert_eq(@cf_sys.js_as_int(js_p1_call_noarg(h, "getEventTimeout")), 15000)

  // ws2 throws on send; ws1 is excluded; only ws3 receives text
  assert_eq(ctx.broadcast_text("hi", tag="room-a", exclude=ws1), 1)
  assert_eq(ctx.broadcast_json({ "k": 1 }, tag="room-b"), 1)
  assert_eq(
    ctx.broadcast_value(({ id: 7, name: "seven" } : P1Item), tag="room-b"),
    1,
  )
  let ws3_sent = @cf_sys.js_object_get(@cf_sys.js_object_get(h, "ws3"), "sent")
  assert_eq(@cf_sys.js_array_length(ws3_sent), 3)
  assert_eq(@cf_sys.js_as_string(@cf_sys.js_array_get(ws3_sent, 0)), "hi")
  assert_eq(
    @cf_sys.js_as_string(@cf_sys.js_array_get(ws3_sent, 1)),
    "{\"k\":1}",
  )
  assert_eq(
    @cf_sys.js_as_string(@cf_sys.js_array_get(ws3_sent, 2)),
    "{\"id\":7,\"name\":\"seven\"}",
  )

  ctx.abort(reason="reset-now")
  assert_eq(
    @cf_sys.js_as_string(js_p1_call_noarg(h, "getAborted")),
    "reset-now",
  )
  ctx.abort()
  assert_eq(
    @cf_sys.js_as_string(js_p1_call_noarg(h, "getAborted")),
    "__none__",
  )
}

///|
async test "P1: AlarmQueue schedule_sync, cancel_sync, arm, and drain lifecycle" {
  let h = js_p1_make_rich_do_state()
  let state = @cf_sys.js_object_get(h, "state")
  let ctx = DurableObjectContext::from_js_state("AlarmQueueDo", state)
  let q = AlarmQueue::new(ctx)
  let now = now_ms()

  ctx.storage.kv.put("schema_version", Json::number(99.0))
  ctx.storage.transaction_sync(() => {
    q.schedule_sync(key="done", kind="email", due_at_ms=now - 100L, payload={
      "n": 1,
    })
    q.schedule_sync(key="retry", kind="webhook", due_at_ms=now - 50L)
    q.schedule_sync(key="boom", kind="job", due_at_ms=now - 25L)
    q.schedule_sync(key="cancel-me", kind="noop", due_at_ms=now - 10L)
    q.schedule_sync(key="future", kind="later", due_at_ms=now + 60_000L)
    q.cancel_sync("cancel-me")
  })
  // AlarmQueue uses its own version key, never colliding with user schema_version
  assert_eq(ctx.storage.kv.get("schema_version"), Some(Json::number(99.0)))
  assert_eq(
    ctx.storage.kv.get("_mf_alarm_queue_version"),
    Some(Json::number(1.0)),
  )
  q.arm()
  assert_eq(ctx.storage.get_alarm(), Some(now - 100L))

  let seen : Array[String] = []
  let processed = q.drain(limit=10, max_attempts=2, lease_ms=1000L, (task) => {
    seen.push("\{task.key}:\{task.attempts}")
    match task.key {
      "done" => Done
      "retry" => Retry(delay_ms=5000L)
      "boom" => raise NonRetryableError("handler failed")
      _ => DeadLetter
    }
  })
  assert_eq(processed, 3)
  assert_eq(seen, ["done:1", "retry:1", "boom:1"])
  assert_eq(@cf_sys.js_is_nullish(js_p1_call_onearg(h, "getQueueRow", "done")), true)
  assert_eq(
    @cf_sys.js_is_nullish(js_p1_call_onearg(h, "getQueueRow", "retry")),
    false,
  )
  assert_eq(
    @cf_sys.js_is_nullish(js_p1_call_onearg(h, "getQueueRow", "boom")),
    false,
  )
  // Re-armed alarm should point to earliest remaining due task (<= now + 5000L)
  match ctx.storage.get_alarm() {
    Some(ts) => assert_true(ts > now)
    None => fail("expected alarm to be re-armed for remaining tasks")
  }
}

///|
extern "js" fn js_p1_install_sink() -> @cf_sys.JsValue =
  #| () => {
  #|   const prev = globalThis.__mf_js_sink;
  #|   const sink = Object.create(null);
  #|   globalThis.__mf_js_sink = sink;
  #|   return { prev, sink };
  #| }

///|
extern "js" fn js_p1_restore_sink(s : @cf_sys.JsValue) -> Unit =
  #| (s) => {
  #|   if (s.prev === undefined) delete globalThis.__mf_js_sink;
  #|   else globalThis.__mf_js_sink = s.prev;
  #| }

///|
extern "js" fn js_p1_run_queue_sink(sink_holder : @cf_sys.JsValue) -> @cf_sys.JsPromise =
  #| (holder) => {
  #|   const log = [];
  #|   const batch = {
  #|     queue: "events",
  #|     messages: [
  #|       { id: "m1", body: { v: 1 }, timestamp: 100, attempts: 1, ack: () => log.push("ack:m1"), retry: (o) => log.push("retry:m1:" + (o ? o.delaySeconds : "none")) },
  #|       { id: "m2", body: { v: 2 }, timestamp: 200, attempts: 2, ack: () => log.push("ack:m2"), retry: (o) => log.push("retry:m2:" + (o ? o.delaySeconds : "none")) },
  #|     ],
  #|     ackAll: () => log.push("ackAll"),
  #|     retryAll: (o) => log.push("retryAll:" + (o ? o.delaySeconds : "none")),
  #|   };
  #|   return holder.sink.queue(batch, {}, {}).then(() => JSON.stringify(log));
  #| }

///|
async test "P1: MessageBatch uses O(1) id lookup and retry_all supports delay_seconds" {
  let sink = js_p1_install_sink()
  defer js_p1_restore_sink(sink)
  on_queue((batch, _env, _ctx) => {
    batch.ack("m1")
    batch.retry("m2", delay_seconds=30)
    batch.retry_all()
    batch.retry_all(delay_seconds=60)
  })
  let log = @cf_sys.js_as_string(@cf_sys.await_promise(js_p1_run_queue_sink(sink)))
  assert_eq(log, "[\"ack:m1\",\"retry:m2:30\",\"retryAll:none\",\"retryAll:60\"]")
}

///|
extern "js" fn js_p1_make_workflow_step() -> @cf_sys.JsValue =
  #| () => {
  #|   const calls = [];
  #|   return {
  #|     calls,
  #|     step: {
  #|       async do(name, cb) {
  #|         calls.push("do:" + name);
  #|         return cb({ step: { name, count: 1 }, attempt: 1 });
  #|       },
  #|       async sleepUntil(name, date) {
  #|         calls.push("sleepUntil:" + name + ":" + date.toISOString());
  #|       },
  #|     },
  #|   };
  #| }

///|
async test "P1: WorkflowStep::do_step_unit and sleep_until NaN validation" {
  let h = js_p1_make_workflow_step()
  let step : WorkflowStep = { raw: @cf_sys.js_object_get(h, "step") }
  let ran : Ref[Bool] = { val: false }
  step.do_step_unit("init-step", () => ran.val = true)
  assert_eq(ran.val, true)

  step.sleep_until("wait-ok", "2027-01-01T00:00:00.000Z")
  let bad_ts : Ref[String?] = { val: None }
  let _ = try {
    step.sleep_until("wait-bad", "not-a-date")
    ()
  } catch {
    err => bad_ts.val = Some(err.message())
  }
  assert_true(bad_ts.val.unwrap_or("").contains("Invalid timestamp"))
}

///|
extern "js" fn js_p1_make_start_tls_fail_state() -> @cf_sys.JsValue =
  #| () => {
  #|   const tracker = { upgradedClosed: false };
  #|   const state = {
  #|     reader: null,
  #|     writer: null,
  #|     closed: false,
  #|     socket: {
  #|       startTls() {
  #|         return {
  #|           opened: Promise.reject(new Error("tls-handshake-failed")),
  #|           closed: Promise.resolve(),
  #|           async close() {
  #|             tracker.upgradedClosed = true;
  #|           },
  #|         };
  #|       },
  #|     },
  #|   };
  #|   return { state, tracker };
  #| }

///|
async test "P1: TcpSocket::start_tls closes upgraded socket if opened rejects" {
  let h = js_p1_make_start_tls_fail_state()
  let sock : TcpSocket = { state: @cf_sys.js_object_get(h, "state") }
  let err_msg : Ref[String?] = { val: None }
  let _ = try {
    let _ = sock.start_tls(expected_server_hostname="example.com")
    ()
  } catch {
    err => err_msg.val = Some(err.message())
  }
  assert_eq(err_msg.val, Some("tls-handshake-failed"))
  let tracker = @cf_sys.js_object_get(h, "tracker")
  assert_eq(
    @cf_sys.js_as_bool(@cf_sys.js_object_get(tracker, "upgradedClosed")),
    true,
  )
}

///|
extern "js" fn js_p1_make_fetcher_and_ctx() -> @cf_sys.JsValue =
  #| () => {
  #|   const waited = [];
  #|   return {
  #|     waited,
  #|     fetcher: {
  #|       async fetch(input) {
  #|         return new Response("fetched:" + String(input.url || input));
  #|       },
  #|     },
  #|     ctx: {
  #|       exports: { FOO: 123 },
  #|       waitUntil(p) { waited.push(p); },
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_p1_await_all(arr : @cf_sys.JsValue) -> @cf_sys.JsPromise =
  #| (arr) => Promise.all(arr)

///|
async test "P1: ServiceFetcher::from_fetcher and ExecutionContext exports_js / wait_until_logged" {
  let h = js_p1_make_fetcher_and_ctx()
  let fetcher = @cf_sys.Fetcher::from_js_value(
    @cf_sys.js_object_get(h, "fetcher"),
  )
  let svc = ServiceFetcher::from_fetcher(fetcher)
  let resp = svc.fetch("https://svc.internal/hello")
  assert_eq(resp.read_text(), "fetched:https://svc.internal/hello")

  let ctx = ExecutionContext::from_js(@cf_sys.js_object_get(h, "ctx"))
  assert_eq(
    @cf_sys.js_as_int(@cf_sys.js_object_get(ctx.exports_js(), "FOO")),
    123,
  )
  let ran : Ref[Bool] = { val: false }
  ctx.wait_until_logged("bg-job", () => {
    ran.val = true
    raise NonRetryableError("bg-boom")
  })
  let _ = @cf_sys.await_promise(
    js_p1_await_all(@cf_sys.js_object_get(h, "waited")),
  )
  assert_eq(ran.val, true)
}
