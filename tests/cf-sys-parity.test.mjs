import { afterAll, beforeAll, describe, expect, it } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createWorker } from "../runtime-js/shim.mjs";
import { createNativeJsWorker } from "../runtime-js/native-js-worker.mjs";
import { createWasmEngine } from "../runtime-js/wasm-host.mjs";
import { createCfSysImports } from "../runtime-js/cf-sys-bridge.generated.mjs";
import { executeHostOp } from "../runtime-js/cf-dispatch.mjs";
import { allocHandle, releaseHandle } from "../runtime-js/ops/handles.mjs";
import { compileMoonbitPackage } from "../vite-plugin/shared.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");

function parseMeta(res) {
  return JSON.parse(res.meta);
}

// ---------------------------------------------------------------------------
// 1. Direct runtime-js unit tests (shim.mjs queue, ops/core.mjs env.var, ops/sockets.mjs)
// ---------------------------------------------------------------------------

describe("runtime-js parity fixes (shim queue, env.var, sockets.read)", () => {
  it("shim.mjs worker.queue packs binary bodies without corrupting JSON and executes ack/retry sequentially", async () => {
    const events = [];
    const backing = new Uint8Array([0xaa, 0x10, 0x20, 0x30, 0xbb]).buffer;
    const makeMsg = (id, body, attempts) => ({
      id,
      timestamp: new Date(1700000000000),
      attempts,
      body,
      ack() {
        events.push(["ack", id]);
      },
      retry(opts) {
        events.push(["retry", id, opts || null]);
      },
    });
    const batch = {
      queue: "parity-q",
      messages: [
        makeMsg("m-u8", new Uint8Array([0, 1, 255]), 1),
        makeMsg("m-ab", new Uint8Array([0xde, 0xad]).buffer, 2),
        makeMsg("m-view", new DataView(backing, 1, 3), 1),
        makeMsg("m-empty", new Uint8Array(0), 1),
        makeMsg("m-json", { ok: true }, 3),
      ],
      ackAll() {
        events.push(["ackAll"]);
      },
      retryAll() {
        events.push(["retryAll"]);
      },
    };

    let seenMeta = null;
    let seenBody = null;
    const engine = {
      async dispatch(kind, metaStr, body) {
        expect(kind).toBe(2);
        seenMeta = JSON.parse(metaStr);
        seenBody = body;
        return {
          meta: JSON.stringify({
            ackAll: true,
            retryAll: true,
            acks: ["m-u8"],
            retries: [{ id: "m-json", delaySeconds: 15 }],
          }),
          body: new Uint8Array(0),
        };
      },
    };

    const worker = createWorker({ engine });
    await worker.queue(batch, {}, {});

    expect(seenMeta.queue).toBe("parity-q");
    expect(seenMeta.messages).toEqual([
      { id: "m-u8", timestamp: 1700000000000, attempts: 1, body: null, bodyOffset: 0, bodyLength: 3 },
      { id: "m-ab", timestamp: 1700000000000, attempts: 2, body: null, bodyOffset: 3, bodyLength: 2 },
      { id: "m-view", timestamp: 1700000000000, attempts: 1, body: null, bodyOffset: 5, bodyLength: 3 },
      { id: "m-empty", timestamp: 1700000000000, attempts: 1, body: null, bodyOffset: 8, bodyLength: 0 },
      { id: "m-json", timestamp: 1700000000000, attempts: 3, body: { ok: true } },
    ]);
    expect(Array.from(seenBody)).toEqual([0, 1, 255, 0xde, 0xad, 0x10, 0x20, 0x30]);
    expect(events).toEqual([
      ["ackAll"],
      ["retryAll"],
      ["ack", "m-u8"],
      ["retry", "m-json", { delaySeconds: 15 }],
    ]);
  });

  it("ops/core.mjs env.var stringifies primitives (string/number/boolean) and returns null for objects/functions/null/undefined", async () => {
    const context = {
      env: {
        STR: "hello",
        PORT: 8080,
        ZERO: 0,
        DEBUG: true,
        OFF: false,
        KV_BINDING: { async get() { return null; } },
        FN_BINDING: () => "x",
        NULL_VAL: null,
        UNDEF_VAL: undefined,
      },
    };
    const read = async (name) =>
      parseMeta(
        await executeHostOp("env.var", JSON.stringify({ name }), new Uint8Array(0), context),
      );

    expect(await read("STR")).toEqual({ value: "hello" });
    expect(await read("PORT")).toEqual({ value: "8080" });
    expect(await read("ZERO")).toEqual({ value: "0" });
    expect(await read("DEBUG")).toEqual({ value: "true" });
    expect(await read("OFF")).toEqual({ value: "false" });
    expect(await read("KV_BINDING")).toEqual({ value: null });
    expect(await read("FN_BINDING")).toEqual({ value: null });
    expect(await read("NULL_VAL")).toEqual({ value: null });
    expect(await read("UNDEF_VAL")).toEqual({ value: null });
    expect(await read("MISSING")).toEqual({ value: null });
  });

  it("ops/sockets.mjs sockets.read preserves sliced Uint8Array, DataView, Int16Array, and ArrayBuffer", async () => {
    const backing = new Uint8Array([99, 10, 20, 30, 40, 88]).buffer;
    const i16Backing = new Uint8Array([0, 0, 1, 2, 3, 4, 0, 0]).buffer;
    const chunks = [
      new Uint8Array(backing, 1, 3),
      new DataView(backing, 2, 3),
      new Int16Array(i16Backing, 2, 2),
      new Uint8Array([0xfe, 0xff]).buffer,
    ];
    let idx = 0;
    const socketEntry = {
      socket: {
        readable: {
          getReader() {
            return {
              async read() {
                if (idx >= chunks.length) return { done: true, value: undefined };
                return { done: false, value: chunks[idx++] };
              },
              releaseLock() {},
            };
          },
        },
        writable: {},
        close: async () => {},
      },
      reader: null,
      writer: null,
    };
    const handle = allocHandle(socketEntry, { kind: "tcp-socket" });
    try {
      const readChunk = () =>
        executeHostOp("sockets.read", JSON.stringify({ handle }), new Uint8Array(0), {});
      const r1 = await readChunk();
      expect(parseMeta(r1)).toEqual({ found: true });
      expect(Array.from(r1.body)).toEqual([10, 20, 30]);

      const r2 = await readChunk();
      expect(parseMeta(r2)).toEqual({ found: true });
      expect(Array.from(r2.body)).toEqual([20, 30, 40]);

      const r3 = await readChunk();
      expect(parseMeta(r3)).toEqual({ found: true });
      expect(Array.from(r3.body)).toEqual([1, 2, 3, 4]);

      const r4 = await readChunk();
      expect(parseMeta(r4)).toEqual({ found: true });
      expect(Array.from(r4.body)).toEqual([0xfe, 0xff]);

      const eof = await readChunk();
      expect(parseMeta(eof)).toEqual({ found: false });
      expect(eof.body.byteLength).toBe(0);
    } finally {
      releaseHandle(handle);
    }
  });
});

// ---------------------------------------------------------------------------
// 2. End-to-end compiled MoonBit JS vs WasmGC parity across all 5 areas
// ---------------------------------------------------------------------------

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
        let h = @cf.Headers::new(init=pairs)
        let r = @cf.Response::new(
          body=@cf.js_from_string("body"),
          init=@cf.ResponseInit::new(status=201.0, headers=pairs),
        )
        let rj = @cf.Response::from_json(
          { "ok": true },
          init=@cf.ResponseInit::new(headers=[("set-cookie", "j1=1"), ("set-cookie", "j2=2")]),
        )
        let rq = @cf.Request::new(
          "https://example.com/test",
          init=@cf.RequestInit::new(method_="POST", headers=pairs),
        )
        let img = @cf.ImageTransformationResponseOptions::new(headers=pairs).to_js_value()
        let k2 = @cf.K2Record::new(content=b"\\x01\\x02", headers=pairs).to_js_value()
        let aws = @cf.AwsCredentialBindingRequest::new(
          method_="GET",
          protocol="https:",
          hostname="s3.us-east-1.amazonaws.com",
          path="/bucket/key",
          headers=pairs,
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
      "/d1-blob" => {
        let db = @cf.D1Database::from_env(env, "DB")
        let _ = db
          .prepare("INSERT INTO t VALUES (?, ?, ?, ?, ?, ?, ?)")
          .bind_typed([
            @cf.D1BindValue::Null,
            @cf.D1BindValue::Int(42),
            @cf.D1BindValue::Int64(1700000000000L),
            @cf.D1BindValue::Double(3.25),
            @cf.D1BindValue::Text("hello"),
            @cf.D1BindValue::Blob(b"\\x00\\x01\\x7f\\x80\\xff"),
            @cf.D1BindValue::Bool(true),
          ])
          .run()
        let _ = db
          .prepare("INSERT INTO raw VALUES (?, ?)")
          .bind_js([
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
        let r3 = q.send_js(
          @cf.js_from_bytes(b"\\x10\\x20"),
          options=@cf.QueueSendOptions::new(content_type=@cf.QueueContentType::V8),
        )
        @http.Response::json({ "r1": r1, "r2": r2, "r3": r3 })
      }
      "/r2-list-raw" => {
        let r2 = @cf.R2Bucket::from_env(env, "BUCKET")
        let listed = r2.list_raw(options=@cf.R2ListOptions::new(prefix="bin"))
        let objs = @cf.js_object_get(listed, "objects")
        let first = @cf.js_object_get(objs, "0")
        let key = @cf.js_as_string(@cf.js_object_get(first, "key"))
        let checksums = @cf.js_object_get(first, "checksums")
        let md5_hex = bytes_to_hex(
          @cf.js_as_bytes(@cf.js_object_get(checksums, "md5")),
        )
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
          ai.run_raw("json", inputs={ "q": "hi" }, options={ "tag": "t" }),
        )
        let rejected : Ref[Bool] = { val: false }
        let _ = try {
          let _ = ai.run_bytes("json", inputs={ "q": "hi" })
          b""
        } catch {
          @cf.CfError::CfError(_) => {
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
    items.push({
      "id": m.id,
      "body": m.body,
      "body_bytes": bytes_hex,
    })
  }
  recorder.put_text(
    "queue",
    ({ "queue": batch.queue_name, "messages": Json::array(items) } : Json).stringify(),
  )
  batch.ack_all()
  batch.retry_all()
  batch.ack("m-u8")
  batch.retry("m-json", delay_seconds=30)
}

///|
pub async fn tail(
  events : Array[@bindings.TailEvent],
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> Unit raise Error {
  let recorder = @cf.KVNamespace::from_env(env, "RECORDER")
  let ts : Array[Json] = []
  for ev in events {
    ts.push(ToJson::to_json(ev.event_timestamp.to_double()))
  }
  recorder.put_text("tail", Json::array(ts).stringify())
}
`;

describe("Compiled MoonBit JS vs WasmGC parity across all 5 areas", () => {
  let workDir = null;
  let workers = {};

  beforeAll(async () => {
    workDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-parity-"));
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

    // Compile JS target
    const jsBuild = compileMoonbitPackage({ pkgDir: appDir, target: "js" });
    const jsMod = await import(`${pathToFileURL(jsBuild.artifact).href}?t=${Date.now()}`);
    workers.js = createNativeJsWorker(jsMod.mf_init);

    // Compile WasmGC target
    const wasmBuild = compileMoonbitPackage({ pkgDir: appDir, target: "wasm-gc" });
    const wasmBytes = fs.readFileSync(wasmBuild.artifact);
    const wasmModule = await WebAssembly.compile(wasmBytes, {
      builtins: ["js-string"],
      importedStringConstants: "wasm:js/string-constants",
    });
    const engine = createWasmEngine(wasmModule, { cfSysFactory: createCfSysImports });
    workers["wasm-gc"] = createWorker({ engine });
  }, 120_000);

  afterAll(() => {
    if (workDir) {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  for (const target of ["js", "wasm-gc"]) {
    it(`Area 1 (HeadersInit): preserves duplicate Set-Cookie and repeated headers identically on ${target}`, async () => {
      const resp = await workers[target].fetch(new Request("https://example.com/headers"), {}, {});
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
        k2_headers: expectedPairs,
        aws_headers: expectedPairs,
      });
    });

    it(`Area 2 (D1 BLOB): bind_typed and bind_js pass native Uint8Array BLOBs identically on ${target}`, async () => {
      const boundCalls = [];
      const mockDb = {
        prepare(sql) {
          const stmt = {
            bind(...vals) {
              boundCalls.push({ sql, vals });
              return stmt;
            },
            async run() {
              return { success: true, results: [], meta: {} };
            },
          };
          return stmt;
        },
      };
      const resp = await workers[target].fetch(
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
      expect(typed[6]).toBe(true);

      const raw = boundCalls[1].vals;
      expect(raw[0]).toBeInstanceOf(Uint8Array);
      expect(Array.from(raw[0])).toEqual([0xde, 0xad, 0xbe, 0xef]);
      expect(raw[1]).toBe("ok");
    });

    it(`Area 3 (Queues): send_bytes/send_js and on_queue binary + sequential ack/retry match identically on ${target}`, async () => {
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
      const sendResp = await workers[target].fetch(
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

      // Consumer binary body + sequential ack/retry test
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
      await workers[target].queue(batch, { RECORDER: recorderKv }, {});
      expect(JSON.parse(recorded.get("queue"))).toEqual({
        queue: "jobs",
        messages: [
          { id: "m-u8", body: null, body_bytes: "0001ff" },
          { id: "m-ab", body: null, body_bytes: "dead" },
          { id: "m-view", body: null, body_bytes: "102030" },
          { id: "m-empty", body: null, body_bytes: "" },
          { id: "m-json", body: { hello: "world" }, body_bytes: null },
        ],
      });
      expect(events).toEqual([
        ["ackAll"],
        ["retryAll"],
        ["ack", "m-u8"],
        ["retry", "m-json", { delaySeconds: 30 }],
      ]);
    });

    it(`Area 4 (R2 list_raw & Ai run_raw/run_bytes): preserves binary buffers and streams identically on ${target}`, async () => {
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
          };
        },
      };
      const r2Resp = await workers[target].fetch(
        new Request("https://example.com/r2-list-raw"),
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
      const aiResp = await workers[target].fetch(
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

    it(`Area 5 (Env::var_opt & on_tail): matches identically on ${target}`, async () => {
      const envResp = await workers[target].fetch(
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
      await workers[target].tail(
        [
          { eventTimestamp: 1700000000000 },
          { event_timestamp: 1700000000001 },
          { timestamp: 1700000000002 },
          { eventTimestamp: null, event_timestamp: null, timestamp: "1700000000003.75" },
          { eventTimestamp: "1.7e12" },
          { event_timestamp: "1.7E+12" },
          { timestamp: "not-a-timestamp" },
        ],
        { RECORDER: recorderKv },
        {},
      );
      expect(JSON.parse(recorded.get("tail"))).toEqual([
        1700000000000,
        1700000000001,
        1700000000002,
        1700000000003,
        1700000000000,
        1700000000000,
        0,
      ]);
    });
  }
});
