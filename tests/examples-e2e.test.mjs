import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const CF_BIN = path.join(ROOT, "node_modules", ".bin", "cf");

const STREAMING_DIR = path.join(ROOT, "examples", "cf-streaming-sse");
const WS_CHAT_DIR = path.join(ROOT, "examples", "cf-ws-chat");
const SERVICE_RPC_DIR = path.join(ROOT, "examples", "cf-service-rpc");

const TARGETS = ["js", "wasm-gc"];

function cfEnv(target) {
  const home = process.env.HOME || "";
  const extra = [
    path.join(home, ".moon", "bin"),
    path.join(ROOT, "node_modules", ".bin"),
    "/opt/homebrew/bin",
    process.env.PATH || "",
  ];
  return {
    ...process.env,
    PATH: extra.filter(Boolean).join(path.delimiter),
    MOONFLARE_TARGET: target,
  };
}

function runCf(args, target, cwd) {
  const res = spawnSync(CF_BIN, args, {
    cwd,
    env: cfEnv(target),
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
  });
  if (res.status !== 0) {
    throw new Error(
      `cf ${args.join(" ")} (target=${target}, cwd=${cwd}) failed (exit ${res.status}):\n${res.stdout}\n${res.stderr}`,
    );
  }
  return `${res.stdout}\n${res.stderr}`;
}

function loadBuildOutputModules(exampleDir) {
  const bundleDir = path.join(
    exampleDir,
    ".cloudflare",
    "output",
    "v1",
    "workers",
    "default",
    "bundle",
  );
  const entryPath = path.join(bundleDir, "index.js");
  expect(fs.existsSync(entryPath)).toBe(true);

  const manifestModules = {
    "index.js": {
      type: "esm",
      contents: fs.readFileSync(entryPath, "utf8"),
    },
  };
  const assetsDir = path.join(bundleDir, "assets");
  const wasmFiles = fs.existsSync(assetsDir)
    ? fs.readdirSync(assetsDir).filter((f) => f.endsWith(".wasm"))
    : [];
  for (const f of wasmFiles) {
    manifestModules[`assets/${f}`] = {
      type: "wasm",
      contents: new Uint8Array(fs.readFileSync(path.join(assetsDir, f))),
    };
  }
  return { manifestModules, wasmFiles };
}

function setupExampleNodeModules(exampleDir) {
  const nm = path.join(exampleDir, "node_modules");
  let created = false;
  beforeAll(() => {
    if (!fs.existsSync(nm)) {
      fs.symlinkSync(path.join(ROOT, "node_modules"), nm, "dir");
      created = true;
    }
  });
  afterAll(() => {
    if (created) {
      fs.rmSync(nm, { recursive: true, force: true });
    }
    fs.rmSync(path.join(exampleDir, ".cloudflare"), {
      recursive: true,
      force: true,
    });
  });
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function waitForWsEvent(ws, eventName, timeoutMs = 5_000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      reject(new Error(`Timed out waiting for WebSocket "${eventName}" event`));
    }, timeoutMs);
    const handler = (ev) => {
      clearTimeout(timer);
      ws.removeEventListener(eventName, handler);
      resolve(ev);
    };
    ws.addEventListener(eventName, handler);
  });
}

async function pollUntil(fn, { timeoutMs = 5_000, intervalMs = 50 } = {}) {
  const deadline = Date.now() + timeoutMs;
  let last;
  while (Date.now() < deadline) {
    last = await fn();
    if (last.done) return last.value;
    await sleep(intervalMs);
  }
  throw new Error(`pollUntil timed out (last=${JSON.stringify(last?.value)})`);
}

describe("examples/cf-streaming-sse E2E (Miniflare 5)", () => {
  setupExampleNodeModules(STREAMING_DIR);

  for (const target of TARGETS) {
    it(
      `builds & runs SSE, slow cancel, echo-stream, forms, cookies, and req.cf on ${target}`,
      async () => {
        runCf(["build"], target, STREAMING_DIR);
        const { manifestModules, wasmFiles } = loadBuildOutputModules(STREAMING_DIR);
        if (target === "wasm-gc") {
          expect(wasmFiles.length).toBeGreaterThan(0);
        }

        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: `cf-streaming-sse-${target}`,
                compatibilityDate: "2026-03-01",
                compatibilityFlags:
                  target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
                manifest: {
                  mainModule: "index.js",
                  modules: manifestModules,
                },
              },
            },
          ],
        });

        try {
          // 1. SSE 3-event slow reader
          const sseResp = await mf.dispatchFetch("https://example.com/sse?count=3");
          expect(sseResp.status).toBe(200);
          expect(sseResp.headers.get("content-type")).toContain("text/event-stream");
          const reader = sseResp.body.getReader();
          const decoder = new TextDecoder();
          let sseText = "";
          for (;;) {
            const { done, value } = await reader.read();
            if (done) break;
            sseText += decoder.decode(value, { stream: true });
            await sleep(15);
          }
          sseText += decoder.decode();
          expect(sseText).toContain('event: tick\nid: 1\ndata: {"n":1}\n\n');
          expect(sseText).toContain('event: tick\nid: 2\ndata: {"n":2}\n\n');
          expect(sseText).toContain('event: tick\nid: 3\ndata: {"n":3}\n\n');

          // 2. Slow reader + early client reader.cancel() on /sse?count=20
          //    followed immediately by a healthy request.
          const longSseResp = await mf.dispatchFetch("https://example.com/sse?count=20");
          expect(longSseResp.status).toBe(200);
          const longReader = longSseResp.body.getReader();
          const firstChunk = await longReader.read();
          expect(firstChunk.done).toBe(false);
          await sleep(25);
          await longReader.cancel("client cancelled early");

          // Verify isolate/runtime remains healthy after early cancellation.
          const afterCancel = await mf.dispatchFetch("https://example.com/sse?count=2");
          expect(afterCancel.status).toBe(200);
          const afterText = await afterCancel.text();
          expect(afterText).toContain('event: tick\nid: 1\ndata: {"n":1}\n\n');
          expect(afterText).toContain('event: tick\nid: 2\ndata: {"n":2}\n\n');

          // 3. POST /echo-stream
          const payload = "stream-chunk-alpha|stream-chunk-beta|moonflare";
          const echoResp = await mf.dispatchFetch("https://example.com/echo-stream", {
            method: "POST",
            headers: { "content-type": "application/octet-stream" },
            body: payload,
          });
          expect(echoResp.status).toBe(200);
          expect(await echoResp.text()).toBe(payload);

          // 4. GET /chunks (manual create_stream_pair)
          const chunksResp = await mf.dispatchFetch("https://example.com/chunks");
          expect(chunksResp.status).toBe(200);
          expect(await chunksResp.text()).toBe("chunk-1\nchunk-2\nchunk-3\n");

          // 5. POST /form — application/x-www-form-urlencoded
          const urlFormResp = await mf.dispatchFetch("https://example.com/form", {
            method: "POST",
            headers: { "content-type": "application/x-www-form-urlencoded" },
            body: "name=moonflare&target=" + encodeURIComponent(target),
          });
          expect(urlFormResp.status).toBe(200);
          expect(await urlFormResp.json()).toEqual({
            fields: [
              { name: "name", value: "moonflare" },
              { name: "target", value: target },
            ],
            files: [],
          });

          // 6. POST /form — multipart/form-data (text field + uploaded file)
          const fd = new FormData();
          fd.append("author", "jeremy");
          fd.append(
            "upload",
            new File(["hello-multipart-bytes"], "hello.txt", {
              type: "text/plain",
            }),
          );
          const mpReq = new Request("https://example.com/form", {
            method: "POST",
            body: fd,
          });
          const mpResp = await mf.dispatchFetch("https://example.com/form", {
            method: "POST",
            headers: { "content-type": mpReq.headers.get("content-type") },
            body: new Uint8Array(await mpReq.arrayBuffer()),
          });
          expect(mpResp.status).toBe(200);
          const mpJson = await mpResp.json();
          expect(mpJson.fields).toEqual([{ name: "author", value: "jeremy" }]);
          expect(mpJson.files.length).toBe(1);
          expect(mpJson.files[0].name).toBe("upload");
          expect(mpJson.files[0].filename).toBe("hello.txt");
          expect(mpJson.files[0].content_type).toContain("text/plain");
          expect(mpJson.files[0].size).toBe(21);

          // 7. GET /cookies — reads Cookie header via parse_cookies & sets two Set-Cookie headers
          const cookieResp = await mf.dispatchFetch("https://example.com/cookies", {
            headers: { cookie: "session=old-token; theme=light" },
          });
          expect(cookieResp.status).toBe(200);
          expect(await cookieResp.json()).toEqual({
            session: "old-token",
            theme: "light",
          });
          const setCookies = cookieResp.headers.getSetCookie();
          expect(setCookies.length).toBe(2);
          expect(setCookies).toEqual(
            expect.arrayContaining([
              expect.stringContaining("session=abc123"),
              expect.stringContaining("theme=dark"),
            ]),
          );
          expect(setCookies.find((c) => c.startsWith("session="))).toContain("HttpOnly");
          expect(setCookies.find((c) => c.startsWith("theme="))).toContain("Path=/");

          // 8. GET /cf — returns request.cf JSON
          const cfResp = await mf.dispatchFetch("https://example.com/cf");
          expect(cfResp.status).toBe(200);
          const cfJson = await cfResp.json();
          expect(cfJson).toBeTruthy();
          expect(typeof cfJson).toBe("object");
        } finally {
          await mf.dispose();
        }
      },
      60_000,
    );
  }
});

describe("examples/cf-ws-chat E2E (Miniflare 5 + DO WebSocket Hibernation)", () => {
  setupExampleNodeModules(WS_CHAT_DIR);

  for (const target of TARGETS) {
    it(
      `builds & runs two hibernating WebSockets, broadcast, typed RPC count, and clean close on ${target}`,
      async () => {
        runCf(["build"], target, WS_CHAT_DIR);
        const { manifestModules, wasmFiles } = loadBuildOutputModules(WS_CHAT_DIR);
        if (target === "wasm-gc") {
          expect(wasmFiles.length).toBeGreaterThan(0);
        }

        const workerName = `cf-ws-chat-${target}`;
        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: workerName,
                compatibilityDate: "2026-03-01",
                compatibilityFlags:
                  target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
                env: {
                  ROOMS: {
                    type: "durable-object",
                    worker: workerName,
                    exportName: "ChatRoom",
                  },
                },
                exports: {
                  ChatRoom: {
                    type: "durable-object",
                    storage: "sqlite",
                  },
                },
                manifest: {
                  mainModule: "index.js",
                  modules: manifestModules,
                },
              },
            },
          ],
        });

        try {
          // 1. Connect two real WebSockets to /room/lobby
          const r1 = await mf.dispatchFetch(
            "https://example.com/room/lobby?user=alice",
            { headers: { Upgrade: "websocket" } },
          );
          expect(r1.status).toBe(101);
          const ws1 = r1.webSocket;
          expect(ws1).toBeTruthy();
          ws1.accept();

          const r2 = await mf.dispatchFetch(
            "https://example.com/room/lobby?user=bob",
            { headers: { Upgrade: "websocket" } },
          );
          expect(r2.status).toBe(101);
          const ws2 = r2.webSocket;
          expect(ws2).toBeTruthy();
          ws2.accept();

          // 2. Send a message from client 1 -> verify broadcast received by client 2
          const msgOnClient2 = waitForWsEvent(ws2, "message", 5_000);
          const msgOnClient1 = waitForWsEvent(ws1, "message", 5_000);
          ws1.send("hello-from-alice");
          const ev2 = await msgOnClient2;
          const ev1 = await msgOnClient1;
          expect(ev2.data).toBe("hello-from-alice");
          expect(ev1.data).toBe("hello-from-alice");

          // 3. Verify connection count via HTTP typed DO RPC (/room/lobby/stats)
          //    and direct Workers RPC stub.
          const stats2 = await mf.dispatchFetch("https://example.com/room/lobby/stats");
          expect(stats2.status).toBe(200);
          expect(await stats2.json()).toEqual({ room: "lobby", connections: 2 });

          const ns = await mf.getDurableObjectNamespace("ROOMS");
          const directStub = ns.get(ns.idFromName("lobby"));
          expect(await directStub.get_connection_count()).toBe(2);

          // 4. Close client 1 cleanly and assert close handshake completes promptly
          const closeStarted = Date.now();
          const closed1 = waitForWsEvent(ws1, "close", 4_000);
          ws1.close(1000, "alice leaving");
          await closed1;
          expect(Date.now() - closeStarted).toBeLessThan(4_000);

          // 5. Connection count drops to 1
          const countAfterClose = await pollUntil(async () => {
            const c = await directStub.get_connection_count();
            return { done: c === 1, value: c };
          });
          expect(countAfterClose).toBe(1);

          const stats1 = await mf.dispatchFetch("https://example.com/room/lobby/stats");
          expect(stats1.status).toBe(200);
          expect(await stats1.json()).toEqual({ room: "lobby", connections: 1 });

          // 6. Clean up client 2
          const closed2 = waitForWsEvent(ws2, "close", 4_000);
          ws2.close(1000, "bob leaving");
          await closed2;
        } finally {
          await mf.dispose();
        }
      },
      60_000,
    );
  }
});

describe("examples/cf-service-rpc E2E (Miniflare 5 + WorkerEntrypoint RPC + .mbt?wasm)", () => {
  setupExampleNodeModules(SERVICE_RPC_DIR);

  for (const target of TARGETS) {
    it(
      `builds & runs MathService WorkerEntrypoint RPC and standalone compute.mbt?wasm fib(20) on ${target}`,
      async () => {
        runCf(["build"], target, SERVICE_RPC_DIR);
        const { manifestModules, wasmFiles } = loadBuildOutputModules(SERVICE_RPC_DIR);
        // Even on the `js` target, `./compute/compute.mbt?wasm` emits a standalone `.wasm` asset.
        expect(wasmFiles.length).toBeGreaterThan(0);
        if (target === "wasm-gc") {
          expect(wasmFiles.length).toBeGreaterThanOrEqual(2);
        }

        const workerName = `cf-service-rpc-${target}`;
        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: workerName,
                compatibilityDate: "2026-03-01",
                compatibilityFlags: ["wasm_esm_integration_builtins"],
                env: {
                  MATH: {
                    type: "worker",
                    worker: workerName,
                    exportName: "MathService",
                  },
                },
                exports: {
                  MathService: {
                    type: "worker",
                  },
                },
                manifest: {
                  mainModule: "index.js",
                  modules: manifestModules,
                },
              },
            },
          ],
        });

        try {
          // 1. WorkerEntrypoint RPC: add(19, 23) -> 42
          const addResp = await mf.dispatchFetch("https://example.com/add?a=19&b=23");
          expect(addResp.status).toBe(200);
          expect(await addResp.json()).toEqual({ a: 19, b: 23, sum: 42 });

          // 2. WorkerEntrypoint RPC: typed struct compute(CalcInput) -> CalcResult
          const mulResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "mul", a: 6, b: 7 }),
          });
          expect(mulResp.status).toBe(200);
          expect(await mulResp.json()).toEqual({
            op: "mul",
            value: 42,
            label: "6 mul 7 = 42",
          });

          const subResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "sub", a: 100, b: 58 }),
          });
          expect(subResp.status).toBe(200);
          expect(await subResp.json()).toEqual({
            op: "sub",
            value: 42,
            label: "100 sub 58 = 42",
          });

          // 3. Standalone `.mbt?wasm` compute import: fib(20) === 6765
          const fibResp = await mf.dispatchFetch("https://example.com/fib?n=20");
          expect(fibResp.status).toBe(200);
          expect(await fibResp.json()).toEqual({
            n: 20,
            result: 6765,
            source: "wasm-compute",
          });
        } finally {
          await mf.dispose();
        }
      },
      60_000,
    );
  }
});
