import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { bindings, exports as cfExports } from "cf/config";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(__dirname, "..");
const TARGETS = ["js", "wasm-gc"];
const EXAMPLES = ["hello", "full-showcase"];

const bundles = {
  hello: {},
  "full-showcase": {},
};

function moonEnv() {
  const home = process.env.HOME || "";
  const pathParts = [path.join(home, ".moon", "bin"), "/opt/homebrew/bin", process.env.PATH || ""];
  return { ...process.env, PATH: pathParts.filter(Boolean).join(":") };
}

function parseArtifactPath(stdout, target) {
  const ext = target === "js" ? "js" : "wasm";
  const matches = [];
  for (const line of String(stdout || "").split(/\r?\n/)) {
    const m = line.match(
      /^\s+\S.*?\s+(?:js|wasm-gc|wasm)\s+(\S+\.(?:js|wasm))\s*$/,
    );
    if (m && m[1].trim().endsWith(`.${ext}`)) {
      matches.push(m[1].trim());
    }
  }
  if (matches.length === 0) {
    throw new Error(
      `Could not locate compiled .${ext} artifact from moon build output:\n${stdout}`,
    );
  }
  return matches[matches.length - 1];
}

async function bundleExample(example, target, artifact) {
  const isJs = target === "js";

  const testQueueRoute =
    example === "full-showcase"
      ? `
    if (url.pathname === "/__test__/queue") {
      const entries = await request.json();
      const acked = [];
      const retried = [];
      const messages = entries.map((entry, index) => {
        const id = entry.id ?? \`msg-\${index}\`;
        return {
          id,
          timestamp: new Date(1700000000000 + index),
          attempts: entry.attempts ?? 1,
          body: entry.body,
          ack() {
            acked.push(id);
          },
          retry(options) {
            retried.push({
              id,
              delaySeconds: options && options.delaySeconds !== undefined ? options.delaySeconds : null,
            });
          },
        };
      });
      const batch = {
        queue: "showcase-queue",
        messages,
        ackAll() {},
        retryAll() {},
      };
      await userWorker.queue(batch, env, ctx);
      return Response.json({ acked, retried });
    }`
      : "";

  const setupCode = isJs
    ? `import { mf_init } from ${JSON.stringify(artifact)};
import { initNativeJsHandlers, createNativeJsWorker, createNativeDurableObjectClass } from ${JSON.stringify(path.join(root, "runtime-js", "native-js-worker.mjs"))};
const getHandlers = initNativeJsHandlers(mf_init);
const userWorker = createNativeJsWorker(getHandlers);
export const Counter = createNativeDurableObjectClass("Counter", getHandlers);`
    : `import wasmModule from "./worker.wasm";
import { createWorker, createDurableObjectClass } from ${JSON.stringify(path.join(root, "runtime-js", "shim.mjs"))};
import { createWasmEngine } from ${JSON.stringify(path.join(root, "runtime-js", "wasm-host.mjs"))};
import { createCfSysImports } from ${JSON.stringify(path.join(root, "runtime-js", "cf-sys-bridge.generated.mjs"))};
const engine = createWasmEngine(wasmModule, { cfSysFactory: createCfSysImports });
const userWorker = createWorker({ engine });
export const Counter = createDurableObjectClass("Counter", () => engine);`;

  const source = `
${setupCode}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);${testQueueRoute}
    return userWorker.fetch(request, env, ctx);
  },
  scheduled(event, env, ctx) {
    return userWorker.scheduled(event, env, ctx);
  },
  queue(batch, env, ctx) {
    return userWorker.queue(batch, env, ctx);
  },
};
`;

  const result = await build({
    stdin: {
      contents: source,
      resolveDir: root,
      sourcefile: "entry.mjs",
    },
    bundle: true,
    format: "esm",
    target: "es2022",
    platform: "neutral",
    write: false,
    external: ["./worker.wasm"],
  });

  const js = result.outputFiles[0].text;
  const modules = {
    "worker.mjs": { type: "esm", contents: js },
  };
  if (!isJs) {
    modules["worker.wasm"] = {
      type: "wasm",
      contents: new Uint8Array(fs.readFileSync(artifact)),
    };
  }
  return modules;
}

beforeAll(async () => {
  for (const example of EXAMPLES) {
    for (const target of TARGETS) {
      const stdout = execFileSync(
        "moon",
        ["build", "--release", "--target", target, `examples/${example}`],
        {
          cwd: root,
          env: moonEnv(),
          encoding: "utf8",
          stdio: "pipe",
        },
      );
      const artifact = parseArtifactPath(stdout, target);
      bundles[example][target] = await bundleExample(example, target, artifact);
    }
  }
}, 180000);

function helloWorker(target) {
  return new Miniflare({
    workers: [
      {
        config: {
          name: `hello-${target}`,
          compatibilityDate: "2026-03-01",
          compatibilityFlags:
            target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
          manifest: {
            mainModule: "worker.mjs",
            modules: bundles.hello[target],
          },
        },
      },
    ],
  });
}

function fullShowcaseWorker(target) {
  return new Miniflare({
    unsafeTriggerHandlers: true,
    workers: [
      {
        config: {
          name: `full-showcase-${target}`,
          compatibilityDate: "2026-03-01",
          compatibilityFlags:
            target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
          env: {
            GREETING: bindings.text("hello-from-miniflare"),
            SHOWCASE_KV: bindings.kv(),
            SHOWCASE_DB: bindings.d1(),
            SHOWCASE_BUCKET: bindings.r2(),
            COUNTER: {
              type: "durable-object",
              worker: `full-showcase-${target}`,
              exportName: "Counter",
            },
            SHOWCASE_QUEUE: bindings.queue({ name: "showcase-queue" }),
          },
          exports: {
            Counter: { type: "durable-object", storage: "sqlite" },
          },
          manifest: {
            mainModule: "worker.mjs",
            modules: bundles["full-showcase"][target],
          },
        },
      },
    ],
  });
}

describe.each(TARGETS)("examples/hello on workerd (%s)", (target) => {
  let mf;

  beforeAll(async () => {
    mf = helloWorker(target);
    await mf.ready;
  }, 30000);

  afterAll(async () => {
    if (mf) await mf.dispose();
  });

  it("GET / returns greeting", async () => {
    const response = await mf.dispatchFetch("http://localhost/");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toContain("text/plain");
    expect(await response.text()).toBe("Hello from MoonFlare!");
  });

  it("GET /json returns JSON payload", async () => {
    const response = await mf.dispatchFetch("http://localhost/json");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toContain("application/json");
    expect(await response.json()).toEqual({ framework: "moonflare", ok: true });
  });

  it("POST /echo echoes body with x-moonflare header", async () => {
    const payload = "echo me 🌍";
    const response = await mf.dispatchFetch("http://localhost/echo", {
      method: "POST",
      body: payload,
    });
    expect(response.status).toBe(200);
    expect(response.headers.get("x-moonflare")).toBe("true");
    expect(await response.text()).toBe(payload);
  });

  it("GET /missing returns 404", async () => {
    const response = await mf.dispatchFetch("http://localhost/missing");
    expect(response.status).toBe(404);
    expect(await response.text()).toBe("Not Found");
  });
});

describe.each(TARGETS)("examples/full-showcase on workerd (%s)", (target) => {
  let mf;

  beforeAll(async () => {
    mf = fullShowcaseWorker(target);
    await mf.ready;
  }, 30000);

  afterAll(async () => {
    if (mf) await mf.dispose();
  });

  it("adds middleware header and serves GET /health", async () => {
    const response = await mf.dispatchFetch("http://localhost/health");
    expect(response.status).toBe(200);
    expect(response.headers.get("x-powered-by")).toBe("moonflare");
    expect(await response.json()).toEqual({
      status: "ok",
      service: "full-showcase",
    });
  });

  it("GET /env/:name reads environment bindings", async () => {
    const response = await mf.dispatchFetch("http://localhost/env/GREETING");
    expect(response.status).toBe(200);
    expect(response.headers.get("x-powered-by")).toBe("moonflare");
    expect(await response.json()).toEqual({
      name: "GREETING",
      value: "hello-from-miniflare",
    });

    const missing = await mf.dispatchFetch("http://localhost/env/MISSING");
    expect(missing.status).toBe(200);
    expect(await missing.json()).toEqual({
      name: "MISSING",
      value: null,
    });
  });

  it("KV PUT -> GET -> DELETE -> GET works", async () => {
    const value = "kv value 🚀";
    const put = await mf.dispatchFetch("http://localhost/kv/greeting", {
      method: "PUT",
      body: value,
    });
    expect(put.status).toBe(200);
    expect(put.headers.get("x-powered-by")).toBe("moonflare");
    expect(await put.json()).toEqual({ ok: true, key: "greeting" });

    const get = await mf.dispatchFetch("http://localhost/kv/greeting");
    expect(get.status).toBe(200);
    expect(await get.json()).toEqual({ key: "greeting", value });

    const del = await mf.dispatchFetch("http://localhost/kv/greeting", {
      method: "DELETE",
    });
    expect(del.status).toBe(200);
    expect(await del.json()).toEqual({ ok: true, key: "greeting" });

    const gone = await mf.dispatchFetch("http://localhost/kv/greeting");
    expect(gone.status).toBe(404);
    expect(gone.headers.get("x-powered-by")).toBe("moonflare");
  });

  it("D1 init -> insert -> query works", async () => {
    const init = await mf.dispatchFetch("http://localhost/d1/init", {
      method: "POST",
    });
    expect(init.status).toBe(200);
    expect(await init.json()).toMatchObject({ ok: true });

    for (const name of ["widget", "gadget"]) {
      const insert = await mf.dispatchFetch("http://localhost/d1/items", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ name }),
      });
      expect(insert.status).toBe(200);
      expect(await insert.json()).toMatchObject({ ok: true, name });
    }

    const list = await mf.dispatchFetch("http://localhost/d1/items");
    expect(list.status).toBe(200);
    const body = await list.json();
    expect(body.count).toBe(2);
    expect(body.items.map((row) => row.name)).toEqual(["widget", "gadget"]);
  });

  it("R2 PUT -> GET (UTF-8 and binary) -> DELETE -> GET works", async () => {
    const textKey = "greeting.txt";
    const textValue = "héllo from R2 🌍";
    const putText = await mf.dispatchFetch(`http://localhost/r2/${textKey}`, {
      method: "PUT",
      headers: { "content-type": "text/plain; charset=utf-8" },
      body: textValue,
    });
    expect(putText.status).toBe(200);
    expect(await putText.json()).toMatchObject({ ok: true, key: textKey });

    const getText = await mf.dispatchFetch(`http://localhost/r2/${textKey}`);
    expect(getText.status).toBe(200);
    expect(getText.headers.get("content-type")).toContain("text/plain");
    expect(await getText.text()).toBe(textValue);

    const deleteText = await mf.dispatchFetch(`http://localhost/r2/${textKey}`, {
      method: "DELETE",
    });
    expect(deleteText.status).toBe(200);
    const missingText = await mf.dispatchFetch(`http://localhost/r2/${textKey}`);
    expect(missingText.status).toBe(404);

    const binKey = "bytes.bin";
    const binValue = new Uint8Array([0, 1, 2, 127, 128, 254, 255]);
    const putBin = await mf.dispatchFetch(`http://localhost/r2/${binKey}`, {
      method: "PUT",
      headers: { "content-type": "application/octet-stream" },
      body: binValue,
    });
    expect(putBin.status).toBe(200);

    const getBin = await mf.dispatchFetch(`http://localhost/r2/${binKey}`);
    expect(getBin.status).toBe(200);
    expect(new Uint8Array(await getBin.arrayBuffer())).toEqual(binValue);

    const deleteBin = await mf.dispatchFetch(`http://localhost/r2/${binKey}`, {
      method: "DELETE",
    });
    expect(deleteBin.status).toBe(200);
    const missingBin = await mf.dispatchFetch(`http://localhost/r2/${binKey}`);
    expect(missingBin.status).toBe(404);
  });

  it("Durable Object Counter persists state and isolates instances", async () => {
    let response = await mf.dispatchFetch("http://localhost/do/room1/inc", {
      method: "POST",
    });
    expect(response.status).toBe(200);
    expect(response.headers.get("x-powered-by")).toBe("moonflare");
    expect(await response.json()).toEqual({ count: 1 });

    response = await mf.dispatchFetch("http://localhost/do/room1/inc", {
      method: "POST",
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ count: 2 });

    response = await mf.dispatchFetch("http://localhost/do/room1");
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ count: 2 });

    response = await mf.dispatchFetch("http://localhost/do/room2");
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ count: 0 });
  });

  it("handles 8 concurrent overlapping KV and DO requests", async () => {
    const firstWave = [];
    for (let i = 0; i < 4; i++) {
      firstWave.push(
        mf
          .dispatchFetch(`http://localhost/kv/concurrent-${i}`, {
            method: "PUT",
            body: `value-${i}`,
          })
          .then(async (r) => ({ status: r.status, text: await r.text() })),
      );
      firstWave.push(
        mf
          .dispatchFetch(`http://localhost/do/room-concurrent-${i}/inc`, {
            method: "POST",
          })
          .then(async (r) => ({ status: r.status, text: await r.text() })),
      );
    }
    const firstResponses = await Promise.all(firstWave);
    for (const response of firstResponses) {
      expect(response.status).toBe(200);
    }

    const secondWave = [];
    for (let i = 0; i < 4; i++) {
      secondWave.push(
        mf
          .dispatchFetch(`http://localhost/kv/concurrent-${i}`)
          .then(async (r) => ({ status: r.status, json: await r.json() })),
      );
      secondWave.push(
        mf
          .dispatchFetch(`http://localhost/do/room-concurrent-${i}`)
          .then(async (r) => ({ status: r.status, json: await r.json() })),
      );
    }
    const secondResponses = await Promise.all(secondWave);
    for (let i = 0; i < 4; i++) {
      const kvResponse = secondResponses[i * 2];
      const doResponse = secondResponses[i * 2 + 1];
      expect(kvResponse.status).toBe(200);
      expect(kvResponse.json).toEqual({
        key: `concurrent-${i}`,
        value: `value-${i}`,
      });
      expect(doResponse.status).toBe(200);
      expect(doResponse.json).toEqual({ count: 1 });
    }
  });

  it("handles /concurrent route and /proxy validation", async () => {
    await mf.dispatchFetch("http://localhost/kv/conc-a", {
      method: "PUT",
      body: "alpha",
    });
    await mf.dispatchFetch("http://localhost/kv/conc-b", {
      method: "PUT",
      body: "beta",
    });
    const concurrent = await mf.dispatchFetch(
      "http://localhost/concurrent?a=conc-a&b=conc-b",
    );
    expect(concurrent.status).toBe(200);
    expect(await concurrent.json()).toEqual({ a: "alpha", b: "beta" });

    const proxyMissing = await mf.dispatchFetch("http://localhost/proxy");
    expect(proxyMissing.status).toBe(400);
  });

  it("runs scheduled cron handler and writes last_cron to KV", async () => {
    const cron = "*/5 * * * *";
    const response = await mf.dispatchFetch(
      `http://localhost/cdn-cgi/local/scheduled?cron=${encodeURIComponent(cron)}&time=1700000000000&format=json`,
    );
    expect(response.status).toBe(200);
    const kv = await mf.getKVNamespace("SHOWCASE_KV");
    expect(await kv.get("last_cron")).toBe(cron);
  });

  it("queue consumer acks normal messages and retries retry=true with delaySeconds 15", async () => {
    const response = await mf.dispatchFetch("http://localhost/__test__/queue", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify([
        { id: "msg-ack-1", body: { job: 1 } },
        { id: "msg-retry", body: { job: 2, retry: true } },
        { id: "msg-ack-2", body: "plain" },
      ]),
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      acked: ["msg-ack-1", "msg-ack-2"],
      retried: [{ id: "msg-retry", delaySeconds: 15 }],
    });
  });
});
