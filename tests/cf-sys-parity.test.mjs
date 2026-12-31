import { afterAll, beforeAll, describe, expect, it } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createNativeJsWorker } from "../runtime-js/native-js-worker.mjs";
import { compileMoonbitPackage } from "../vite-plugin/shared.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");

const PARITY_WORKER_MBT = `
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
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match req.url.pathname {
      "/headers" => {
        let pairs : Array[(String, String)] = [
          ("set-cookie", "a=1; Path=/"),
          ("set-cookie", "b=2; HttpOnly"),
          ("x-dup", "one"),
          ("x-dup", "two"),
        ]
        let pairs_js = @cf.headers_init_to_js(pairs)
        let h = @cf.Headers::new(init=pairs_js)
        let r = @cf.Response::new(
          body=@cf.js_from_string("body"),
          init=@cf.ResponseInit::new(status=201.0, headers=pairs_js),
        )
        let rj = @cf.Response::static_json(
          @cf.json_to_js({ "ok": true }),
          maybe_init=@cf.ResponseInit::new(
            headers=@cf.headers_init_to_js([("set-cookie", "j1=1"), ("set-cookie", "j2=2")]),
          ).to_js_value(),
        )
        let rq = @cf.Request::new(
          @cf.js_from_string("https://example.com/test"),
          init=@cf.RequestInit::new(method_="POST", headers=pairs_js),
        )
        let img = @cf.ImageTransformationResponseOptions::new(headers=pairs_js).to_js_value()
        let k2 = @cf.K2Record::new(
          content=@cf.js_from_bytes(b"\\x01\\x02"),
          headers=Map([("x-k2", "one")]),
        ).to_js_value()
        let aws = @cf.AwsCredentialBindingRequest::new(
          method_="GET",
          protocol="https:",
          hostname="s3.us-east-1.amazonaws.com",
          path="/bucket/key",
          headers=Map([("x-aws", "sig")]),
        ).to_js_value()
        @http.Response::json({
          "h_cookies": Json::array(h.get_set_cookie().map(fn(v) { Json::string(v) })),
          "h_dup": h.get("x-dup").unwrap_or(""),
          "resp_cookies": Json::array(r.headers().get_set_cookie().map(fn(v) { Json::string(v) })),
          "json_cookies": Json::array(rj.headers().get_set_cookie().map(fn(v) { Json::string(v) })),
          "req_dup": rq.headers().get("x-dup").unwrap_or(""),
          "img_headers": @cf.js_to_json(@cf.js_object_get(img, "headers")),
          "k2_headers": @cf.js_to_json(@cf.js_object_get(k2, "headers")),
          "aws_headers": @cf.js_to_json(@cf.js_object_get(aws, "headers")),
        })
      }
      "/url-query" => {
        let entries : Array[Json] = []
        for pair in req.url.query_entries() {
          entries.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
        }
        let tags = req.url.query_get_all("tag").map(fn(v) { Json::string(v) })
        @http.Response::json({
          "first_tag": match req.url.query_get("tag") {
            Some(v) => Json::string(v)
            None => Json::null()
          },
          "tags": Json::array(tags),
          "entries": Json::array(entries),
          "raw_href": req.url.raw_url().href(),
        })
      }
      "/cf-props" => {
        let cf = req.cf()
        let incoming = cf.as_incoming()
        let upstream = @bindings.fetch(
          "https://upstream.example/cached",
          cf=@cf.RequestInitCfProperties::new(cache_everything=true, cache_ttl=120.0),
        )
        @http.Response::json({
          "colo": cf.colo.unwrap_or(""),
          "country": cf.country.unwrap_or(""),
          "city": cf.city.unwrap_or(""),
          "incoming_colo": incoming.colo.unwrap_or(""),
          "upstream_cf": upstream.read_json(),
        })
      }
      "/d1-blob" => {
        let db = @cf.D1Database::from_env(env, "DB")
        let _ = db
          .prepare("INSERT INTO t VALUES (?, ?, ?, ?, ?, ?, ?)")
          .bind_typed([
            @cf.SqlValue::Null,
            @cf.SqlValue::from_int(42),
            @cf.SqlValue::Int(1700000000000L),
            @cf.SqlValue::Real(3.25),
            @cf.SqlValue::Text("hello"),
            @cf.SqlValue::Blob(b"\\x00\\x01\\x7f\\x80\\xff"),
            @cf.SqlValue::from_bool(true),
          ])
          .run()
        let _ = db
          .prepare("INSERT INTO raw VALUES (?, ?)")
          .bind([
            @cf.js_from_bytes(b"\\xde\\xad\\xbe\\xef"),
            @cf.js_from_string("ok"),
          ])
          .run()
        @http.Response::json({ "ok": true })
      }
      "/queue-send" => {
        let q = @cf.Queue::from_env(env, "QUEUE")
        let r1 = q.send_bytes(b"\\x00\\x01\\xff")
        let r2 = q.send_bytes(
          b"\\xaa\\xbb",
          options=@cf.QueueSendOptions::new(delay_seconds=10.0),
        )
        let r3 = q.send(
          @cf.js_from_bytes(b"\\x10\\x20"),
          options=@cf.QueueSendOptions::new(content_type=@cf.QueueContentType::V8),
        )
        @http.Response::json({
          "r1": { "metadata": @cf.js_to_json(r1.metadata) },
          "r2": { "metadata": @cf.js_to_json(r2.metadata) },
          "r3": { "metadata": @cf.js_to_json(r3.metadata) },
        })
      }
      "/r2-list" => {
        let r2 = @cf.R2Bucket::from_env(env, "BUCKET")
        let listed = r2.list(options=@cf.R2ListOptions::new(prefix="bin"))
        let first = listed.objects[0]
        let key = first.key()
        let md5_hex = match first.checksums().md5() {
          Some(b) => bytes_to_hex(b)
          None => ""
        }
        @http.Response::json({ "key": key, "md5": md5_hex })
      }
      "/ai-binary" => {
        let ai = @cf.Ai::from_env(env, "AI")
        let u8_hex = bytes_to_hex(ai.run_bytes("u8", inputs={ "p": "a" }))
        let ab_hex = bytes_to_hex(ai.run_bytes("ab"))
        let stream_hex = bytes_to_hex(ai.run_bytes("stream"))
        let resp_hex = bytes_to_hex(
          ai.run_bytes("response", options={ "returnRawResponse": true }),
        )
        let raw_json = @cf.js_to_json(
          ai.run(
            @cf.js_from_string("json"),
            @cf.json_to_js({ "q": "hi" }),
            options=@cf.json_to_js({ "tag": "t" }),
          ),
        )
        let rejected : Ref[Bool] = { val: false }
        let _ = try {
          let _ = ai.run_bytes("json", inputs={ "q": "hi" })
          b""
        } catch {
          @cf.CfError::CfError(_, ..) => {
            rejected.val = true
            b""
          }
        }
        @http.Response::json({
          "u8": u8_hex,
          "ab": ab_hex,
          "stream": stream_hex,
          "response": resp_hex,
          "raw_json": raw_json,
          "json_rejected": rejected.val,
        })
      }
      "/env-var" => {
        let opt_json = fn(v : String?) -> Json {
          match v {
            Some(s) => Json::string(s)
            None => Json::null()
          }
        }
        @http.Response::json({
          "str": opt_json(env.var_opt("STR")),
          "port": opt_json(env.var_opt("PORT")),
          "zero": opt_json(env.var_opt("ZERO")),
          "debug": opt_json(env.var_opt("DEBUG")),
          "off": opt_json(env.var_opt("OFF")),
          "kv": opt_json(env.var_opt("KV_OBJ")),
          "fn": opt_json(env.var_opt("FN_VAL")),
          "null_val": opt_json(env.var_opt("NULL_VAL")),
          "missing": opt_json(env.var_opt("MISSING")),
        })
      }
      "/ergonomics-mocks" => {
        let vec = @cf.Vectorize::from_env(env, "VEC")
        let v_rec = @cf.VectorizeVector::new(id="v1", values=[0.25, 0.75])
        let up = vec.upsert_vectors([v_rec])
        let ins = vec.insert_vectors([v_rec])
        let qm = vec.query_vector(
          [0.25, 0.75],
          options=@cf.VectorizeQueryOptions::new(top_k=3.0),
        )
        let ai = @cf.Ai::from_env(env, "AI")
        let ai_json = ai.run_json("@cf/test/json", inputs={ "q": "hello" })
        let ai_typed : Map[String, String] = ai.run_as(
          "@cf/test/typed",
          inputs={ "q": "typed" },
        )
        let queue = @cf.Queue::from_env(env, "QUEUE")
        let _ = queue.send_text("hello-text")
        let _ = queue.send_json({ "k": "v" })
        let _ = queue.send_batch_values([
          ({ "n": 1 } : Json),
          ({ "n": 2 } : Json),
        ])
        @http.Response::json({
          "upsert_id": up.mutation_id,
          "insert_id": ins.mutation_id,
          "match_id": qm.matches[0].id,
          "match_score": qm.matches[0].score,
          "ai_json": ai_json,
          "ai_typed_answer": ai_typed.get("answer").unwrap_or(""),
        })
      }
      _ => @http.Response::not_found()
  }
}

///|
pub async fn queue(
  batch : @bindings.MessageBatch,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> Unit raise Error {
  let recorder = @cf.KVNamespace::from_env(env, "RECORDER")
  let items : Array[Json] = []
  for m in batch.messages {
    let bytes_hex : Json = match m.body_bytes {
      Some(b) => Json::string(bytes_to_hex(b))
      None => Json::null()
    }
    let structured_kind = match m.body_structured() {
      @bindings.StructuredValue::Bytes(_) => "bytes"
      @bindings.StructuredValue::Object(_) => "object"
      _ => "other"
    }
    items.push({
      "id": m.id,
      "body": m.body,
      "body_bytes": bytes_hex,
      "structured_kind": structured_kind,
    })
  }
  recorder.put_text(
    "queue",
    ({ "queue": batch.queue_name, "messages": Json::array(items) } : Json).stringify(),
  )
  batch.retry("m-json", delay_seconds=30)
  batch.ack("m-u8")
  batch.ack_all()
  batch.retry_all()
}

///|
pub async fn tail(
  events : Array[@bindings.TailEvent],
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> Unit raise Error {
  let recorder = @cf.KVNamespace::from_env(env, "RECORDER")
  let out : Array[Json] = []
  for ev in events {
    let logs : Array[Json] = []
    for log in ev.logs {
      logs.push({
        "level": log.level,
        "timestamp": log.timestamp,
        "message": @cf.js_to_json(log.message),
      })
    }
    let excs : Array[Json] = []
    for ex in ev.exceptions {
      excs.push({
        "name": ex.name,
        "message": ex.message,
        "timestamp": ex.timestamp,
      })
    }
    out.push({
      "script_name": match ev.script_name {
        Some(s) => Json::string(s)
        None => Json::null()
      },
      "outcome": ev.outcome,
      "timestamp": ToJson::to_json(ev.event_timestamp.to_double()),
      "logs": Json::array(logs),
      "exceptions": Json::array(excs),
      "has_raw": !@cf.js_is_nullish(ev.raw),
    })
  }
  recorder.put_text("tail", Json::array(out).stringify())
}

///|
pub async fn email(
  msg : @bindings.EmailMessage,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> Unit raise Error {
  let recorder = @cf.KVNamespace::from_env(env, "RECORDER")
  if msg.header("x-spam") == Some("yes") {
    msg.set_reject("spam blocked")
    recorder.put_text("email-reject", msg.from + ":" + msg.to)
    return
  }
  msg.forward("primary@example.com")
  msg.forward("archive@example.com", headers=[("x-copy", "1")])
  let body = @runtime.decode_utf8_lossy(msg.raw_bytes())
  recorder.put_text("email-body", body)
}
`;

describe("Compiled MoonBit JS cf_sys v2 + bindings E2E", () => {
  let workDir = null;
  let worker = null;

  beforeAll(async () => {
    workDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cf-sys-v2-"));
    const appDir = path.join(workDir, "app");
    fs.mkdirSync(appDir, { recursive: true });
    fs.writeFileSync(
      path.join(workDir, "moon.work"),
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
        'name = "parity_worker"',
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
    fs.writeFileSync(path.join(appDir, "worker.mbt"), PARITY_WORKER_MBT);

    const jsBuild = compileMoonbitPackage({ pkgDir: appDir });
    const jsMod = await import(`${pathToFileURL(jsBuild.artifact).href}?t=${Date.now()}`);
    worker = createNativeJsWorker(jsMod.mf_init);
  }, 120_000);

  afterAll(() => {
    if (workDir) {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("HeadersInit preserves duplicate Set-Cookie and repeated headers", async () => {
    const resp = await worker.fetch(new Request("https://example.com/headers"), {}, {});
    expect(resp.status).toBe(200);
    const data = await resp.json();
    const expectedPairs = [
      ["set-cookie", "a=1; Path=/"],
      ["set-cookie", "b=2; HttpOnly"],
      ["x-dup", "one"],
      ["x-dup", "two"],
    ];
    expect(data).toEqual({
      h_cookies: ["a=1; Path=/", "b=2; HttpOnly"],
      h_dup: "one, two",
      resp_cookies: ["a=1; Path=/", "b=2; HttpOnly"],
      json_cookies: ["j1=1", "j2=2"],
      req_dup: "one, two",
      img_headers: expectedPairs,
      k2_headers: { "x-k2": "one" },
      aws_headers: { "x-aws": "sig" },
    });
  });

  it("native V8 URL preserves duplicate query parameters and exposes raw_url()", async () => {
    const resp = await worker.fetch(
      new Request("https://example.com/url-query?tag=alpha&other=1&tag=beta+two"),
      {},
      {},
    );
    expect(resp.status).toBe(200);
    expect(await resp.json()).toEqual({
      first_tag: "alpha",
      tags: ["alpha", "beta two"],
      entries: [
        ["tag", "alpha"],
        ["other", "1"],
        ["tag", "beta two"],
      ],
      raw_href: "https://example.com/url-query?tag=alpha&other=1&tag=beta+two",
    });
  });

  it("decodes IncomingRequestCfProperties directly and forwards typed RequestInitCfProperties on fetch", async () => {
    const origFetch = globalThis.fetch;
    globalThis.fetch = async (_url, init) => Response.json(init?.cf ?? null);
    try {
      const req = new Request("https://example.com/cf-props");
      Object.defineProperty(req, "cf", {
        value: {
          colo: "SFO",
          country: "US",
          city: "San Francisco",
          httpProtocol: "HTTP/2",
          requestPriority: "weight=256",
          tlsVersion: "TLSv1.3",
          tlsCipher: "AEAD-AES128-GCM-SHA256",
          edgeRequestKeepAliveStatus: 1,
          botManagement: { score: 99, verifiedBot: false, corporateProxy: false, staticResource: false, detectionIds: [], ja3Hash: "abc" },
          clientTrustScore: 99,
          tlsClientAuth: { certPresented: "0" },
        },
      });
      const resp = await worker.fetch(req, {}, {});
      expect(resp.status).toBe(200);
      expect(await resp.json()).toEqual({
        colo: "SFO",
        country: "US",
        city: "San Francisco",
        incoming_colo: "SFO",
        upstream_cf: {
          cacheEverything: true,
          cacheTtl: 120,
        },
      });
    } finally {
      globalThis.fetch = origFetch;
    }
  });

  it("D1 BLOB bind_typed and bind pass native Uint8Array BLOBs", async () => {
    const boundCalls = [];
    const mockDb = {
      prepare(sql) {
        const stmt = {
          bind(...vals) {
            boundCalls.push({ sql, vals });
            return stmt;
          },
          async run() {
            return {
              success: true,
              results: [],
              meta: {
                duration: 0,
                size_after: 0,
                rows_read: 0,
                rows_written: 1,
                last_row_id: 1,
                changed_db: true,
                changes: 1,
              },
            };
          },
        };
        return stmt;
      },
    };
    const resp = await worker.fetch(
      new Request("https://example.com/d1-blob"),
      { DB: mockDb },
      {},
    );
    expect(resp.status).toBe(200);
    expect(boundCalls).toHaveLength(2);
    const typed = boundCalls[0].vals;
    expect(typed[0]).toBeNull();
    expect(typed[1]).toBe(42);
    expect(typed[2]).toBe(1700000000000);
    expect(typed[3]).toBe(3.25);
    expect(typed[4]).toBe("hello");
    expect(typed[5]).toBeInstanceOf(Uint8Array);
    expect(Array.from(typed[5])).toEqual([0, 1, 127, 128, 255]);
    expect(typed[6]).toBe(1);

    const raw = boundCalls[1].vals;
    expect(raw[0]).toBeInstanceOf(Uint8Array);
    expect(Array.from(raw[0])).toEqual([0xde, 0xad, 0xbe, 0xef]);
    expect(raw[1]).toBe("ok");
  });

  it("Queues send_bytes/send and on_queue binary + lossless body_structured + ack/retry work", async () => {
    const sent = [];
    const mockQueue = {
      async send(message, options) {
        sent.push({
          isUint8Array: message instanceof Uint8Array,
          bytes: message instanceof Uint8Array ? Array.from(message) : null,
          options,
        });
        return { metadata: { metrics: { backlogCount: sent.length } } };
      },
    };
    const sendResp = await worker.fetch(
      new Request("https://example.com/queue-send"),
      { QUEUE: mockQueue },
      {},
    );
    expect(sendResp.status).toBe(200);
    expect(sent).toEqual([
      { isUint8Array: true, bytes: [0, 1, 255], options: { contentType: "bytes" } },
      { isUint8Array: true, bytes: [0xaa, 0xbb], options: { contentType: "bytes", delaySeconds: 10 } },
      { isUint8Array: true, bytes: [0x10, 0x20], options: { contentType: "v8" } },
    ]);

    const recorded = new Map();
    const recorderKv = {
      async put(k, v) {
        recorded.set(k, v);
      },
    };
    const events = [];
    const backing = new Uint8Array([0x99, 0x10, 0x20, 0x30, 0x88]).buffer;
    const makeMsg = (id, body) => ({
      id,
      timestamp: new Date(1700000000000),
      attempts: 1,
      body,
      ack() {
        events.push(["ack", id]);
      },
      retry(opts) {
        events.push(["retry", id, opts || null]);
      },
    });
    const batch = {
      queue: "jobs",
      messages: [
        makeMsg("m-u8", new Uint8Array([0, 1, 255])),
        makeMsg("m-ab", new Uint8Array([0xde, 0xad]).buffer),
        makeMsg("m-view", new DataView(backing, 1, 3)),
        makeMsg("m-empty", new Uint8Array(0)),
        makeMsg("m-json", { hello: "world" }),
      ],
      ackAll() {
        events.push(["ackAll"]);
      },
      retryAll() {
        events.push(["retryAll"]);
      },
    };
    await worker.queue(batch, { RECORDER: recorderKv }, {});
    expect(JSON.parse(recorded.get("queue"))).toEqual({
      queue: "jobs",
      messages: [
        { id: "m-u8", body: null, body_bytes: "0001ff", structured_kind: "bytes" },
        { id: "m-ab", body: null, body_bytes: "dead", structured_kind: "bytes" },
        { id: "m-view", body: null, body_bytes: "102030", structured_kind: "bytes" },
        { id: "m-empty", body: null, body_bytes: "", structured_kind: "bytes" },
        { id: "m-json", body: { hello: "world" }, body_bytes: null, structured_kind: "object" },
      ],
    });
    expect(events).toEqual([
      ["retry", "m-json", { delaySeconds: 30 }],
      ["ack", "m-u8"],
      ["ackAll"],
      ["retryAll"],
    ]);
  });

  it("R2 list checksums and Ai run/run_bytes preserve binary buffers and streams", async () => {
    const mockBucket = {
      async list(opts) {
        return {
          objects: [
            {
              key: `${opts.prefix}/payload.bin`,
              checksums: { md5: new Uint8Array([0xde, 0xad, 0xbe, 0xef]).buffer },
            },
          ],
          truncated: false,
          delimitedPrefixes: [],
        };
      },
    };
    const r2Resp = await worker.fetch(
      new Request("https://example.com/r2-list"),
      { BUCKET: mockBucket },
      {},
    );
    expect(r2Resp.status).toBe(200);
    expect(await r2Resp.json()).toEqual({
      key: "bin/payload.bin",
      md5: "deadbeef",
    });

    const mockAi = {
      async run(model, inputs, options) {
        if (model === "u8") return new Uint8Array([0x89, 0x50, 0x4e, 0x47]);
        if (model === "ab") return new Uint8Array([1, 2, 3, 255]).buffer;
        if (model === "stream") {
          return new ReadableStream({
            start(controller) {
              controller.enqueue(new Uint8Array([10, 20]));
              controller.enqueue(new Uint8Array([30, 255]));
              controller.close();
            },
          });
        }
        if (model === "response") {
          return new Response(new Uint8Array([7, 8, 9]), { status: 200 });
        }
        return { model, inputs: inputs ?? null, options: options ?? null };
      },
    };
    const aiResp = await worker.fetch(
      new Request("https://example.com/ai-binary"),
      { AI: mockAi },
      {},
    );
    expect(aiResp.status).toBe(200);
    expect(await aiResp.json()).toEqual({
      u8: "89504e47",
      ab: "010203ff",
      stream: "0a141eff",
      response: "070809",
      raw_json: { model: "json", inputs: { q: "hi" }, options: { tag: "t" } },
      json_rejected: true,
    });
  });

  it("Env::var_opt and on_tail (typed TraceLog / TraceException / raw) work end-to-end", async () => {
    const envResp = await worker.fetch(
      new Request("https://example.com/env-var"),
      {
        STR: "hello",
        PORT: 8080,
        ZERO: 0,
        DEBUG: true,
        OFF: false,
        KV_OBJ: { async get() { return null; } },
        FN_VAL: () => "nope",
        NULL_VAL: null,
      },
      {},
    );
    expect(envResp.status).toBe(200);
    expect(await envResp.json()).toEqual({
      str: "hello",
      port: "8080",
      zero: "0",
      debug: "true",
      off: "false",
      kv: null,
      fn: null,
      null_val: null,
      missing: null,
    });

    const recorded = new Map();
    const recorderKv = {
      async put(k, v) {
        recorded.set(k, v);
      },
    };
    await worker.tail(
      [
        {
          scriptName: "demo-worker",
          outcome: "ok",
          eventTimestamp: 1700000000000,
          logs: [{ timestamp: 1700000000010, level: "log", message: ["hello", 42] }],
          exceptions: [],
        },
        {
          scriptName: "failing-worker",
          outcome: "exception",
          event_timestamp: 1700000000001,
          logs: [],
          exceptions: [{ timestamp: 1700000000020, name: "TypeError", message: "boom" }],
        },
        { timestamp: 1700000000002, outcome: "ok" },
        { eventTimestamp: null, event_timestamp: null, timestamp: "1700000000003.75", outcome: "ok" },
        { eventTimestamp: "1.7e12", outcome: "ok" },
        { event_timestamp: "1.7E+12", outcome: "ok" },
        { timestamp: "not-a-timestamp", outcome: "unknown" },
      ],
      { RECORDER: recorderKv },
      {},
    );
    expect(JSON.parse(recorded.get("tail"))).toEqual([
      {
        script_name: "demo-worker",
        outcome: "ok",
        timestamp: 1700000000000,
        logs: [{ level: "log", timestamp: 1700000000010, message: ["hello", 42] }],
        exceptions: [],
        has_raw: true,
      },
      {
        script_name: "failing-worker",
        outcome: "exception",
        timestamp: 1700000000001,
        logs: [],
        exceptions: [{ name: "TypeError", message: "boom", timestamp: 1700000000020 }],
        has_raw: true,
      },
      { script_name: null, outcome: "ok", timestamp: 1700000000002, logs: [], exceptions: [], has_raw: true },
      { script_name: null, outcome: "ok", timestamp: 1700000000003, logs: [], exceptions: [], has_raw: true },
      { script_name: null, outcome: "ok", timestamp: 1700000000000, logs: [], exceptions: [], has_raw: true },
      { script_name: null, outcome: "ok", timestamp: 1700000000000, logs: [], exceptions: [], has_raw: true },
      { script_name: null, outcome: "unknown", timestamp: 0, logs: [], exceptions: [], has_raw: true },
    ]);
  });

  it("Vectorize, Ai::run_json/run_as, and Queue send_text/send_json/send_batch_values helpers work end-to-end", async () => {
    const vecCalls = [];
    const queueCalls = [];
    const mockVec = {
      async upsert(vectors) {
        vecCalls.push(["upsert", vectors]);
        return { mutationId: "m-up" };
      },
      async insert(vectors) {
        vecCalls.push(["insert", vectors]);
        return { mutationId: "m-in" };
      },
      async query(vector, options) {
        vecCalls.push(["query", vector, options]);
        return { count: 1, matches: [{ id: "v1", score: 0.95 }] };
      },
    };
    const mockAi = {
      async run(model, inputs) {
        if (model === "@cf/test/typed") return { answer: "42" };
        return { model, received: inputs };
      },
    };
    const mockQueue = {
      async send(body, options) {
        queueCalls.push(["send", body, options ?? null]);
        return { metadata: {} };
      },
      async sendBatch(messages, options) {
        queueCalls.push(["sendBatch", Array.from(messages), options ?? null]);
        return { metadata: {} };
      },
    };

    const resp = await worker.fetch(
      new Request("https://example.com/ergonomics-mocks"),
      { VEC: mockVec, AI: mockAi, QUEUE: mockQueue },
      {},
    );
    expect(resp.status).toBe(200);
    expect(await resp.json()).toEqual({
      upsert_id: "m-up",
      insert_id: "m-in",
      match_id: "v1",
      match_score: 0.95,
      ai_json: { model: "@cf/test/json", received: { q: "hello" } },
      ai_typed_answer: "42",
    });
    expect(vecCalls[2]).toEqual(["query", [0.25, 0.75], { topK: 3 }]);
    expect(queueCalls).toEqual([
      ["send", "hello-text", { contentType: "text" }],
      ["send", { k: "v" }, null],
      ["sendBatch", [{ body: { n: 1 } }, { body: { n: 2 } }], null],
    ]);
  });

  it("on_email skips reading message.raw on header reject and supports multiple forward() calls", async () => {
    const recorded = new Map();
    const recorderKv = {
      async put(k, v) {
        recorded.set(k, v);
      },
    };

    // 1. Spam rejected via header never touches message.raw
    let spamRawAccessed = false;
    let spamRawConsumed = false;
    const spamRejected = [];
    const spamForwarded = [];
    const spamMsg = {
      from: "spam@bad.test",
      to: "inbox@example.com",
      headers: new Headers({ "x-spam": "yes", subject: "Free money" }),
      rawSize: 4096,
      get raw() {
        spamRawAccessed = true;
        return new ReadableStream({
          start(c) {
            spamRawConsumed = true;
            c.enqueue(new TextEncoder().encode("spam body"));
            c.close();
          },
        });
      },
      setReject(reason) {
        spamRejected.push(reason);
      },
      async forward(rcpt) {
        spamForwarded.push(rcpt);
      },
    };
    await worker.email(spamMsg, { RECORDER: recorderKv }, {});
    expect(spamRawAccessed).toBe(false);
    expect(spamRawConsumed).toBe(false);
    expect(spamRejected).toEqual(["spam blocked"]);
    expect(spamForwarded).toEqual([]);
    expect(recorded.get("email-reject")).toBe("spam@bad.test:inbox@example.com");

    // 2. Legitimate email forwards to BOTH recipients and lazily reads raw_bytes()
    let okRawAccessed = false;
    const okForwarded = [];
    const okMsg = {
      from: "friend@example.com",
      to: "inbox@example.com",
      headers: new Headers({ subject: "Hello" }),
      rawSize: 16,
      get raw() {
        okRawAccessed = true;
        return new ReadableStream({
          start(c) {
            c.enqueue(new TextEncoder().encode("lazy email body!"));
            c.close();
          },
        });
      },
      setReject() {},
      async forward(rcpt, headers) {
        okForwarded.push({
          rcpt,
          copy: headers ? headers.get("x-copy") : null,
        });
      },
    };
    await worker.email(okMsg, { RECORDER: recorderKv }, {});
    expect(okRawAccessed).toBe(true);
    expect(okForwarded).toEqual([
      { rcpt: "primary@example.com", copy: null },
      { rcpt: "archive@example.com", copy: "1" },
    ]);
    expect(recorded.get("email-body")).toBe("lazy email body!");
  });
});
