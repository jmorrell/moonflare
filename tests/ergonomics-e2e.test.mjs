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
  ctx : @bindings.DurableObjectContext
  env : @runtime.Env
}

///|
pub impl @bindings.DurableObject for ErgoDo with init(ctx, env) {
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
pub impl @bindings.DurableObject for ErgoDo with fetch(self, req) {
  match req.url.pathname {
    "/sql-test" => {
      let sql = self.ctx.storage.sql
      let _ = sql.exec("DELETE FROM items")

      let injection = "'; DROP TABLE items; --"
      let none_note : String? = None
      let blob_bytes = b"\x00\x01\xde\xad\xff"

      let q1 = @bindings.SqlQuery::new()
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
      let q_inj = @bindings.SqlQuery::new()
      q_inj <+ "SELECT id, name, note, raw FROM items WHERE name = \{injection}"
      let inj_raw = sql.exec_query_raw(q_inj)
      let inj_matched = inj_raw.rows.length() == 1 &&
        inj_raw.rows[0] == [
          @bindings.SqlValue::Int(1L),
          @bindings.SqlValue::Text(injection),
          @bindings.SqlValue::Null,
          @bindings.SqlValue::Blob(blob_bytes),
        ]

      // Non-empty write_in
      let q_in = @bindings.SqlQuery::new()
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
      let q_empty_in = @bindings.SqlQuery::new()
      q_empty_in <+ "SELECT id FROM items WHERE id IN (\{q => q.write_in(empty)}) ORDER BY id"
      let empty_in_count = sql.exec_query(q_empty_in).rows.length()

      let q_empty_not_in = @bindings.SqlQuery::new()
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
      let (client, server) = @bindings.WebSocketPair::new()
      self.ctx.accept_websocket(server)
      @bindings.websocket_upgrade_response(client)
    }
    _ => @http.Response::not_found()
  }
}

///|
pub impl @bindings.DurableObject for ErgoDo with web_socket_message(
  _self,
  ws,
  message,
) {
  match message {
    @bindings.WebSocketMessage::Text(text) => ws.send_text("do-echo:" + text)
    @bindings.WebSocketMessage::Binary(bytes) => ws.send_bytes(bytes)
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
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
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
      doc.to_response(headers=[("x-html", "escaped")])
    }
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
      let fd = req.form_data()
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
      let stub = @bindings.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/sql-test", headers={ "x-caller": "worker-map" })
    }
    "/do/sse" => {
      let stub = @bindings.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/sse")
    }
    "/do/ws" => {
      let stub = @bindings.durable_object(env, "ERGO_DO").get_by_name("main")
      stub.fetch("https://do/ws", headers=[("Upgrade", "websocket")])
    }
    _ => @http.Response::not_found()
  }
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

describe("MoonFlare ergonomics E2E (Miniflare 5 / workerd)", () => {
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
        '  "jmorrell/moonflare/bindings",',
        '  "jmorrell/moonflare/cf",',
        '  "jmorrell/moonflare/http",',
        '  "jmorrell/moonflare/runtime",',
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
              ERGO_DO: {
                type: "durable-object",
                worker: workerName,
                exportName: "ErgoDo",
              },
            },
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
});
