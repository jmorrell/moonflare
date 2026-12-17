import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { generateMoonflareTypes } from "../vite-plugin/codegen.mjs";
import { parseEnvBindings } from "../vite-plugin/durable-objects.mjs";
import { parseCallObjectProps, parseWorkerName } from "../vite-plugin/shared.mjs";
import { readWasmModuleInfo } from "../vite-plugin/wasm.mjs";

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

function readExampleWorkerName(exampleDir) {
  const cfgPath = path.join(exampleDir, "cloudflare.config.ts");
  const name = parseWorkerName(fs.readFileSync(cfgPath, "utf8"));
  expect(name).toBeTruthy();
  return name;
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
  const wasmPaths = [];
  for (const f of wasmFiles) {
    const fullPath = path.join(assetsDir, f);
    wasmPaths.push(fullPath);
    manifestModules[`assets/${f}`] = {
      type: "wasm",
      contents: new Uint8Array(fs.readFileSync(fullPath)),
    };
  }
  return { manifestModules, wasmFiles, wasmPaths };
}

/**
 * Symlink root `node_modules` into an example directory for the duration of
 * the suite and clean up ONLY `.cloudflare/output` (never deleting persistent
 * `.cloudflare/state` data).
 */
function setupExampleNodeModules(exampleDir) {
  const nm = path.join(exampleDir, "node_modules");
  const cfDir = path.join(exampleDir, ".cloudflare");
  let created = false;
  let hadCfDir = false;
  beforeAll(() => {
    hadCfDir = fs.existsSync(cfDir);
    if (!fs.existsSync(nm)) {
      fs.symlinkSync(path.join(ROOT, "node_modules"), nm, "dir");
      created = true;
    }
  });
  afterAll(() => {
    if (created) {
      fs.rmSync(nm, { recursive: true, force: true });
    }
    fs.rmSync(path.join(cfDir, "output"), {
      recursive: true,
      force: true,
    });
    if (!hadCfDir) {
      // Non-recursive rmdir only succeeds if `.cloudflare` is still empty,
      // guaranteeing concurrent `.cloudflare/state` creation is never deleted.
      try {
        fs.rmdirSync(cfDir);
      } catch {
        // ignore ENOTEMPTY / ENOENT
      }
    }
  });
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function withStepTimeout(promise, ms, label) {
  let timer;
  return Promise.race([
    promise.finally(() => clearTimeout(timer)),
    new Promise((_, reject) => {
      timer = setTimeout(
        () => reject(new Error(`Timed out after ${ms}ms during: ${label}`)),
        ms,
      );
    }),
  ]);
}

function waitForWsEvent(ws, eventName, timeoutMs = 5_000) {
  return new Promise((resolve, reject) => {
    const cleanup = () => {
      clearTimeout(timer);
      ws.removeEventListener(eventName, onEvent);
      if (eventName !== "error") {
        ws.removeEventListener("error", onError);
      }
    };
    const timer = setTimeout(() => {
      cleanup();
      reject(new Error(`Timed out waiting for WebSocket "${eventName}" event`));
    }, timeoutMs);
    const onEvent = (ev) => {
      cleanup();
      resolve(ev);
    };
    const onError = (ev) => {
      cleanup();
      reject(
        new Error(
          `WebSocket error while waiting for "${eventName}": ${ev?.message ?? "error"}`,
        ),
      );
    };
    ws.addEventListener(eventName, onEvent);
    if (eventName !== "error") {
      ws.addEventListener("error", onError);
    }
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

describe("generated moonflare.generated.mbt drift check", () => {
  for (const name of ["cf-do-rpc", "cf-do-sqlite", "cf-ws-chat", "cf-service-rpc"]) {
    it(`examples/${name}/moonflare.generated.mbt matches generateMoonflareTypes output`, () => {
      const pkgDir = path.join(ROOT, "examples", name);
      const generatedPath = path.join(pkgDir, "moonflare.generated.mbt");
      const committed = fs.readFileSync(generatedPath, "utf8");
      const res = generateMoonflareTypes({
        pkgDir,
        moduleRoot: path.join(ROOT, "examples"),
        moduleName: "jmorrell/moonflare_examples",
        write: false,
      });
      expect(res.content).toBe(committed);
      expect(res.changed).toBe(false);
    });
  }
});

describe("examples/cf-streaming-sse E2E (Miniflare 5)", () => {
  setupExampleNodeModules(STREAMING_DIR);

  for (const target of TARGETS) {
    it(
      `builds & runs SSE order, backpressure/cancel, streaming echo, forms, cookies, and req.cf on ${target}`,
      async () => {
        runCf(["build"], target, STREAMING_DIR);
        const { manifestModules, wasmFiles } = loadBuildOutputModules(STREAMING_DIR);
        if (target === "wasm-gc") {
          expect(wasmFiles.length).toBeGreaterThan(0);
        }

        const workerName = readExampleWorkerName(STREAMING_DIR);
        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: workerName,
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
          // 1. SSE 3-event slow reader with exact ordered output assertion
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
          expect(sseText).toBe(
            'event: tick\nid: 1\ndata: {"n":1}\n\n' +
              'event: tick\nid: 2\ndata: {"n":2}\n\n' +
              'event: tick\nid: 3\ndata: {"n":3}\n\n',
          );

          // Invalid / out-of-range SSE query params return HTTP 400
          const badCount0 = await mf.dispatchFetch("https://example.com/sse?count=0");
          expect(badCount0.status).toBe(400);
          const badCountBig = await mf.dispatchFetch("https://example.com/sse?count=1001");
          expect(badCountBig.status).toBe(400);
          const badCountStr = await mf.dispatchFetch("https://example.com/sse?count=abc");
          expect(badCountStr.status).toBe(400);

          // 2. Real backpressure + early cancellation proof on /sse?count=1000&pad=65536
          //    (65 MB total exceeds Linux's ~6 MB loopback TCP buffers so even fast native JS
          //    genuinely blocks on backpressure). Always cancel `longReader` in `finally` so
          //    `mf.dispose()` can never stall on an open response stream.
          const longSseResp = await withStepTimeout(
            mf.dispatchFetch("https://example.com/sse?count=1000&pad=65536"),
            15_000,
            `GET /sse?count=1000&pad=65536 (${target})`,
          );
          expect(longSseResp.status).toBe(200);
          const longReader = longSseResp.body.getReader();
          let longReaderCancelled = false;
          try {
            const firstChunk = await withStepTimeout(
              longReader.read(),
              15_000,
              `longReader.read() (${target})`,
            );
            expect(firstChunk.done).toBe(false);

            // Pause reading and verify the producer is genuinely paused by backpressure
            // (it must NOT have buffered all 1000 events!).
            await sleep(120);
            const pausedStatusResp = await withStepTimeout(
              mf.dispatchFetch("https://example.com/sse-status"),
              15_000,
              `GET /sse-status paused (${target})`,
            );
            expect(pausedStatusResp.status).toBe(200);
            const pausedStatus = await pausedStatusResp.json();
            expect(pausedStatus.sent).toBeGreaterThan(0);
            expect(pausedStatus.sent).toBeLessThan(1000);
            expect(pausedStatus.aborted).toBe(false);

            // Cancel the reader early and confirm the producer observes cancellation
            // and terminates early.
            longReaderCancelled = true;
            await withStepTimeout(
              longReader.cancel("client cancelled early"),
              15_000,
              `longReader.cancel() (${target})`,
            );
          } finally {
            if (!longReaderCancelled) {
              await longReader.cancel("cleanup").catch(() => {});
            }
          }
          const abortedStatus = await pollUntil(async () => {
            const resp = await mf.dispatchFetch("https://example.com/sse-status");
            const data = await resp.json();
            return { done: data.aborted === true, value: data };
          });
          expect(abortedStatus.aborted).toBe(true);
          expect(abortedStatus.sent).toBeLessThan(1000);

          // Verify isolate/runtime remains healthy after early cancellation.
          const afterCancel = await withStepTimeout(
            mf.dispatchFetch("https://example.com/sse?count=2"),
            15_000,
            `GET /sse?count=2 after cancel (${target})`,
          );
          expect(afterCancel.status).toBe(200);
          expect(await afterCancel.text()).toBe(
            'event: tick\nid: 1\ndata: {"n":1}\n\n' +
              'event: tick\nid: 2\ndata: {"n":2}\n\n',
          );

          // 3. POST /echo-stream — true streaming upload with ReadableStream + duplex:"half"
          //    where the second chunk is withheld until the first response chunk arrives.
          //    Use synchronous `start()` + `async pull()` so `[[started]]` completes
          //    immediately and undici flushes chunk 1 without waiting on `secondChunkGate`.
          const encoder = new TextEncoder();
          let releaseSecondChunk;
          const secondChunkGate = new Promise((resolve) => {
            releaseSecondChunk = resolve;
          });
          let sentSecond = false;
          const uploadStream = new ReadableStream({
            start(controller) {
              controller.enqueue(encoder.encode("stream-chunk-alpha|"));
            },
            async pull(controller) {
              if (sentSecond) return;
              sentSecond = true;
              await secondChunkGate;
              controller.enqueue(encoder.encode("stream-chunk-beta|moonflare"));
              controller.close();
            },
          });
          try {
            const echoResp = await withStepTimeout(
              mf.dispatchFetch("https://example.com/echo-stream", {
                method: "POST",
                headers: { "content-type": "application/octet-stream" },
                body: uploadStream,
                duplex: "half",
              }),
              15_000,
              `POST /echo-stream dispatch (${target})`,
            );
            expect(echoResp.status).toBe(200);
            const echoReader = echoResp.body.getReader();
            const echoDecoder = new TextDecoder();
            const echoFirst = await withStepTimeout(
              echoReader.read(),
              15_000,
              `POST /echo-stream first chunk (${target})`,
            );
            expect(echoFirst.done).toBe(false);
            let echoText = echoDecoder.decode(echoFirst.value, { stream: true });
            expect(echoText).toContain("stream-chunk-alpha|");
            // Now release the second chunk — proving the response streamed before
            // the upload body completed!
            releaseSecondChunk();
            for (;;) {
              const { done, value } = await withStepTimeout(
                echoReader.read(),
                15_000,
                `POST /echo-stream remaining chunks (${target})`,
              );
              if (done) break;
              echoText += echoDecoder.decode(value, { stream: true });
            }
            echoText += echoDecoder.decode();
            expect(echoText).toBe("stream-chunk-alpha|stream-chunk-beta|moonflare");
          } finally {
            releaseSecondChunk();
          }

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

          // 6b. POST /form — malformed multipart/form-data and unsupported Content-Type return HTTP 400
          const badFormResp = await mf.dispatchFetch("https://example.com/form", {
            method: "POST",
            headers: { "content-type": "multipart/form-data" },
            body: "not-a-valid-multipart-payload",
          });
          expect(badFormResp.status).toBe(400);
          expect((await badFormResp.json()).error).toBeTruthy();

          const unsupportedFormResp = await mf.dispatchFetch("https://example.com/form", {
            method: "POST",
            headers: { "content-type": "text/plain" },
            body: "plain text body",
          });
          expect(unsupportedFormResp.status).toBe(400);
          expect((await unsupportedFormResp.json()).error).toBeTruthy();

          const extraPrefixBoundary = "----mf-extra-boundary";
          const extraPrefixFormResp = await mf.dispatchFetch("https://example.com/form", {
            method: "POST",
            headers: {
              "content-type": `multipart/form-data-extra; boundary=${extraPrefixBoundary}`,
            },
            body: [
              `--${extraPrefixBoundary}`,
              'Content-Disposition: form-data; name="a"',
              "",
              "1",
              `--${extraPrefixBoundary}--`,
              "",
            ].join("\r\n"),
          });
          expect(extraPrefixFormResp.status).toBe(400);
          expect((await extraPrefixFormResp.json()).error).toMatch(
            /Content-Type must be multipart\/form-data or application\/x-www-form-urlencoded/i,
          );

          // 7. GET /cookies — never reflects secret cookie values; sets Secure/HttpOnly/SameSite=Lax/Path=/
          const cookieResp = await mf.dispatchFetch("https://example.com/cookies", {
            headers: {
              cookie: "demo_session=super-secret-value; demo_token=secret-token-value; demo_pref=light",
            },
          });
          expect(cookieResp.status).toBe(200);
          const cookieBodyText = await cookieResp.text();
          expect(cookieBodyText).not.toContain("super-secret-value");
          expect(cookieBodyText).not.toContain("secret-token-value");
          expect(JSON.parse(cookieBodyText)).toEqual({
            has_demo_session: true,
            demo_pref: "light",
          });
          const setCookies = cookieResp.headers.getSetCookie();
          expect(setCookies.length).toBe(2);
          const tokenCookie = setCookies.find((c) => c.startsWith("demo_token=demo-v1"));
          expect(tokenCookie).toBeTruthy();
          expect(tokenCookie).toContain("HttpOnly");
          expect(tokenCookie).toContain("Secure");
          expect(tokenCookie).toContain("SameSite=Lax");
          expect(tokenCookie).toContain("Path=/");

          const prefCookie = setCookies.find((c) => c.startsWith("demo_pref=dark"));
          expect(prefCookie).toBeTruthy();
          expect(prefCookie).not.toContain("HttpOnly");
          expect(prefCookie).toContain("Secure");
          expect(prefCookie).toContain("SameSite=Lax");
          expect(prefCookie).toContain("Path=/");

          // 8. GET /cf — returns concrete request.cf fields (cannot pass on `{}`)
          const cfResp = await mf.dispatchFetch("https://example.com/cf", {
            cf: { colo: "SFO", country: "US", city: "San Francisco" },
          });
          expect(cfResp.status).toBe(200);
          const cfJson = await cfResp.json();
          expect(cfJson.colo).toBe("SFO");
          expect(cfJson.country).toBe("US");
          expect(cfJson.city).toBe("San Francisco");
        } finally {
          await Promise.race([mf.dispose(), sleep(5_000)]);
        }
      },
      60_000,
    );
  }

  it(
    "validates examples/cf-streaming-sse with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"], "js", STREAMING_DIR);
      expect(output).toContain("Build complete");
      expect(output).toContain("--dry-run");
    },
    60_000,
  );
});

describe("examples/cf-ws-chat E2E (Miniflare 5 + DO WebSocket Hibernation)", () => {
  setupExampleNodeModules(WS_CHAT_DIR);

  for (const target of TARGETS) {
    it(
      `builds & runs 426 guard, DO hibernation eviction, restored identity broadcast, typed RPC stats, and clean close on ${target}`,
      async () => {
        runCf(["build"], target, WS_CHAT_DIR);
        const { manifestModules, wasmFiles } = loadBuildOutputModules(WS_CHAT_DIR);
        if (target === "wasm-gc") {
          expect(wasmFiles.length).toBeGreaterThan(0);
        }

        const workerName = readExampleWorkerName(WS_CHAT_DIR);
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
          // 0. Non-WebSocket request to /room/lobby must return 426 Upgrade Required
          const nonWsResp = await mf.dispatchFetch("https://example.com/room/lobby");
          expect(nonWsResp.status).toBe(426);

          // 1. Connect two real WebSockets to /room/lobby (including URL-encoded username)
          const r1 = await mf.dispatchFetch(
            "https://example.com/room/lobby?user=alice%20smith",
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

          // 2. Hibernate & evict the Durable Object instance in workerd!
          await mf.unsafeEvictDurableObject(workerName, "ChatRoom", {
            name: "lobby",
            webSockets: "hibernate",
          });

          // 3. Send a message from alice AFTER hibernation eviction -> verify
          //    DO wakes up, restores attachment/tags, and broadcasts sender-prefixed message.
          const recvBoth = Promise.all([
            waitForWsEvent(ws1, "message", 5_000),
            waitForWsEvent(ws2, "message", 5_000),
          ]);
          ws1.send("hello-from-alice");
          const [ev1, ev2] = await recvBoth;
          expect(ev1.data).toBe("alice smith: hello-from-alice");
          expect(ev2.data).toBe("alice smith: hello-from-alice");

          // 4. Verify connection count + restored users via HTTP typed DO RPC
          //    and direct Workers RPC stub.
          const stats2Resp = await mf.dispatchFetch("https://example.com/room/lobby/stats");
          expect(stats2Resp.status).toBe(200);
          const stats2 = await stats2Resp.json();
          expect(stats2.room).toBe("lobby");
          expect(stats2.connections).toBe(2);
          expect([...stats2.users].sort()).toEqual(["alice smith", "bob"]);

          const ns = await mf.getDurableObjectNamespace("ROOMS");
          const directStub = ns.get(ns.idFromName("lobby"));
          expect(await directStub.get_connection_count()).toBe(2);
          expect([...(await directStub.get_users())].sort()).toEqual(["alice smith", "bob"]);

          // 5. Close client 1 cleanly and assert close code, reason, and prompt handshake
          const closeStarted = Date.now();
          const closed1Promise = waitForWsEvent(ws1, "close", 4_000);
          ws1.close(1000, "alice leaving");
          const closed1 = await closed1Promise;
          expect(Date.now() - closeStarted).toBeLessThan(4_000);
          expect(closed1.code).toBe(1000);
          expect(closed1.reason).toBe("alice leaving");

          // 6. Connection count drops to 1 and only bob remains
          const countAfterClose1 = await pollUntil(async () => {
            const c = await directStub.get_connection_count();
            return { done: c === 1, value: c };
          });
          expect(countAfterClose1).toBe(1);

          const stats1Resp = await mf.dispatchFetch("https://example.com/room/lobby/stats");
          expect(stats1Resp.status).toBe(200);
          expect(await stats1Resp.json()).toEqual({
            room: "lobby",
            connections: 1,
            users: ["bob"],
          });

          // 7. Close client 2 cleanly and verify count drops to 0
          const closed2Promise = waitForWsEvent(ws2, "close", 4_000);
          ws2.close(1000, "bob leaving");
          const closed2 = await closed2Promise;
          expect(closed2.code).toBe(1000);
          expect(closed2.reason).toBe("bob leaving");

          const countAfterClose2 = await pollUntil(async () => {
            const c = await directStub.get_connection_count();
            return { done: c === 0, value: c };
          });
          expect(countAfterClose2).toBe(0);

          const stats0Resp = await mf.dispatchFetch("https://example.com/room/lobby/stats");
          expect(stats0Resp.status).toBe(200);
          expect(await stats0Resp.json()).toEqual({
            room: "lobby",
            connections: 0,
            users: [],
          });
        } finally {
          await Promise.race([mf.dispose(), sleep(5_000)]);
        }
      },
      60_000,
    );
  }

  it(
    "validates examples/cf-ws-chat with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"], "js", WS_CHAT_DIR);
      expect(output).toContain("Build complete");
      expect(output).toContain("--dry-run");
    },
    60_000,
  );
});

describe("examples/cf-service-rpc E2E (Miniflare 5 + WorkerEntrypoint RPC + .mbt?wasm)", () => {
  setupExampleNodeModules(SERVICE_RPC_DIR);

  for (const target of ["js", "wasm-gc"]) {
    it(
      `builds & runs MathService WorkerEntrypoint RPC, error guards, and standalone compute.mbt?wasm on ${target}`,
      async () => {
        runCf(["build"], target, SERVICE_RPC_DIR);
        const { manifestModules, wasmFiles, wasmPaths } =
          loadBuildOutputModules(SERVICE_RPC_DIR);
        // Even on the `js` target, `./compute/compute.mbt?wasm` emits a standalone `.wasm` asset.
        expect(wasmFiles.length).toBeGreaterThan(0);
        if (target === "wasm-gc") {
          expect(wasmFiles.length).toBeGreaterThanOrEqual(2);
        }

        // Verify the emitted standalone Wasm asset actually exports `fib` and `checksum`.
        const allWasmExports = new Set();
        for (const wasmPath of wasmPaths) {
          const info = readWasmModuleInfo(wasmPath);
          for (const exp of info.exports) {
            allWasmExports.add(exp);
          }
        }
        expect(allWasmExports.has("fib")).toBe(true);
        expect(allWasmExports.has("checksum")).toBe(true);

        // Parse BOTH worker name AND MATH binding directly from the shipped
        // `cloudflare.config.ts` so a broken `worker: "self"` cannot be masked!
        const cfgText = fs.readFileSync(
          path.join(SERVICE_RPC_DIR, "cloudflare.config.ts"),
          "utf8",
        );
        const workerName = parseWorkerName(cfgText);
        expect(workerName).toBe("moonflare-cf-service-rpc");
        const mathBinding = parseEnvBindings(cfgText).find((b) => b.key === "MATH");
        expect(mathBinding).toBeTruthy();
        const mathProps = parseCallObjectProps(mathBinding.args);
        const configuredMathWorker = mathProps.get("worker")?.stringValue;
        const configuredMathExport = mathProps.get("exportName")?.stringValue;
        expect(configuredMathWorker).toBe(workerName);
        expect(configuredMathExport).toBe("MathService");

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
                    worker: configuredMathWorker,
                    exportName: configuredMathExport,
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
          // 1. WorkerEntrypoint RPC: add with distinct inputs + invalid query validation
          const addResp1 = await mf.dispatchFetch("https://example.com/add?a=19&b=23");
          expect(addResp1.status).toBe(200);
          expect(await addResp1.json()).toEqual({ a: 19, b: 23, sum: 42 });

          const addResp2 = await mf.dispatchFetch("https://example.com/add?a=-7&b=12");
          expect(addResp2.status).toBe(200);
          expect(await addResp2.json()).toEqual({ a: -7, b: 12, sum: 5 });

          const badAddResp = await mf.dispatchFetch("https://example.com/add?a=10abc&b=1");
          expect(badAddResp.status).toBe(400);
          expect((await badAddResp.json()).error).toBeTruthy();

          // 2. WorkerEntrypoint RPC: typed struct compute(CalcInput) -> CalcResult
          //    with distinct arithmetic results (not all 42!)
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
            body: JSON.stringify({ op: "sub", a: 100, b: 37 }),
          });
          expect(subResp.status).toBe(200);
          expect(await subResp.json()).toEqual({
            op: "sub",
            value: 63,
            label: "100 sub 37 = 63",
          });

          const divResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "div", a: 84, b: 4 }),
          });
          expect(divResp.status).toBe(200);
          expect(await divResp.json()).toEqual({
            op: "div",
            value: 21,
            label: "84 div 4 = 21",
          });

          const sumResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "add", a: 11, b: 17 }),
          });
          expect(sumResp.status).toBe(200);
          expect(await sumResp.json()).toEqual({
            op: "add",
            value: 28,
            label: "11 add 17 = 28",
          });

          // 2b. Clean HTTP 400 error parity on BOTH js and wasm-gc:
          //     INT32_MIN / -1 overflow, div-by-zero, unknown op, malformed JSON
          const overflowResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "div", a: -2147483648, b: -1 }),
          });
          expect(overflowResp.status).toBe(400);
          expect((await overflowResp.json()).error).toContain("overflow");

          const divZeroResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "div", a: 10, b: 0 }),
          });
          expect(divZeroResp.status).toBe(400);
          expect((await divZeroResp.json()).error).toContain("division by zero");

          const unknownOpResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ op: "pow", a: 2, b: 3 }),
          });
          expect(unknownOpResp.status).toBe(400);
          expect((await unknownOpResp.json()).error).toContain("unknown op");

          const badJsonResp = await mf.dispatchFetch("https://example.com/compute", {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: "{not-valid-json",
          });
          expect(badJsonResp.status).toBe(400);
          expect((await badJsonResp.json()).error).toBeTruthy();

          // 3. Standalone `.mbt?wasm` compute import: iterative fib + checksum + strict validation
          for (const [n, expected] of [
            [0, 0],
            [1, 1],
            [20, 6765],
            [30, 832040],
            [46, 1836311903],
          ]) {
            const fibResp = await mf.dispatchFetch(`https://example.com/fib?n=${n}`);
            expect(fibResp.status).toBe(200);
            expect(await fibResp.json()).toEqual({
              n,
              result: expected,
              source: "wasm-compute",
            });
          }

          for (const bad of ["10abc", "47", "-1", "3.5"]) {
            const badFibResp = await mf.dispatchFetch(
              `https://example.com/fib?n=${encodeURIComponent(bad)}`,
            );
            expect(badFibResp.status).toBe(400);
          }

          const expectedChecksum = [..."moonflare"].reduce(
            (acc, ch) => acc + ch.charCodeAt(0),
            0,
          );
          const checksumResp = await mf.dispatchFetch(
            "https://example.com/checksum?s=moonflare",
          );
          expect(checksumResp.status).toBe(200);
          expect(await checksumResp.json()).toEqual({
            s: "moonflare",
            checksum: expectedChecksum,
            source: "wasm-compute",
          });
        } finally {
          await Promise.race([mf.dispose(), sleep(5_000)]);
        }
      },
      60_000,
    );
  }

  it(
    "validates examples/cf-service-rpc with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"], "js", SERVICE_RPC_DIR);
      expect(output).toContain("Build complete");
      expect(output).toContain("--dry-run");
    },
    60_000,
  );
});
