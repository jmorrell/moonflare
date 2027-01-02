import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { build as esbuild } from "esbuild";
import { moonflare } from "../vite-plugin/index.mjs";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");

const ERGONOMICS_WORKER_MBT = String.raw`
///|
extern "js" fn js_boom_e2e(msg : String) -> Unit =
  #| (msg) => { throw new Error(msg); }

///|
#derive(Eq, Debug, FromJson, ToJson)
struct TypedSqlRow {
  id : Int64
  safe_id : @cf.SafeInt64
  active : Bool
  archived : Bool
  note : String?
}

///|
#derive(Eq, Debug, FromJson, ToJson)
struct ItemRow {
  id : Int
  name : String
  note : String?
}

///|
#derive(Eq, Debug, FromJson, ToJson)
struct MetaTag {
  version : Int
  owner : String
}

///|
pub struct ErgoDo {
  ctx : @workers.DurableObjectContext
  env : @workers.Env
}

///|
pub fn ErgoDo::init(
  ctx : @workers.DurableObjectContext,
  env : @workers.Env,
) -> ErgoDo {
  let _ = ctx.storage.sql.exec(
    "CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, note TEXT, raw BLOB)",
  ) catch {
    _ => { rows: [], column_names: [], rows_read: 0L, rows_written: 0L }
  }
  { ctx, env }
}

///|
fn bytes_to_hex(b : Bytes) -> String {
  let digits = "0123456789abcdef"
  let buf = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    let hi = (v >> 4) & 0xf
    let lo = v & 0xf
    buf.write_char(Int::unsafe_to_char(digits[hi].to_int()))
    buf.write_char(Int::unsafe_to_char(digits[lo].to_int()))
  }
  buf.to_string()
}

///|
pub impl @workers.DurableObject for ErgoDo with fetch(self, req) {
  match req.url.pathname {
    "/sql-test" => {
      let sql = self.ctx.storage.sql
      let _ = sql.exec("DELETE FROM items")

      let injection = "'; DROP TABLE items; --"
      let none_note : String? = None
      let blob_bytes = b"\x00\x01\xde\xad\xff"

      let q1 = @workers.SqlQuery::new()
      q1 <+ "INSERT INTO items (id, name, note, raw) VALUES (\{1}, \{injection}, \{none_note}, \{blob_bytes})"
      let _ = sql.exec_query(q1)

      let _ = sql.exec_params(
        "INSERT INTO items (id, name, note, raw) VALUES (?, ?, ?, ?)",
        [2, "alice", Some("hello"), b"\xca\xfe"],
      )
      let _ = sql.exec_params(
        "INSERT INTO items (id, name, note, raw) VALUES (?, ?, ?, ?)",
        [3, "bob", (None : String?), b""],
      )

      // Exact lookup for SQL injection payload treated strictly as a bound string
      let q_inj = @workers.SqlQuery::new()
      q_inj <+ "SELECT id, name, note, raw FROM items WHERE name = \{injection}"
      let inj_raw = sql.exec_query_raw(q_inj)
      let inj_matched = inj_raw.rows.length() == 1 &&
        inj_raw.rows[0] == [
          @workers.SqlValue::Int(1L),
          @workers.SqlValue::Text(injection),
          @workers.SqlValue::Null,
          @workers.SqlValue::Blob(blob_bytes),
        ]

      // Non-empty write_in
      let q_in = @workers.SqlQuery::new()
      let pick : Array[Int] = [1, 3]
      q_in <+ "SELECT id FROM items WHERE id IN (\{q => q.write_in(pick)}) ORDER BY id"
      let in_rows = sql.exec_query_raw(q_in).rows.map(fn(r) {
        match r[0].as_int() {
          Some(i) => Json::number(i.to_double())
          None => Json::null()
        }
      })

      // Empty write_in: IN -> 0 rows, NOT IN -> all 3 rows
      let empty : Array[Int] = []
      let q_empty_in = @workers.SqlQuery::new()
      q_empty_in <+ "SELECT id FROM items WHERE id IN (\{q => q.write_in(empty)}) ORDER BY id"
      let empty_in_count = sql.exec_query(q_empty_in).rows.length()

      let q_empty_not_in = @workers.SqlQuery::new()
      q_empty_not_in <+ "SELECT id FROM items WHERE id NOT IN (\{q => q.write_in(empty)}) ORDER BY id"
      let empty_not_in_count = sql.exec_query(q_empty_not_in).rows.length()

      @http.Response::json(
        {
          "inj_matched": inj_matched,
          "in_ids": Json::array(in_rows),
          "empty_in_count": empty_in_count,
          "empty_not_in_count": empty_not_in_count,
          "header_echo": req.header("x-caller").unwrap_or(""),
        },
        headers={ "x-do-origin": "ergo-do" },
      )
    }
    "/sse" =>
      @http.Response::sse(
        async fn(writer) {
          writer.send("one", event="step", id="1")
          writer.send("two", event="step", id="2")
          writer.close()
        },
        headers=[("x-do-sse", "direct")],
      )
    "/ws" => {
      let (client, server) = @http.WebSocketPair::new()
      self.ctx.accept_websocket(server)
      @http.websocket_upgrade_response(client)
    }
    "/do/int64-and-null" => {
      let sql = self.ctx.storage.sql
      let _ = sql.exec("DELETE FROM items")
      // 1. Safe Int64 boundary (2^53 - 1) round-trips losslessly via exec_query_raw
      let q_safe = @workers.SqlQuery::new()
      q_safe <+ "INSERT INTO items (id, name, note) VALUES (\{9007199254740991L}, \{"max-safe"}, \{(None : String?)})"
      let _ = sql.exec_query(q_safe)
      let q_safe_read = @workers.SqlQuery::new()
      q_safe_read <+ "SELECT id, name, note FROM items WHERE name = \{"max-safe"}"
      let raw_safe = sql.exec_query_raw(q_safe_read)
      let safe_int64_ok = raw_safe.rows.length() == 1 &&
        raw_safe.rows[0][0] == @workers.SqlValue::Int(9007199254740991L)

      // 2. M3: NULL column decodes into Option[String] (None) via rows_as / one_as
      let q_null = @workers.SqlQuery::new()
      q_null <+ "INSERT INTO items (id, name, note) VALUES (\{42}, \{"null-row"}, \{(None : String?)})"
      let _ = sql.exec_query(q_null)
      let q_read = @workers.SqlQuery::new()
      q_read <+ "SELECT id, name, note FROM items WHERE id = \{42}"
      let decoded_one : ItemRow? = sql.exec_query(q_read).one_as()
      let decoded_all : Array[ItemRow] = sql.exec_query(q_read).rows_as()

      // 2b. P0 #1: DO SQLite rows_as / one_as decode Int64, SafeInt64, and 0/1 Bool
      let _ = sql.exec(
        "CREATE TABLE IF NOT EXISTS typed_rows (id INTEGER PRIMARY KEY, safe_id INTEGER NOT NULL, active INTEGER NOT NULL, archived INTEGER NOT NULL, note TEXT)",
      )
      let _ = sql.exec("DELETE FROM typed_rows")
      let q_typed_ins = @workers.SqlQuery::new()
      q_typed_ins <+ "INSERT INTO typed_rows (id, safe_id, active, archived, note) VALUES (\{9007199254740991L}, \{@cf.SafeInt64(123456L)}, \{true}, \{false}, \{(None : String?)})"
      let _ = sql.exec_query(q_typed_ins)
      let q_typed_sel = @workers.SqlQuery::new()
      q_typed_sel <+ "SELECT id, safe_id, active, archived, note FROM typed_rows WHERE id = \{9007199254740991L}"
      let typed_one : TypedSqlRow? = sql.exec_query(q_typed_sel).one_as()
      let typed_all : Array[TypedSqlRow] = sql.exec_query(q_typed_sel).rows_as()
      let typed_decode_ok = match typed_one {
        Some(r) =>
          typed_all.length() == 1 &&
          r.id == 9007199254740991L &&
          r.safe_id == @cf.SafeInt64(123456L) &&
          r.active == true &&
          r.archived == false &&
          r.note is None
        None => false
      }

      // 3. H4: > 2^53 - 1 rejected cleanly on both exec_query and exec_raw
      let q_unsafe = @workers.SqlQuery::new()
      q_unsafe <+ "SELECT \{9007199254740992L}"
      let unsafe_err : Ref[String] = { val: "" }
      let _ = try {
        let _ = sql.exec_query(q_unsafe)
        ()
      } catch {
        err => unsafe_err.val = err.message()
      }

      let raw_unsafe_err : Ref[String] = { val: "" }
      let _ = try {
        let _ = sql.exec_raw("SELECT ?", params=[
          @workers.SqlValue::Int(-9007199254740992L),
        ])
        ()
      } catch {
        err => raw_unsafe_err.val = err.message()
      }

      @http.Response::json({
        "safe_int64_ok": safe_int64_ok,
        "one_null_ok": match decoded_one {
          Some(r) => r.id == 42 && r.name == "null-row" && r.note is None
          None => false
        },
        "all_count": decoded_all.length(),
        "typed_decode_ok": typed_decode_ok,
        "unsafe_rejected": unsafe_err.val.contains("9007199254740991") &&
          unsafe_err.val.contains("Text"),
        "raw_unsafe_rejected": raw_unsafe_err.val.contains("9007199254740991") &&
          raw_unsafe_err.val.contains("Text"),
      })
    }
    "/do/sql-error-meta" => {
      let captured : Ref[@cf.CfError?] = { val: None }
      let _ = try {
        let _ = self.ctx.storage.sql.exec("SELECT * FROM definitely_missing_table_xyz")
        ()
      } catch {
        err => captured.val = Some(err)
      }
      match captured.val {
        Some(err) =>
          @http.Response::json({
            "message": err.message(),
            "has_name": err.name() is Some(_),
            "name": err.name().unwrap_or(""),
            "has_stack": err.stack() is Some(_),
            "has_raw": err.raw() is Some(_),
            "retryable": err.is_retryable(),
            "overloaded": err.is_overloaded(),
          })
        None => @http.Response::error("expected sql error", status=500)
      }
    }
    "/do/sync-ws-meta" => {
      let (client, server) = @http.WebSocketPair::new()
      self.ctx.accept_websocket(server, tags=["sync-tag"])
      self.ctx.set_websocket_auto_response("ping", "pong")
      let count = self.ctx.get_websockets(tag="sync-tag").length()
      let tags = self.ctx.get_tags(server)
      server.close(code=1000, reason="done")
      let _ = client
      @http.Response::json({ "count": count, "tags": tags })
    }
    "/do/forward" => {
      if req.header("upgrade").unwrap_or("").to_lower() == "websocket" {
        let (client, server) = @http.WebSocketPair::new()
        self.ctx.accept_websocket(server)
        @http.websocket_upgrade_response(client)
      } else {
        let body = req.text()
        @http.Response::json({
          "method": req.http_method.to_string(),
          "header": req.header("x-forward-test").unwrap_or(""),
          "body": body,
        })
      }
    }
    "/do/forward-override" => {
      let body = req.text()
      @http.Response::json({
        "method": req.http_method.to_string(),
        "header": req.header("x-forward-test").unwrap_or(""),
        "body": body,
      })
    }
    _ => @http.Response::not_found()
  }
}

///|
pub impl @workers.DurableObject for ErgoDo with web_socket_message(
  _self,
  ws,
  message,
) {
  match message {
    @http.WebSocketMessage::Text(text) => ws.send_text("do-echo:" + text)
    @http.WebSocketMessage::Binary(bytes) => ws.send_bytes(bytes)
  }
}

///|
fn[T : ToJson] opt_to_json(opt : T?) -> Json {
  match opt {
    Some(v) => ToJson::to_json(v)
    None => Json::null()
  }
}

///|
pub async fn fetch(
  req : @http.Request,
  env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> @http.Response raise Error {
  match req.url.pathname {
    "/d1-sql" => {
      let db = @cf.D1Database::from_env(env, "DB")
      let _ = db
        .prepare(
          "CREATE TABLE IF NOT EXISTS d1_items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, note TEXT, raw BLOB)",
        )
        .run()
      let _ = db.prepare("DELETE FROM d1_items").run()

      let injection = "x' OR '1'='1; DROP TABLE d1_items; --"
      let none_note : String? = None
      let blob = b"\x00\x01\xde\xad"

      let q_ins = @cf.SqlQuery::new()
      q_ins <+ "INSERT INTO d1_items (id, name, note, raw) VALUES (\{1}, \{injection}, \{none_note}, \{blob})"
      let _ = db.run_query(q_ins)

      let _ = db
        .prepare("INSERT INTO d1_items (id, name, note, raw) VALUES (?, ?, ?, ?)")
        .bind_params([2, "alice", Some("hi"), b"\xbe\xef"])
        .run()
      let _ = db
        .prepare("INSERT INTO d1_items (id, name, note, raw) VALUES (?, ?, ?, ?)")
        .bind_params([3, "bob", (None : String?), b""])
        .run()

      // SQL injection parameter treated strictly as text + verify blob type/hex & NULL
      let q_check = @cf.SqlQuery::new()
      q_check <+ "SELECT id, name, note, typeof(raw) AS raw_type, hex(raw) AS raw_hex FROM d1_items WHERE name = \{injection}"
      let check_res = db.query(q_check)
      let check_row = @cf.js_to_json(check_res.results[0])

      // first_as + query_as with write_in (non-empty) and write_in (empty IN + NOT IN)
      let q_first = @cf.SqlQuery::new()
      q_first <+ "SELECT id, name, note FROM d1_items WHERE id = \{2}"
      let first_item : ItemRow? = db.first_as(q_first)

      let q_in = @cf.SqlQuery::new()
      let wanted : Array[Int] = [1, 2]
      q_in <+ "SELECT id, name, note FROM d1_items WHERE id IN (\{q => q.write_in(wanted)}) ORDER BY id"
      let in_items : Array[ItemRow] = db.query_as(q_in)

      let empty : Array[Int] = []
      let q_empty_in = @cf.SqlQuery::new()
      q_empty_in <+ "SELECT id, name, note FROM d1_items WHERE id IN (\{q => q.write_in(empty)})"
      let empty_in : Array[ItemRow] = db.query_as(q_empty_in)

      let q_empty_not_in = @cf.SqlQuery::new()
      q_empty_not_in <+ "SELECT id, name, note FROM d1_items WHERE id NOT IN (\{q => q.write_in(empty)}) ORDER BY id"
      let empty_not_in : Array[ItemRow] = db.query_as(q_empty_not_in)

      @http.Response::json({
        "check_row": check_row,
        "first_item": opt_to_json(first_item),
        "in_count": in_items.length(),
        "empty_in_count": empty_in.length(),
        "empty_not_in_count": empty_not_in.length(),
      })
    }
    "/html" => {
      let title = "<script>alert('xss' & \"q\")</script>"
      let trusted = "<strong>trusted</strong>"
      let items = ["a & b", "<tag>", "ok"]
      let doc = @http.Html::new()
      doc <+ $|<!doctype html>
             $|<h1>\{title}</h1>
             $|<div>\{@http.Html::raw(trusted)}</div>
             $|<ul>\{h => for item in items { h <+ "<li>\{item}</li>" }}</ul>
      @http.Response::html(doc, headers=[("x-html", "escaped")])
    }
    "/html-raw" => @http.Response::html_raw("<p>raw-trusted</p>", status=201)
    "/headers" => {
      let mode = req.query("mode").unwrap_or("array")
      match mode {
        "array" =>
          @http.Response::text(
            "array",
            headers=[("x-a", "1"), ("x-b", "2")],
          )
        "map" =>
          @http.Response::text(
            "map",
            headers={ "x-m": "from-map" },
          )
        _ => {
          let h = @http.Headers::new()
          h.set("x-h", "from-headers")
          h.append("x-dup", "one")
          h.append("x-dup", "two")
          @http.Response::text("headers", headers=h)
        }
      }
    }
    "/form" => {
      let fd = req.form_data() catch {
        err =>
          return @http.Response::text(err.message(), status=413)
      }
      let title = fd.get_text("title").unwrap_or("")
      let file_info : Json = match fd.get("upload") {
        Some(@http.FormField::File(name~, content_type~, data~)) =>
          {
            "name": name,
            "content_type": content_type,
            "hex": bytes_to_hex(data),
            "len": data.length(),
          }
        _ => Json::null()
      }
      @http.Response::json({
        "title": title,
        "file": file_info,
        "entry_count": fd.entries().length(),
      })
    }
    "/bad-header-after-await" => {
      let kv = @cf.KVNamespace::from_env(env, "KV")
      let _ = kv.get_text("k-text")
      @http.Response::redirect("https://a.com/\r\nbad")
    }
    "/js-throw-after-await" => {
      let kv = @cf.KVNamespace::from_env(env, "KV")
      let _ = kv.get_text("k-text")
      js_boom_e2e("raw-boom-after-await")
      @http.Response::text("unreachable")
    }
    "/r2-conditional" => {
      let r2 = @cf.R2Bucket::from_env(env, "BUCKET")
      let put_obj = r2.put_stream(
        "cond.txt",
        @cf.ReadableStream::from_bytes(b"hello-r2-stream"),
      )
      let actual_etag = match put_obj {
        Some(obj) => obj.etag()
        None => ""
      }
      let fail_opts = @cf.R2GetOptions::new(
        only_if=@cf.R2Conditional::new(etag_matches="wrong-etag-value"),
      )
      let cond_fail_info : Json = match r2.get_conditional("cond.txt", fail_opts) {
        @cf.R2GetResult::PreconditionFailed(meta) =>
          { "kind": "precondition_failed", "key": meta.key(), "etag_match": meta.etag() == actual_etag }
        @cf.R2GetResult::Found(_) => { "kind": "found" }
        @cf.R2GetResult::Missing => { "kind": "missing" }
      }
      let get_obj_on_fail_is_none = r2.get_object("cond.txt", options=fail_opts) is None

      let ok_opts = @cf.R2GetOptions::new(
        only_if=@cf.R2Conditional::new(etag_matches=actual_etag),
      )
      let cond_ok_text = match r2.get_conditional("cond.txt", ok_opts) {
        @cf.R2GetResult::Found(body) => body.text()
        _ => ""
      }
      let cond_missing = match r2.get_conditional("absent-cond.txt", ok_opts) {
        @cf.R2GetResult::Missing => true
        _ => false
      }
      // P0 #2: quoted & weak ETag strings normalize cleanly in real workerd R2
      let weak_header = "W/\"" + actual_etag + "\""
      let weak_cond = match @cf.R2Conditional::from_if_none_match(weak_header) {
        Some(c) => c
        None => @cf.R2Conditional::new(etag_does_not_match=weak_header)
      }
      let weak_not_modified = match
        r2.get_conditional("cond.txt", @cf.R2GetOptions::new(only_if=weak_cond)) {
        @cf.R2GetResult::PreconditionFailed(_) => true
        _ => false
      }
      let quoted_ok_text = match
        r2.get_conditional(
          "cond.txt",
          @cf.R2GetOptions::new(
            only_if=@cf.R2Conditional::new(
              etag_matches="\"" + actual_etag + "\"",
            ),
          ),
        ) {
        @cf.R2GetResult::Found(body) => body.text()
        _ => ""
      }
      @http.Response::json({
        "cond_fail": cond_fail_info,
        "get_obj_on_fail_is_none": get_obj_on_fail_is_none,
        "cond_ok_text": cond_ok_text,
        "cond_missing": cond_missing,
        "weak_not_modified": weak_not_modified,
        "quoted_ok_text": quoted_ok_text,
      })
    }
    "/d1-int64" => {
      let db = @cf.D1Database::from_env(env, "DB")
      let _ = db
        .prepare("CREATE TABLE IF NOT EXISTS big_ids (id INTEGER PRIMARY KEY, snowflake TEXT)")
        .run()
      let _ = db.prepare("DELETE FROM big_ids").run()
      let q_safe = @cf.SqlQuery::new()
      q_safe <+ "INSERT INTO big_ids (id, snowflake) VALUES (\{9007199254740991L}, \{"9007199254740993"})"
      let _ = db.run_query(q_safe)
      let q_read = @cf.SqlQuery::new()
      q_read <+ "SELECT id, snowflake FROM big_ids WHERE snowflake = \{"9007199254740993"}"
      let read_res = db.query(q_read)
      let read_row = @cf.js_to_json(read_res.results[0])

      // P0 #1: D1 query_as / first_as decode Int64, SafeInt64, and 0/1 Bool
      let _ = db
        .prepare("CREATE TABLE IF NOT EXISTS d1_typed_rows (id INTEGER PRIMARY KEY, safe_id INTEGER NOT NULL, active INTEGER NOT NULL, archived INTEGER NOT NULL, note TEXT)")
        .run()
      let _ = db.prepare("DELETE FROM d1_typed_rows").run()
      let q_d1_typed_ins = @cf.SqlQuery::new()
      q_d1_typed_ins <+ "INSERT INTO d1_typed_rows (id, safe_id, active, archived, note) VALUES (\{9007199254740991L}, \{@cf.SafeInt64(123456L)}, \{true}, \{false}, \{(None : String?)})"
      let _ = db.run_query(q_d1_typed_ins)
      let q_d1_typed_sel = @cf.SqlQuery::new()
      q_d1_typed_sel <+ "SELECT id, safe_id, active, archived, note FROM d1_typed_rows WHERE id = \{9007199254740991L}"
      let d1_typed_one : TypedSqlRow? = db.first_as(q_d1_typed_sel)
      let d1_typed_all : Array[TypedSqlRow] = db.query_as(q_d1_typed_sel)
      let d1_typed_decode_ok = match d1_typed_one {
        Some(r) =>
          d1_typed_all.length() == 1 &&
          r.id == 9007199254740991L &&
          r.safe_id == @cf.SafeInt64(123456L) &&
          r.active == true &&
          r.archived == false &&
          r.note is None
        None => false
      }

      let q_unsafe = @cf.SqlQuery::new()
      q_unsafe <+ "SELECT \{9007199254740992L}"
      let unsafe_err : Ref[String] = { val: "" }
      let _ = try {
        let _ = db.query(q_unsafe)
        ()
      } catch {
        err => unsafe_err.val = err.message()
      }
      @http.Response::json({
        "read_row": read_row,
        "typed_decode_ok": d1_typed_decode_ok,
        "unsafe_rejected": unsafe_err.val.contains("9007199254740991") &&
          unsafe_err.val.contains("Text"),
      })
    }
    "/queue-log" => {
      let kv = @cf.KVNamespace::from_env(env, "KV")
      let raw = kv.get_text("q-log").unwrap_or("[]")
      @http.Response::json_str(raw)
    }
    "/kv-r2" => {
      let kv = @cf.KVNamespace::from_env(env, "KV")
      let meta_in : MetaTag = { version: 3, owner: "jeremy" }
      kv.put_text(
        "k-text",
        "hello-world",
        options=@cf.KVNamespacePutOptions::new(
          metadata=@cf.json_to_js(ToJson::to_json(meta_in)),
        ),
      )
      let (kv_t, kv_tm) = kv.get_with_metadata_text("k-text")

      let item_in : ItemRow = { id: 11, name: "alpha", note: Some("ok") }
      kv.put_value(
        "k-item",
        item_in,
        options=@cf.KVNamespacePutOptions::new(
          metadata=@cf.json_to_js(ToJson::to_json(meta_in)),
        ),
      )
      let (kv_j, _kv_jm) = kv.get_with_metadata_json("k-item")
      let (kv_typed, kv_meta) : (ItemRow?, MetaTag?) = kv.get_with_metadata_as("k-item")

      let r2 = @cf.R2Bucket::from_env(env, "BUCKET")
      let _ = r2.put_json("raw.json", { "flag": true, "n": 42 })
      let r2_raw = r2.get_json("raw.json")
      let _ = r2.put_value("item.json", item_in)
      let r2_item : ItemRow? = r2.get_as("item.json")
      let r2_missing = r2.get_json("missing.json")

      @http.Response::json({
        "kv_t": match kv_t { Some(s) => Json::string(s); None => Json::null() },
        "kv_tm": kv_tm.unwrap_or(Json::null()),
        "kv_j": kv_j.unwrap_or(Json::null()),
        "kv_typed": opt_to_json(kv_typed),
        "kv_meta": opt_to_json(kv_meta),
        "r2_raw": r2_raw.unwrap_or(Json::null()),
        "r2_item": opt_to_json(r2_item),
        "r2_missing": r2_missing is None,
      })
    }
    "/do/sql" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/sql-test", headers={ "x-caller": "worker-map" })
    }
    "/do/sse" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/sse")
    }
    "/do/ws" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/ws", headers=[("Upgrade", "websocket")])
    }
    "/do/int64-and-null" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/do/int64-and-null")
    }
    "/do/forward" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch(req)
    }
    "/do/forward-override" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch(
        req,
        http_method=Put,
        headers=[("x-forward-test", "overridden")],
        body=@workers.encode_utf8("replaced-body"),
      )
    }
    "/workers-direct" => {
      let kv = @cf.KVNamespace::from_env(env, "KV")
      let span_res = try {
        @workers.tracing().enter_span("ergo.direct", fn(_s) { "ok" })
      } catch {
        _ => "no-tracing"
      }
      @workers.wait_until(async fn() noraise {
        let _ = kv.put_text("workers-bg", "ran") catch { _ => () }
      })
      @http.Response::json({ "span": span_res })
    }
    "/do/sql-error-meta" => {
      let stub = @workers.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/do/sql-error-meta")
    }
    "/do/sync-ws-meta" => {
      let ns = @workers.durable_object(env, "ERGO_DO")
      let uid = ns.new_unique_id()
      let resp = ns.get_by_id(uid).fetch("https://do/do/sync-ws-meta")
      let payload = resp.read_json()
      @http.Response::json({
        "uid_len": uid.length(),
        "do_payload": payload,
      })
    }
    "/cf-error-meta" => {
      let p = js_reject_cf_meta_error()
      let caught : Ref[@cf.CfError?] = { val: None }
      let _ = try {
        let _ = @cf.await_promise(p)
        ()
      } catch {
        err => caught.val = Some(err)
      }
      let roundtrip_p = @workers.run_js_promise(async fn() {
        let _ = @cf.await_promise(js_reject_cf_meta_error())
        @cf.js_undefined()
      })
      let rt_caught : Ref[@cf.CfError?] = { val: None }
      let _ = try {
        let _ = @cf.await_promise(@cf.JsPromise::from_js_value(roundtrip_p))
        ()
      } catch {
        err => rt_caught.val = Some(err)
      }
      match (caught.val, rt_caught.val) {
        (Some(err), Some(rt)) =>
          @http.Response::json({
            "message": err.message(),
            "name": err.name().unwrap_or(""),
            "has_stack": err.stack() is Some(_),
            "retryable": err.is_retryable(),
            "overloaded": err.is_overloaded(),
            "cause": err.cause().unwrap_or(""),
            "has_raw": err.raw() is Some(_),
            "rt_retryable": rt.is_retryable(),
            "rt_overloaded": rt.is_overloaded(),
            "rt_name": rt.name().unwrap_or(""),
            "rt_has_stack": rt.stack() is Some(_),
          })
        _ => @http.Response::error("expected CfError", status=500)
      }
    }
    _ => @http.Response::not_found()
  }
}

///|
extern "js" fn js_reject_cf_meta_error() -> @cf.JsPromise =
  #| () => {
  #|   const err = new Error("shard overloaded", { cause: new Error("hot partition") });
  #|   err.name = "DurableObjectError";
  #|   err.retryable = true;
  #|   err.overloaded = true;
  #|   return Promise.reject(err);
  #| }

///|
pub async fn queue(
  batch : @workers.MessageBatch,
  env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> Unit raise Error {
  let kv = @cf.KVNamespace::from_env(env, "KV")
  let prev = match kv.get_json("q-log") {
    Some(Json::Array(arr)) => arr
    _ => []
  }
  for m in batch.messages {
    let label = match m.body {
      Json::Object(obj) =>
        match obj.get("label") {
          Some(Json::String(s)) => s
          _ => ""
        }
      _ => ""
    }
    prev.push({ "label": label, "attempts": m.attempts })
    // H3: retry "bad" on attempt 1 BEFORE calling ack_all()!
    if label == "bad" && m.attempts == 1 {
      batch.retry(m.id)
    }
  }
  kv.put_text("q-log", Json::array(prev).stringify())
  batch.ack_all()
}
`;

function waitForWsEvent(ws, eventName, timeoutMs = 5_000) {
  return new Promise((resolve, reject) => {
    const cleanup = () => {
      clearTimeout(timer);
      ws.removeEventListener(eventName, onEvent);
      if (eventName !== "error") ws.removeEventListener("error", onError);
    };
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error(`Timed out waiting for WebSocket "${eventName}"`));
    }, timeoutMs);
    const onEvent = (ev) => {
      cleanup();
      resolve(ev);
    };
    const onError = (ev) => {
      cleanup();
      reject(new Error(`WebSocket error: ${ev?.message ?? "error"}`));
    };
    ws.addEventListener(eventName, onEvent);
    if (eventName !== "error") ws.addEventListener("error", onError);
  });
}

describe("Moonflare ergonomics E2E (Miniflare 5 / workerd)", () => {
  let tmpDir = null;
  let mf = null;

  beforeAll(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-ergo-e2e-"));
    const appDir = path.join(tmpDir, "app");
    fs.mkdirSync(appDir, { recursive: true });
    fs.writeFileSync(
      path.join(tmpDir, "moon.work"),
      [
        "members = [",
        `  ${JSON.stringify(path.join(ROOT, "packages", "cf_sys"))},`,
        `  ${JSON.stringify(path.join(ROOT, "packages", "moonflare"))},`,
        '  "./app",',
        "]",
        "",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(appDir, "moon.mod"),
      [
        'name = "ergo_e2e"',
        'version = "0.1.0"',
        'supported_targets = "js"',
        "import {",
        '  "jmorrell/moonflare@0.1.0",',
        "}",
        "",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(appDir, "moon.pkg"),
      [
        "import {",
        '  "jmorrell/moonflare/cf",',
        '  "jmorrell/moonflare/http",',
        '  "jmorrell/moonflare/workers",',
        "}",
        "",
      ].join("\n"),
    );
    const workerMbt = path.join(appDir, "worker.mbt");
    fs.writeFileSync(workerMbt, ERGONOMICS_WORKER_MBT);

    const plugin = moonflare({ release: false });
    const entrySource = await plugin.load.call({ addWatchFile() {} }, workerMbt);
    expect(entrySource).toBeTruthy();

    const bundled = await esbuild({
      stdin: {
        contents: entrySource,
        resolveDir: appDir,
        sourcefile: "worker-entry.mjs",
      },
      bundle: true,
      format: "esm",
      target: "es2022",
      platform: "neutral",
      write: false,
      external: ["cloudflare:workers"],
    });

    const workerName = "moonflare-ergo-e2e";
    mf = new Miniflare({
      workers: [
        {
          config: {
            name: workerName,
            compatibilityDate: "2026-03-01",
            env: {
              DB: { type: "d1", id: "ergo-db" },
              KV: { type: "kv", id: "ergo-kv" },
              BUCKET: { type: "r2", name: "ergo-bucket" },
              JOBS: { type: "queue", name: "ergo-jobs" },
              ERGO_DO: {
                type: "durable-object",
                worker: workerName,
                exportName: "ErgoDo",
              },
            },
            triggers: [
              {
                type: "queue",
                name: "ergo-jobs",
                maxBatchSize: 2,
                maxBatchTimeout: 0,
                maxRetries: 1,
                retryDelay: 0,
              },
            ],
            exports: {
              ErgoDo: {
                type: "durable-object",
                storage: "sqlite",
              },
            },
            manifest: {
              mainModule: "index.js",
              modules: {
                "index.js": {
                  type: "esm",
                  contents: bundled.outputFiles[0].text,
                },
              },
            },
          },
        },
      ],
    });
  }, 120_000);

  afterAll(async () => {
    if (mf) {
      await Promise.race([
        mf.dispose(),
        new Promise((r) => setTimeout(r, 5_000)),
      ]);
    }
    if (tmpDir) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("SqlQuery <+ works end-to-end on real workerd D1 (injection safety, write_in, Option->NULL, Bytes->BLOB)", async () => {
    const resp = await mf.dispatchFetch("https://example.com/d1-sql");
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      check_row: {
        id: 1,
        name: "x' OR '1'='1; DROP TABLE d1_items; --",
        note: null,
        raw_type: "blob",
        raw_hex: "0001DEAD",
      },
      first_item: { id: 2, name: "alice", note: "hi" },
      in_count: 2,
      empty_in_count: 0,
      empty_not_in_count: 3,
    });
  });

  it("SqlQuery <+ works end-to-end on real workerd SQLite DO SqlStorage (exec_query, exec_query_raw, exec_params)", async () => {
    const resp = await mf.dispatchFetch("https://example.com/do/sql");
    expect(resp.status).toBe(200);
    expect(resp.headers.get("x-do-origin")).toBe("ergo-do");
    expect(await resp.json()).toEqual({
      inj_matched: true,
      in_ids: [1, 3],
      empty_in_count: 0,
      empty_not_in_count: 3,
      header_echo: "worker-map",
    });
  });

  it("Html <+ auto-escapes untrusted values, preserves Html::raw, supports loops, and renders Html::to_response", async () => {
    const resp = await mf.dispatchFetch("https://example.com/html");
    expect(resp.status).toBe(200);
    expect(resp.headers.get("content-type")).toContain("text/html");
    expect(resp.headers.get("x-html")).toBe("escaped");
    const html = await resp.text();
    expect(html).toContain(
      "<h1>&lt;script&gt;alert(&#39;xss&#39; &amp; &quot;q&quot;)&lt;/script&gt;</h1>",
    );
    expect(html).toContain("<div><strong>trusted</strong></div>");
    expect(html).toContain("<ul><li>a &amp; b</li><li>&lt;tag&gt;</li><li>ok</li></ul>");
  });

  it("&ToHeaders works with Array[(String, String)], Map[String, String], and Headers", async () => {
    const rArr = await mf.dispatchFetch("https://example.com/headers?mode=array");
    expect(rArr.headers.get("x-a")).toBe("1");
    expect(rArr.headers.get("x-b")).toBe("2");

    const rMap = await mf.dispatchFetch("https://example.com/headers?mode=map");
    expect(rMap.headers.get("x-m")).toBe("from-map");

    const rHdr = await mf.dispatchFetch("https://example.com/headers?mode=headers");
    expect(rHdr.headers.get("x-h")).toBe("from-headers");
    expect(rHdr.headers.get("x-dup")).toBe("one, two");
  });

  it("V8 native FormData parses multipart text fields and binary file uploads in workerd", async () => {
    const fd = new FormData();
    fd.append("title", "hello-form");
    fd.append(
      "upload",
      new File([new Uint8Array([0x00, 0xde, 0xad, 0xbe, 0xef])], "bin.dat", {
        type: "application/octet-stream",
      }),
    );
    const req = new Request("https://example.com/form", {
      method: "POST",
      body: fd,
    });
    const resp = await mf.dispatchFetch("https://example.com/form", {
      method: "POST",
      headers: { "content-type": req.headers.get("content-type") },
      body: new Uint8Array(await req.arrayBuffer()),
    });
    expect(resp.status).toBe(200);
    expect(await resp.json()).toEqual({
      title: "hello-form",
      file: {
        name: "bin.dat",
        content_type: "application/octet-stream",
        hex: "00deadbeef",
        len: 5,
      },
      entry_count: 2,
    });
  });

  it("KV metadata helpers and R2 JSON/typed helpers work end-to-end in workerd", async () => {
    const resp = await mf.dispatchFetch("https://example.com/kv-r2");
    expect(resp.status).toBe(200);
    expect(await resp.json()).toEqual({
      kv_t: "hello-world",
      kv_tm: { version: 3, owner: "jeremy" },
      kv_j: { id: 11, name: "alpha", note: "ok" },
      kv_typed: { id: 11, name: "alpha", note: "ok" },
      kv_meta: { version: 3, owner: "jeremy" },
      r2_raw: { flag: true, n: 42 },
      r2_item: { id: 11, name: "alpha", note: "ok" },
      r2_missing: true,
    });
  });

  it("Durable Object fetch returns streaming SSE @http.Response and 101 WebSocket @http.Response directly", async () => {
    // Direct SSE streaming from DO fetch -> Worker stub.fetch -> client
    const sseResp = await mf.dispatchFetch("https://example.com/do/sse");
    expect(sseResp.status).toBe(200);
    expect(sseResp.headers.get("content-type")).toContain("text/event-stream");
    expect(sseResp.headers.get("x-do-sse")).toBe("direct");
    expect(await sseResp.text()).toBe(
      "event: step\nid: 1\ndata: one\n\nevent: step\nid: 2\ndata: two\n\n",
    );

    // Direct 101 WebSocket upgrade from DO fetch -> Worker stub.fetch -> client
    const wsResp = await mf.dispatchFetch("https://example.com/do/ws", {
      headers: { Upgrade: "websocket" },
    });
    expect(wsResp.status).toBe(101);
    const ws = wsResp.webSocket;
    expect(ws).toBeTruthy();
    ws.accept();
    const msgPromise = waitForWsEvent(ws, "message");
    ws.send("ping-direct");
    const ev = await msgPromise;
    expect(ev.data).toBe("do-echo:ping-direct");
    ws.close(1000, "done");
  });

  it("H1: bad header after await and raw JS throw after await settle cleanly instead of hanging in workerd", async () => {
    const settleOrTimeout = (promise) =>
      Promise.race([
        promise.then(
          (r) => ({ ok: true, status: r.status }),
          (e) => ({ ok: false, error: String(e) }),
        ),
        new Promise((_, reject) =>
          setTimeout(() => reject(new Error("Request hung!")), 5_000),
        ),
      ]);

    const badHdr = await settleOrTimeout(
      mf.dispatchFetch("https://example.com/bad-header-after-await"),
    );
    expect(badHdr.ok ? badHdr.status >= 500 : Boolean(badHdr.error)).toBe(true);

    const jsThrow = await settleOrTimeout(
      mf.dispatchFetch("https://example.com/js-throw-after-await"),
    );
    expect(jsThrow.ok ? jsThrow.status >= 500 : Boolean(jsThrow.error)).toBe(true);
  });

  it("H2 + R2Bucket::put_stream: conditional onlyIf returns PreconditionFailed(R2Object) and get_object returns None in workerd", async () => {
    const resp = await mf.dispatchFetch("https://example.com/r2-conditional");
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      cond_fail: {
        kind: "precondition_failed",
        key: "cond.txt",
        etag_match: true,
      },
      get_obj_on_fail_is_none: true,
      cond_ok_text: "hello-r2-stream",
      cond_missing: true,
      weak_not_modified: true,
      quoted_ok_text: "hello-r2-stream",
    });
  });

  it("H3: Queue batch.retry(bad) followed by batch.ack_all() preserves retry in real workerd", async () => {
    const producer = await mf.getQueueProducer("JOBS");
    await producer.sendBatch([
      { body: { label: "good" } },
      { body: { label: "bad" } },
    ]);

    let deliveries = [];
    const deadline = Date.now() + 10_000;
    while (Date.now() < deadline) {
      const r = await mf.dispatchFetch("https://example.com/queue-log");
      deliveries = await r.json();
      if (deliveries.some((d) => d.label === "bad" && d.attempts === 2)) {
        break;
      }
      await new Promise((res) => setTimeout(res, 100));
    }

    const goodAttempts = deliveries
      .filter((d) => d.label === "good")
      .map((d) => d.attempts);
    const badAttempts = deliveries
      .filter((d) => d.label === "bad")
      .map((d) => d.attempts);
    expect(goodAttempts).toEqual([1]);
    expect(badAttempts).toEqual([1, 2]);
  }, 15_000);

  it("H4 + M3: Int64 > 2^53 rejected cleanly on both D1 and DO SqlStorage, and DO rows_as/one_as decode NULL Option fields", async () => {
    const d1Resp = await mf.dispatchFetch("https://example.com/d1-int64");
    const d1Text = await d1Resp.text();
    expect(d1Resp.status, d1Text).toBe(200);
    expect(JSON.parse(d1Text)).toEqual({
      read_row: { id: 9007199254740991, snowflake: "9007199254740993" },
      typed_decode_ok: true,
      unsafe_rejected: true,
    });

    const doResp = await mf.dispatchFetch("https://example.com/do/int64-and-null");
    const doText = await doResp.text();
    expect(doResp.status, doText).toBe(200);
    expect(JSON.parse(doText)).toEqual({
      safe_int64_ok: true,
      one_null_ok: true,
      all_count: 1,
      typed_decode_ok: true,
      unsafe_rejected: true,
      raw_unsafe_rejected: true,
    });
  });

  it("M1: chunked multipart body over 16 MiB (no Content-Length) is rejected cleanly in workerd", async () => {
    const encoder = new TextEncoder();
    const chunk = new Uint8Array(1024 * 1024); // 1 MiB
    let count = 0;
    const stream = new ReadableStream({
      pull(controller) {
        if (count === 0) {
          controller.enqueue(
            encoder.encode(
              '--b123\r\nContent-Disposition: form-data; name="file"; filename="huge.bin"\r\nContent-Type: application/octet-stream\r\n\r\n',
            ),
          );
        }
        count += 1;
        if (count <= 18) {
          controller.enqueue(chunk);
        } else {
          controller.enqueue(encoder.encode("\r\n--b123--\r\n"));
          controller.close();
        }
      },
    });
    const resp = await mf.dispatchFetch("https://example.com/form", {
      method: "POST",
      headers: { "content-type": "multipart/form-data; boundary=b123" },
      body: stream,
      duplex: "half",
    });
    const body = await resp.text();
    expect(resp.status).toBe(413);
    expect(body).toContain("Multipart body too large");
  });

  it("DurableObjectStub::fetch(&FetchInput) forwards POST body/headers, supports overrides, and upgrades WebSockets in workerd", async () => {
    const postResp = await mf.dispatchFetch("https://example.com/do/forward", {
      method: "POST",
      headers: { "x-forward-test": "one-liner" },
      body: "proxied-payload",
    });
    expect(postResp.status).toBe(200);
    expect(await postResp.json()).toEqual({
      method: "POST",
      header: "one-liner",
      body: "proxied-payload",
    });

    const overrideResp = await mf.dispatchFetch("https://example.com/do/forward-override", {
      method: "POST",
      headers: { "x-forward-test": "original" },
      body: "original-body",
    });
    expect(overrideResp.status).toBe(200);
    expect(await overrideResp.json()).toEqual({
      method: "PUT",
      header: "overridden",
      body: "replaced-body",
    });

    const wsResp = await mf.dispatchFetch("https://example.com/do/forward", {
      headers: { Upgrade: "websocket" },
    });
    expect(wsResp.status).toBe(101);
    const ws = wsResp.webSocket;
    expect(ws).toBeTruthy();
    ws.accept();
    const msgPromise = waitForWsEvent(ws, "message");
    ws.send("via-fetch-input");
    const ev = await msgPromise;
    expect(ev.data).toBe("do-echo:via-fetch-input");
    ws.close(1000, "done");

    const directResp = await mf.dispatchFetch("https://example.com/workers-direct");
    expect(directResp.status).toBe(200);
    const directData = await directResp.json();
    expect(["ok", "no-tracing"]).toContain(directData.span);
  });

  it("Pre-1.0 polish: Response::html_raw, sync DO new_unique_id/WS methods, and rich CfError metadata in real workerd", async () => {
    const rawHtmlResp = await mf.dispatchFetch("https://example.com/html-raw");
    expect(rawHtmlResp.status).toBe(201);
    expect(rawHtmlResp.headers.get("content-type")).toBe(
      "text/html; charset=utf-8",
    );
    expect(await rawHtmlResp.text()).toBe("<p>raw-trusted</p>");

    const syncWsResp = await mf.dispatchFetch("https://example.com/do/sync-ws-meta");
    const syncWsText = await syncWsResp.text();
    expect(syncWsResp.status, syncWsText).toBe(200);
    const syncWsJson = JSON.parse(syncWsText);
    expect(syncWsJson.uid_len).toBe(64);
    expect(syncWsJson.do_payload).toEqual({ count: 1, tags: ["sync-tag"] });

    const sqlErrResp = await mf.dispatchFetch("https://example.com/do/sql-error-meta");
    const sqlErrText = await sqlErrResp.text();
    expect(sqlErrResp.status, sqlErrText).toBe(200);
    const sqlErrJson = JSON.parse(sqlErrText);
    expect(sqlErrJson.message).toMatch(/no such table: definitely_missing_table_xyz/i);
    expect(sqlErrJson.has_name).toBe(true);
    expect(sqlErrJson.has_stack).toBe(true);
    expect(sqlErrJson.has_raw).toBe(true);

    const cfErrResp = await mf.dispatchFetch("https://example.com/cf-error-meta");
    const cfErrText = await cfErrResp.text();
    expect(cfErrResp.status, cfErrText).toBe(200);
    expect(JSON.parse(cfErrText)).toEqual({
      message: "shard overloaded",
      name: "DurableObjectError",
      has_stack: true,
      retryable: true,
      overloaded: true,
      cause: "hot partition",
      has_raw: true,
      rt_retryable: true,
      rt_overloaded: true,
      rt_name: "DurableObjectError",
      rt_has_stack: true,
    });
  });
});
