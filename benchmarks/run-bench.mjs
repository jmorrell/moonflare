#!/usr/bin/env node
/**
 * MoonFlare benchmark runner.
 *
 * Local mode builds and benchmarks TypeScript + the same MoonBit worker
 * compiled to js, wasm-gc, and wasm inside Miniflare (workerd), with exact
 * output parity verification, cold-start measurements, interleaved rounds,
 * and exact bundle sizes.
 *
 * Live mode benchmarks already deployed Cloudflare Workers URLs with the
 * same workload checks and interleaving methodology.
 */

import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import process from "node:process";
import {
  buildWorkers,
  createMiniflare,
  createMiniflareWithDirectUrl,
  createWranglerWorkerServer,
  DIST_ROOT,
  moonVersion,
  ROOT,
} from "./moonbit-worker/build.mjs";

const RESULTS_PATH = path.join(ROOT, "benchmarks/results.json");
const LIVE_RESULTS_PATH = path.join(ROOT, "benchmarks/results-live.json");
const REPORT_PATH = path.join(ROOT, "benchmarks/RESULTS.md");
const REFERENCE_PATH = path.join(ROOT, "benchmarks/sharpflare-reference.json");

const COMPATIBILITY_DATE = "2026-03-01";
const KV_KEY = "bench-key";
const KV_VALUE = "moonflare-kv-value-42";

const JSON_MESSAGE = "Hello MoonFlare benchmarking payload!";
const JSON_VALUES = Array.from({ length: 50 }, (_, i) => i + 1);
const JSON_REQUEST_BODY = JSON.stringify({
  id: 42,
  message: JSON_MESSAGE,
  values: JSON_VALUES,
});
const JSON_EXPECTED_REVERSED = Array.from(JSON_MESSAGE).reverse().join("");
const JSON_EXPECTED_SUM = JSON_VALUES.reduce((acc, n) => acc + n, 0);

function patternBytes(length, seed = 0x9e3779b9) {
  const out = new Uint8Array(length);
  let state = seed >>> 0;
  for (let i = 0; i < length; i++) {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    out[i] = (state >>> 24) & 0xff;
  }
  return out;
}

const ECHO_0B = new Uint8Array(0);
const ECHO_1KB = patternBytes(1024);
const ECHO_64KB = patternBytes(64 * 1024);
const ECHO_BINARY = (() => {
  const out = new Uint8Array(4096);
  for (let i = 0; i < out.length; i++) out[i] = i & 0xff;
  return out;
})();

const MARKDOWN_DOC = [
  "# MoonFlare Benchmark Document",
  "",
  "MoonFlare lets developers write **Cloudflare Workers** in *MoonBit* and compile the same source to `js`, `wasm-gc`, and `wasm` with zero per-target forks.",
  "",
  "This document exercises the Markdown renderer with headings, paragraphs, *emphasis*, **strong text**, `inline code`, and [links](https://example.com/docs?lang=moonbit&v=1).",
  "",
  "## Why measure bridge overhead?",
  "",
  "A fast runtime still needs a careful host bridge. Every request crosses the boundary with **metadata JSON** and raw body bytes, and every response crosses back with headers and bytes.",
  "",
  "- Plaintext isolates request dispatch and response construction",
  "- JSON exercises parsing, Unicode reversal, and numeric aggregation",
  "- Compute measures pure algorithmic throughput under the sieve of Eratosthenes",
  "- KV measures an asynchronous host call round trip",
  "- Markdown stresses allocation, character scanning, and HTML escaping",
  "",
  "> The same benchmark worker is compiled unchanged to JavaScript, WasmGC, and linear-memory Wasm.",
  "> Numbers only mean something when all four workers produce identical output.",
  "",
  "### Example worker",
  "",
  "```js",
  "export default {",
  "  async fetch(request) {",
  "    const body = await request.text();",
  '    const safe = body.replace(/</g, "&lt;");',
  "    return new Response(safe, {",
  '      headers: { "content-type": "text/plain; charset=utf-8" },',
  "    });",
  "  },",
  "};",
  "```",
  "",
  "### Edge cases that matter",
  "",
  'Escaping should handle 5 < 10 & "quotes" safely, while code spans like `<script>alert(1)</script>` become literal text inside a fenced block:',
  "",
  "```html",
  '<script>alert("x")</script>',
  '<div class="box">data & more</div>',
  "```",
  "",
  "1. This is not a numbered list in the tiny renderer, so it stays a paragraph with *italic* and **bold** words.",
  "",
  "- Multi-byte Unicode stays intact: MoonBit, Cloudflare, wasm-gc, and wasm",
  "- Repeated runs are interleaved to reduce measurement drift",
  "- Warmup requests are discarded before timing begins",
  "",
  "> Quotes become one blockquote with the lines joined by spaces.",
  "",
  "## Closing notes",
  "",
  "The renderer intentionally supports a compact subset of Markdown so the TypeScript and MoonBit implementations can stay byte-for-byte comparable.",
  "",
  "A final paragraph with **strong emphasis**, *light emphasis*, a `snippet`, and [another link](https://example.org/path?q=a%20b).",
].join("\n");

const decoder = new TextDecoder();

function sha256(buffer) {
  return createHash("sha256").update(buffer).digest("hex");
}

function round(value, digits = 3) {
  if (!Number.isFinite(value)) return 0;
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}

function percentile(sorted, p) {
  if (sorted.length === 0) return 0;
  if (sorted.length === 1) return sorted[0];
  const idx = (sorted.length - 1) * p;
  const lo = Math.floor(idx);
  const hi = Math.ceil(idx);
  if (lo === hi) return sorted[lo];
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (idx - lo);
}

function summarize(values) {
  if (!values || values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const sum = sorted.reduce((acc, v) => acc + v, 0);
  return {
    mean: round(sum / sorted.length, 3),
    p50: round(percentile(sorted, 0.5), 3),
    p95: round(percentile(sorted, 0.95), 3),
    p99: round(percentile(sorted, 0.99), 3),
    min: round(sorted[0], 3),
    max: round(sorted[sorted.length - 1], 3),
  };
}

function parseHandlerMs(serverTiming) {
  if (!serverTiming) return null;
  const match = /dur=([0-9]+(?:\.[0-9]+)?)/.exec(serverTiming);
  if (!match) return null;
  const value = Number(match[1]);
  return Number.isFinite(value) ? value : null;
}

function rotate(list, amount) {
  if (list.length === 0) return list;
  const n = ((amount % list.length) + list.length) % list.length;
  return [...list.slice(n), ...list.slice(0, n)];
}

function must(condition, message) {
  if (!condition) throw new Error(message);
}

function commonResponseCheck(workloadName, res, expectedStatus = 200) {
  must(
    res.status === expectedStatus,
    `${workloadName}: expected status ${expectedStatus}, got ${res.status}`,
  );
  must(
    /^handler;dur=[0-9]+(?:\.[0-9]+)?$/.test(res.serverTiming || ""),
    `${workloadName}: missing/invalid server-timing header: ${JSON.stringify(res.serverTiming)}`,
  );
}

const WORKLOADS = [
  {
    name: "plaintext",
    label: "plaintext",
    method: "GET",
    path: "/plaintext",
    headers: {},
    concurrency: 16,
    cpuBound: false,
    fullRequests: 512,
    quickRequests: 32,
    validate(res) {
      commonResponseCheck("plaintext", res);
      must(
        res.contentType === "text/plain; charset=utf-8",
        `plaintext: unexpected content-type ${JSON.stringify(res.contentType)}`,
      );
      const text = decoder.decode(res.bytes);
      must(text === "Hello, World!", `plaintext: unexpected body ${JSON.stringify(text)}`);
      return { canonical: text };
    },
  },
  {
    name: "json",
    label: "json",
    method: "POST",
    path: "/json",
    headers: { "content-type": "application/json; charset=utf-8" },
    body: JSON_REQUEST_BODY,
    concurrency: 16,
    cpuBound: false,
    fullRequests: 512,
    quickRequests: 32,
    validate(res) {
      commonResponseCheck("json", res);
      must(
        res.contentType === "application/json; charset=utf-8",
        `json: unexpected content-type ${JSON.stringify(res.contentType)}`,
      );
      const parsed = JSON.parse(decoder.decode(res.bytes));
      const keys = Object.keys(parsed).sort().join(",");
      must(keys === "count,id,reversed,runtime,sum", `json: unexpected keys ${keys}`);
      must(parsed.id === 42, `json: id mismatch ${parsed.id}`);
      must(
        parsed.reversed === JSON_EXPECTED_REVERSED,
        `json: reversed mismatch ${JSON.stringify(parsed.reversed)}`,
      );
      must(parsed.sum === JSON_EXPECTED_SUM, `json: sum mismatch ${parsed.sum}`);
      must(parsed.count === JSON_VALUES.length, `json: count mismatch ${parsed.count}`);
      must(
        typeof parsed.runtime === "string" && parsed.runtime.length > 0,
        "json: runtime must be a non-empty string",
      );
      return {
        canonical: JSON.stringify({
          id: parsed.id,
          reversed: parsed.reversed,
          sum: parsed.sum,
          count: parsed.count,
        }),
        runtime: parsed.runtime,
      };
    },
  },
  {
    name: "compute100k",
    label: "compute100k",
    method: "GET",
    path: "/compute?n=100000",
    headers: {},
    concurrency: 8,
    cpuBound: true,
    fullRequests: 400,
    quickRequests: 16,
    validate(res) {
      commonResponseCheck("compute100k", res);
      must(
        res.contentType === "application/json; charset=utf-8",
        `compute100k: unexpected content-type ${JSON.stringify(res.contentType)}`,
      );
      const parsed = JSON.parse(decoder.decode(res.bytes));
      const keys = Object.keys(parsed).sort().join(",");
      must(keys === "count,limit,runtime,sum", `compute100k: unexpected keys ${keys}`);
      must(parsed.limit === 100000, `compute100k: limit mismatch ${parsed.limit}`);
      must(parsed.count === 9592, `compute100k: count mismatch ${parsed.count}`);
      must(parsed.sum === 454396537, `compute100k: sum mismatch ${parsed.sum}`);
      must(
        typeof parsed.runtime === "string" && parsed.runtime.length > 0,
        "compute100k: runtime must be a non-empty string",
      );
      return {
        canonical: JSON.stringify({
          limit: parsed.limit,
          count: parsed.count,
          sum: parsed.sum,
        }),
        runtime: parsed.runtime,
      };
    },
  },
  {
    name: "kv",
    label: "kv",
    method: "GET",
    path: `/kv/${KV_KEY}`,
    headers: {},
    concurrency: 16,
    cpuBound: false,
    fullRequests: 512,
    quickRequests: 32,
    validate(res) {
      commonResponseCheck("kv", res);
      must(
        res.contentType === "text/plain; charset=utf-8",
        `kv: unexpected content-type ${JSON.stringify(res.contentType)}`,
      );
      const text = decoder.decode(res.bytes);
      must(text === KV_VALUE, `kv: unexpected value ${JSON.stringify(text)}`);
      return { canonical: text };
    },
  },
  {
    name: "markdown",
    label: "markdown",
    method: "POST",
    path: "/markdown",
    headers: { "content-type": "text/markdown; charset=utf-8" },
    body: MARKDOWN_DOC,
    concurrency: 8,
    cpuBound: true,
    fullRequests: 400,
    quickRequests: 16,
    validate(res) {
      commonResponseCheck("markdown", res);
      must(
        res.contentType === "text/html; charset=utf-8",
        `markdown: unexpected content-type ${JSON.stringify(res.contentType)}`,
      );
      const html = decoder.decode(res.bytes);
      must(html.startsWith("<h1>"), "markdown: output must start with <h1>");
      for (const fragment of [
        "<strong>",
        "<em>",
        "<code>",
        "<a href=",
        "<ul>",
        "<blockquote>",
        "<pre><code>",
        "&lt;script&gt;",
        "&amp;",
      ]) {
        must(html.includes(fragment), `markdown: missing expected fragment ${fragment}`);
      }
      return { canonical: html };
    },
  },
  {
    name: "echo_0b",
    label: "echo_0b",
    method: "POST",
    path: "/echo",
    headers: { "content-type": "application/octet-stream" },
    body: ECHO_0B,
    expectedBytes: ECHO_0B,
    concurrency: 16,
    cpuBound: false,
    fullRequests: 512,
    quickRequests: 32,
    validate(res) {
      return validateEcho("echo_0b", res, ECHO_0B);
    },
  },
  {
    name: "echo_1kb",
    label: "echo_1kb",
    method: "POST",
    path: "/echo",
    headers: { "content-type": "application/octet-stream" },
    body: ECHO_1KB,
    expectedBytes: ECHO_1KB,
    concurrency: 16,
    cpuBound: false,
    fullRequests: 512,
    quickRequests: 32,
    validate(res) {
      return validateEcho("echo_1kb", res, ECHO_1KB);
    },
  },
  {
    name: "echo_64kb",
    label: "echo_64kb",
    method: "POST",
    path: "/echo",
    headers: { "content-type": "application/octet-stream" },
    body: ECHO_64KB,
    expectedBytes: ECHO_64KB,
    concurrency: 16,
    cpuBound: false,
    fullRequests: 512,
    quickRequests: 32,
    validate(res) {
      return validateEcho("echo_64kb", res, ECHO_64KB);
    },
  },
];

function validateEcho(name, res, expectedBytes) {
  commonResponseCheck(name, res);
  must(
    res.contentType === "application/octet-stream",
    `${name}: unexpected content-type ${JSON.stringify(res.contentType)}`,
  );
  must(
    res.bytes.byteLength === expectedBytes.byteLength,
    `${name}: expected ${expectedBytes.byteLength} bytes, got ${res.bytes.byteLength}`,
  );
  for (let i = 0; i < expectedBytes.byteLength; i++) {
    if (res.bytes[i] !== expectedBytes[i]) {
      throw new Error(`${name}: byte mismatch at offset ${i}`);
    }
  }
  return {
    canonical: `${name}:${expectedBytes.byteLength}:${sha256(expectedBytes)}`,
  };
}

function workloadInit(workload) {
  const init = {
    method: workload.method,
    headers: { ...(workload.headers || {}) },
  };
  if (workload.method !== "GET" && workload.method !== "HEAD") {
    init.body = workload.body;
  }
  return init;
}

async function executeFetch(fetchFn, url, workload) {
  const response = await fetchFn(url, workloadInit(workload));
  const bytes = new Uint8Array(await response.arrayBuffer());
  const serverTiming = response.headers.get("server-timing") || "";
  return {
    status: response.status,
    contentType: response.headers.get("content-type") || "",
    serverTiming,
    handlerMs: parseHandlerMs(serverTiming),
    bytes,
  };
}

function makeLocalRequestFn(baseUrl, workload) {
  const base = baseUrl.replace(/\/+$/, "");
  return () => executeFetch(fetch, `${base}${workload.path}`, workload);
}

function makeLiveRequestFn(baseUrl, workload) {
  const base = baseUrl.replace(/\/+$/, "");
  return () => executeFetch(fetch, `${base}${workload.path}`, workload);
}

function validateTimedResponse(workload, res) {
  // Cheap checks during timing; full parity check happens once before timing.
  if (res.status !== 200) {
    throw new Error(`${workload.name}: timed request returned status ${res.status}`);
  }
  if (!res.serverTiming) {
    throw new Error(`${workload.name}: timed request missing server-timing`);
  }
  if (workload.expectedBytes) {
    const expected = workload.expectedBytes;
    if (res.bytes.byteLength !== expected.byteLength) {
      throw new Error(
        `${workload.name}: timed request length mismatch ${res.bytes.byteLength} != ${expected.byteLength}`,
      );
    }
    if (expected.byteLength > 0) {
      const last = expected.byteLength - 1;
      if (res.bytes[0] !== expected[0] || res.bytes[last] !== expected[last]) {
        throw new Error(`${workload.name}: timed request payload corruption`);
      }
    }
  }
}

async function measureBatch({ workload, requestFn, count, concurrency }) {
  let next = 0;
  const latencies = [];
  const handlerLatencies = [];
  const startedAt = performance.now();
  const parallel = Math.max(1, Math.min(concurrency, count));
  const runners = Array.from({ length: parallel }, async () => {
    while (true) {
      const index = next++;
      if (index >= count) break;
      const start = performance.now();
      const res = await requestFn(index);
      const elapsed = performance.now() - start;
      validateTimedResponse(workload, res);
      latencies.push(elapsed);
      if (typeof res.handlerMs === "number" && Number.isFinite(res.handlerMs)) {
        handlerLatencies.push(res.handlerMs);
      }
    }
  });
  await Promise.all(runners);
  const totalMs = performance.now() - startedAt;
  return { latencies, handlerLatencies, totalMs };
}

async function seedAndVerifyKvLocal(baseUrl) {
  const base = baseUrl.replace(/\/+$/, "");
  const putWorkload = {
    method: "PUT",
    path: `/kv/${KV_KEY}`,
    headers: { "content-type": "text/plain; charset=utf-8" },
    body: KV_VALUE,
  };
  const putRes = await executeFetch(
    (url, init) => fetch(url, init),
    `${base}${putWorkload.path}`,
    putWorkload,
  );
  commonResponseCheck("kv-seed-put", putRes);
  must(
    putRes.contentType === "text/plain; charset=utf-8",
    "kv-seed-put: unexpected content-type",
  );
  must(decoder.decode(putRes.bytes) === "OK", "kv-seed-put: expected OK");
}

async function seedAndVerifyKvLive(url) {
  const base = url.replace(/\/+$/, "");
  const putWorkload = {
    method: "PUT",
    path: `/kv/${KV_KEY}`,
    headers: { "content-type": "text/plain; charset=utf-8" },
    body: KV_VALUE,
  };
  const putRes = await executeFetch(
    (u, init) => fetch(u, init),
    `${base}${putWorkload.path}`,
    putWorkload,
  );
  if (putRes.status !== 200) {
    return { ok: false, reason: `PUT returned ${putRes.status}` };
  }
  if (decoder.decode(putRes.bytes) !== "OK") {
    return { ok: false, reason: "PUT body mismatch" };
  }
  const getWorkload = WORKLOADS.find((w) => w.name === "kv");
  const getRes = await executeFetch(
    (u, init) => fetch(u, init),
    `${base}${getWorkload.path}`,
    getWorkload,
  );
  try {
    getWorkload.validate(getRes);
  } catch (err) {
    return { ok: false, reason: err.message };
  }
  return { ok: true };
}

function envInfo() {
  let miniflareVersion = "unknown";
  try {
    const pkg = JSON.parse(
      fs.readFileSync(path.join(ROOT, "node_modules/miniflare/package.json"), "utf8"),
    );
    miniflareVersion = pkg.version;
  } catch {
    // ignore
  }
  return {
    platform: `${process.platform}-${process.arch}`,
    node: process.version,
    moon: moonVersion(),
    miniflare: miniflareVersion,
  };
}

function loadReference() {
  const raw = JSON.parse(fs.readFileSync(REFERENCE_PATH, "utf8"));
  return {
    label: `External Reference (sebastienros/SharpFlare, darwin-arm64)`,
    source: "benchmarks/sharpflare-reference.json",
    timestamp: raw.timestamp,
    environment: raw.environment,
    runtimes: {
      "net10.0-netwasm": raw.runtimes.csharp,
      "net12.0-wasi": raw.runtimes.csharpWasi,
      "workers-rs": raw.runtimes.rust,
    },
  };
}

function verificationRecord(workload, resultsWithRuntimes) {
  const canonicals = resultsWithRuntimes.map((entry) => entry.validation.canonical);
  const first = canonicals[0];
  for (let i = 1; i < canonicals.length; i++) {
    if (canonicals[i] !== first) {
      throw new Error(
        `${workload.name}: output parity mismatch between ${resultsWithRuntimes[0].name} and ${resultsWithRuntimes[i].name}`,
      );
    }
  }
  const record = {
    parity: true,
    workers: resultsWithRuntimes.map((entry) => entry.name),
    checksum: sha256(first),
  };
  const runtimes = {};
  let hasRuntime = false;
  for (const entry of resultsWithRuntimes) {
    if (entry.validation.runtime !== undefined) {
      runtimes[entry.name] = entry.validation.runtime;
      hasRuntime = true;
    }
  }
  if (hasRuntime) record.runtimeTags = runtimes;
  return record;
}

async function verifyLocally(workers, localRuntimes) {
  const verification = { allPassed: false, workloads: {} };
  for (const workload of WORKLOADS) {
    const entries = [];
    for (const worker of workers) {
      const baseUrl = localRuntimes[worker.name].url;
      const req = makeLocalRequestFn(baseUrl, workload);
      const res = await req();
      const validation = workload.validate(res);
      entries.push({ name: worker.name, validation });
    }
    verification.workloads[workload.name] = verificationRecord(workload, entries);
  }
  verification.allPassed = true;
  return verification;
}

async function measureColdStarts(workers, runs, { useWranglerServer = false } = {}) {
  const samples = Object.fromEntries(workers.map((w) => [w.name, []]));
  for (let run = 0; run < runs; run++) {
    for (const worker of rotate(workers, run)) {
      const start = performance.now();
      if (useWranglerServer || worker.useWranglerWorkerd) {
        const { mf, url } = await createWranglerWorkerServer(worker);
        try {
          const res = await fetch(`${url}/plaintext`);
          const body = await res.text();
          if (res.status !== 200 || body !== "Hello, World!") {
            throw new Error(`cold start ${worker.name}: unexpected ${res.status} ${body}`);
          }
          const elapsed = performance.now() - start;
          samples[worker.name].push(elapsed);
        } finally {
          await mf.dispose();
        }
      } else {
        const mf = createMiniflare(worker);
        try {
          const res = await mf.dispatchFetch("http://localhost/plaintext");
          const body = await res.text();
          if (res.status !== 200 || body !== "Hello, World!") {
            throw new Error(`cold start ${worker.name}: unexpected ${res.status} ${body}`);
          }
          const elapsed = performance.now() - start;
          samples[worker.name].push(elapsed);
        } finally {
          await mf.dispose();
        }
      }
    }
  }
  return Object.fromEntries(
    workers.map((worker) => [
      worker.name,
      { runs, firstRequestMs: summarize(samples[worker.name]) },
    ]),
  );
}

async function runLocalBenchmark(args) {
  const quick = Boolean(args.quick);
  const rounds = args.rounds ?? (quick ? 1 : 3);
  const coldRuns = args.coldRuns ?? (quick ? 2 : 5);
  const warmup = quick ? 1 : 64;

  console.log(`[bench] building workers (quick=${quick}, emitDist=${Boolean(args.emitDist)})`);
  const workers = await buildWorkers({
    emitDist: Boolean(args.emitDist),
    includeRust: !quick,
    includeSharpFlare: !quick && Boolean(process.env.SHARPFLARE_DIR),
  });
  const useWranglerAll = workers.some(
    (w) => w.useWranglerWorkerd || w.name === "rust" || w.name.startsWith("sharpflare-"),
  );
  if (useWranglerAll) {
    // Run ALL workers on the exact same Wrangler workerd 1.20261210.1 engine for strict apples-to-apples parity.
    for (const w of workers) w.useWranglerWorkerd = true;
  }
  for (const worker of workers) {
    console.log(
      `[bench] ${worker.name}: js=${worker.bundle.jsRawKb}KB (${worker.bundle.jsGzipKb}KB gz)` +
        (worker.usesWasm
          ? ` wasm=${worker.bundle.wasmRawKb}KB (${worker.bundle.wasmGzipKb}KB gz)`
          : ""),
    );
  }

  console.log(`[bench] cold starts: ${coldRuns} fresh Miniflare runs per worker`);
  const coldStart = await measureColdStarts(workers, coldRuns);

  const localRuntimes = {};
  for (const worker of workers) {
    localRuntimes[worker.name] = await createMiniflareWithDirectUrl(worker);
  }

  try {
    for (const worker of workers) {
      await seedAndVerifyKvLocal(localRuntimes[worker.name].url);
    }

    console.log("[bench] verifying exact output parity before timing");
    const verification = await verifyLocally(workers, localRuntimes);

    console.log("[bench] warmup requests (discarded)");
    for (const workload of WORKLOADS) {
      for (const worker of workers) {
        const req = makeLocalRequestFn(localRuntimes[worker.name].url, workload);
        await measureBatch({
          workload,
          requestFn: req,
          count: warmup,
          concurrency: Math.min(workload.concurrency, warmup),
        });
      }
    }

    const runtimeWorkloads = Object.fromEntries(
      workers.map((worker) => [worker.name, {}]),
    );
    const accumulators = Object.fromEntries(
      workers.map((worker) => [
        worker.name,
        Object.fromEntries(
          WORKLOADS.map((workload) => [
            workload.name,
            { latencies: [], handlerLatencies: [], totalMs: 0, requests: 0 },
          ]),
        ),
      ]),
    );

    console.log(
      `[bench] timing workloads: ${rounds} interleaved round(s), warmup=${warmup}`,
    );
    for (let round = 0; round < rounds; round++) {
      const workloadOrder = rotate(WORKLOADS, round);
      for (let wi = 0; wi < workloadOrder.length; wi++) {
        const workload = workloadOrder[wi];
        const totalRequests = quick ? workload.quickRequests : workload.fullRequests;
        const perRound = Math.max(1, Math.round(totalRequests / rounds));
        const orderedWorkers = rotate(workers, round + wi);
        for (const worker of orderedWorkers) {
          const requestFn = makeLocalRequestFn(localRuntimes[worker.name].url, workload);
          const batch = await measureBatch({
            workload,
            requestFn,
            count: perRound,
            concurrency: workload.concurrency,
          });
          const acc = accumulators[worker.name][workload.name];
          acc.latencies.push(...batch.latencies);
          acc.handlerLatencies.push(...batch.handlerLatencies);
          acc.totalMs += batch.totalMs;
          acc.requests += perRound;
        }
      }
    }

    for (const worker of workers) {
      for (const workload of WORKLOADS) {
        const acc = accumulators[worker.name][workload.name];
        const verificationInfo = verification.workloads[workload.name];
        const latencyMs = summarize(acc.latencies);
        const handlerMs = summarize(acc.handlerLatencies);
        runtimeWorkloads[worker.name][workload.name] = {
          requests: acc.requests,
          concurrency: workload.concurrency,
          rounds,
          rps: round(acc.requests / (acc.totalMs / 1000), 1),
          latencyMs,
          handlerMs: handlerMs || {
            mean: 0,
            p50: 0,
            p95: 0,
            p99: 0,
            min: 0,
            max: 0,
          },
          checksum: verificationInfo.checksum,
        };
      }
    }

    const results = {
      mode: "local",
      timestamp: new Date().toISOString(),
      environment: envInfo(),
      config: {
        quick,
        rounds,
        coldRuns,
        warmup,
        requestsPerWorkload: Object.fromEntries(
          WORKLOADS.map((workload) => [
            workload.name,
            quick ? workload.quickRequests : workload.fullRequests,
          ]),
        ),
        concurrency: Object.fromEntries(
          WORKLOADS.map((workload) => [workload.name, workload.concurrency]),
        ),
      },
      verification,
      runtimes: Object.fromEntries(
        workers.map((worker) => [
          worker.name,
          {
            name: worker.label,
            target: worker.target,
            bundle: worker.bundle,
            coldStart: coldStart[worker.name],
            workloads: runtimeWorkloads[worker.name],
          },
        ]),
      ),
      externalReference: loadReference(),
    };

    fs.writeFileSync(RESULTS_PATH, `${JSON.stringify(results, null, 2)}\n`);
    console.log(`[bench] wrote ${path.relative(ROOT, RESULTS_PATH)}`);
    if (args.emitDist) {
      console.log(`[bench] emitted deployable bundles under ${path.relative(ROOT, DIST_ROOT)}`);
    }
    return results;
  } finally {
    for (const worker of workers) {
      await localRuntimes[worker.name].mf.dispose();
    }
  }
}

const LIVE_RUNTIME_LABELS = {
  typescript: "TypeScript (V8 JS)",
  "moonbit-js": "MoonBit (JS)",
  "moonbit-wasm-gc": "MoonBit (WasmGC)",
  "moonbit-wasm": "MoonBit (Wasm)",
};

async function runLiveBenchmark(args) {
  if (!args.urls) {
    throw new Error("--mode live requires --urls '<json map of runtime name to URL>'");
  }
  let urlMap;
  try {
    urlMap = JSON.parse(args.urls);
  } catch (err) {
    throw new Error(`Invalid --urls JSON: ${err.message}`);
  }
  const preferredOrder = [
    "typescript",
    "moonbit-js",
    "moonbit-wasm-gc",
    "moonbit-wasm",
  ];
  const names = Object.keys(urlMap);
  if (names.length === 0) throw new Error("--urls must contain at least one runtime URL");
  const orderedNames = [
    ...preferredOrder.filter((name) => names.includes(name)),
    ...names.filter((name) => !preferredOrder.includes(name)),
  ];
  const workers = orderedNames.map((name) => {
    const url = String(urlMap[name]);
    if (!/^https?:\/\//.test(url)) {
      throw new Error(`Invalid URL for ${name}: ${url}`);
    }
    return {
      name,
      label: LIVE_RUNTIME_LABELS[name] || name,
      url,
    };
  });

  const quick = Boolean(args.quick);
  const rounds = args.rounds ?? (quick ? 1 : 2);
  const totalRequests = args.requests ?? (quick ? 16 : 120);
  const warmup = quick ? 1 : 2;
  const kvStatus = Object.fromEntries(workers.map((w) => [w.name, { ok: true }]));

  console.log(`[bench] live mode: ${workers.map((w) => w.name).join(", ")}`);
  for (const worker of workers) {
    const seeded = await seedAndVerifyKvLive(worker.url);
    kvStatus[worker.name] = seeded;
    if (!seeded.ok) {
      console.warn(`[bench] skipping KV for ${worker.name}: ${seeded.reason}`);
    }
  }

  const liveWorkloads = WORKLOADS.filter(
    (workload) =>
      workload.name !== "kv" || workers.some((worker) => kvStatus[worker.name].ok),
  );

  const verification = { allPassed: false, workloads: {} };
  const runtimeWorkloads = Object.fromEntries(workers.map((w) => [w.name, {}]));

  try {
    console.log("[bench] live verification requests");
    for (const workload of WORKLOADS) {
      if (workload.name === "kv") {
        const available = workers.filter((w) => kvStatus[w.name].ok);
        if (available.length === 0) {
          verification.workloads.kv = {
            parity: false,
            skipped: true,
            reason: "KV binding unavailable on all live workers",
          };
          continue;
        }
        const entries = [];
        for (const worker of available) {
          const res = await makeLiveRequestFn(worker.url, workload)();
          const validation = workload.validate(res);
          entries.push({ name: worker.name, validation });
        }
        verification.workloads.kv = verificationRecord(workload, entries);
        if (available.length < workers.length) {
          verification.workloads.kv.skippedWorkers = workers
            .filter((w) => !kvStatus[w.name].ok)
            .map((w) => w.name);
        }
        continue;
      }
      const entries = [];
      for (const worker of workers) {
        const res = await makeLiveRequestFn(worker.url, workload)();
        const validation = workload.validate(res);
        entries.push({ name: worker.name, validation });
      }
      verification.workloads[workload.name] = verificationRecord(workload, entries);
    }
    verification.allPassed = true;

    console.log("[bench] live warmup requests");
    for (const workload of liveWorkloads) {
      for (const worker of workers) {
        if (workload.name === "kv" && !kvStatus[worker.name].ok) continue;
        const req = makeLiveRequestFn(worker.url, workload);
        for (let i = 0; i < warmup; i++) {
          const res = await req();
          workload.validate(res);
        }
      }
    }

    const accumulators = Object.fromEntries(
      workers.map((worker) => [
        worker.name,
        Object.fromEntries(
          liveWorkloads.map((workload) => [
            workload.name,
            { latencies: [], handlerLatencies: [], totalMs: 0, requests: 0 },
          ]),
        ),
      ]),
    );

    console.log(`[bench] live timing: ${rounds} round(s), ~${totalRequests} requests/workload`);
    for (let round = 0; round < rounds; round++) {
      const workloadOrder = rotate(liveWorkloads, round);
      for (let wi = 0; wi < workloadOrder.length; wi++) {
        const workload = workloadOrder[wi];
        const perRound = Math.max(1, Math.round(totalRequests / rounds));
        const orderedWorkers = rotate(workers, round + wi);
        for (const worker of orderedWorkers) {
          if (workload.name === "kv" && !kvStatus[worker.name].ok) continue;
          const requestFn = makeLiveRequestFn(worker.url, workload);
          const batch = await measureBatch({
            workload,
            requestFn,
            count: perRound,
            concurrency: workload.concurrency,
          });
          const acc = accumulators[worker.name][workload.name];
          acc.latencies.push(...batch.latencies);
          acc.handlerLatencies.push(...batch.handlerLatencies);
          acc.totalMs += batch.totalMs;
          acc.requests += perRound;
        }
      }
    }

    for (const worker of workers) {
      for (const workload of liveWorkloads) {
        if (workload.name === "kv" && !kvStatus[worker.name].ok) continue;
        const acc = accumulators[worker.name][workload.name];
        const verificationInfo = verification.workloads[workload.name];
        const handlerMs = summarize(acc.handlerLatencies);
        runtimeWorkloads[worker.name][workload.name] = {
          requests: acc.requests,
          concurrency: workload.concurrency,
          rounds,
          rps: round(acc.requests / (acc.totalMs / 1000), 1),
          latencyMs: summarize(acc.latencies),
          handlerMs: handlerMs || {
            mean: 0,
            p50: 0,
            p95: 0,
            p99: 0,
            min: 0,
            max: 0,
          },
          checksum: verificationInfo.checksum,
        };
      }
    }

    const results = {
      mode: "live",
      timestamp: new Date().toISOString(),
      environment: envInfo(),
      config: {
        quick,
        rounds,
        warmup,
        requestsPerWorkload: totalRequests,
        concurrency: Object.fromEntries(
          liveWorkloads.map((workload) => [workload.name, workload.concurrency]),
        ),
      },
      urls: Object.fromEntries(workers.map((w) => [w.name, w.url])),
      kvStatus,
      verification,
      runtimes: Object.fromEntries(
        workers.map((worker) => [
          worker.name,
          {
            name: worker.label,
            url: worker.url,
            kvStatus: kvStatus[worker.name],
            workloads: runtimeWorkloads[worker.name],
          },
        ]),
      ),
      externalReference: loadReference(),
    };

    fs.writeFileSync(LIVE_RESULTS_PATH, `${JSON.stringify(results, null, 2)}\n`);
    console.log(`[bench] wrote ${path.relative(ROOT, LIVE_RESULTS_PATH)}`);
    return results;
  } catch (err) {
    throw err;
  }
}

function formatNum(value, digits = 1) {
  if (typeof value !== "number" || !Number.isFinite(value)) return "n/a";
  return value.toFixed(digits);
}

function formatLatency(value) {
  return formatNum(value, 3);
}

function readJsonIfExists(filePath) {
  if (!fs.existsSync(filePath)) return null;
  try {
    return JSON.parse(fs.readFileSync(filePath, "utf8"));
  } catch {
    return null;
  }
}

function renderLocalSection(local) {
  const lines = [];
  lines.push("## Local workerd (Miniflare) Results");
  lines.push("");
  if (!local) {
    lines.push("_No local results recorded yet. Run `node benchmarks/run-bench.mjs`._");
    lines.push("");
    return lines;
  }
  const { config, environment, verification, runtimes } = local;
  const runtimeNames = Object.keys(runtimes);
  lines.push(`Recorded: ${local.timestamp}  `);
  lines.push(
    `Environment: ${environment.platform}, Node ${environment.node}, MoonBit ${environment.moon}, Miniflare ${environment.miniflare}  `,
  );
  lines.push(
    `Config: ${config.quick ? "quick" : "full"}, ${config.rounds} interleaved round(s), cold-start runs=${config.coldRuns}, warmup=${config.warmup}  `,
  );
  lines.push(
    `Verification: ${
      verification && verification.allPassed
        ? "all workers produced matching canonical output on every workload before timing"
        : "FAILED"
    }`,
  );
  lines.push("");

  lines.push("### Bundle Size");
  lines.push("");
  lines.push(
    "| Runtime | JS raw KB | JS gzip KB | Wasm raw KB | Wasm gzip KB | Total raw KB | Total gzip KB |",
  );
  lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const name of runtimeNames) {
    const b = runtimes[name].bundle;
    lines.push(
      `| ${runtimes[name].name} | ${formatNum(b.jsRawKb, 2)} | ${formatNum(b.jsGzipKb, 2)} | ${formatNum(b.wasmRawKb, 2)} | ${formatNum(b.wasmGzipKb, 2)} | ${formatNum(b.totalRawKb, 2)} | ${formatNum(b.totalGzipKb, 2)} |`,
    );
  }
  lines.push("");
  lines.push(
    "_Bundle size is exact, gzipped at level 9; total gzip KB is JS gzip + Wasm gzip and is the number that counts against Cloudflare's Worker size limit (3 MB Free / 10 MB Paid)._",
  );
  lines.push("");

  lines.push("### Cold Start (Fresh Miniflare, Time to First `/plaintext`)");
  lines.push("");
  lines.push("| Runtime | Runs | Mean ms | p50 ms | p95 ms | Min ms | Max ms |");
  lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const name of runtimeNames) {
    const cold = runtimes[name].coldStart;
    const s = cold.firstRequestMs;
    lines.push(
      `| ${runtimes[name].name} | ${cold.runs} | ${formatLatency(s.mean)} | ${formatLatency(s.p50)} | ${formatLatency(s.p95)} | ${formatLatency(s.min)} | ${formatLatency(s.max)} |`,
    );
  }
  lines.push("");

  lines.push("### Workloads (Interleaved, Warmup Discarded)");
  lines.push("");
  lines.push(
    "| Workload | Runtime | Conc. | Requests | RPS | Mean ms | p50 ms | p95 ms | p99 ms | Handler p50 ms |",
  );
  lines.push("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const workload of WORKLOADS) {
    for (const name of runtimeNames) {
      const w = runtimes[name].workloads[workload.name];
      if (!w) continue;
      lines.push(
        `| ${workload.label} | ${runtimes[name].name} | ${w.concurrency} | ${w.requests} | ${formatNum(w.rps, 1)} | ${formatLatency(w.latencyMs.mean)} | ${formatLatency(w.latencyMs.p50)} | ${formatLatency(w.latencyMs.p95)} | ${formatLatency(w.latencyMs.p99)} | ${formatLatency(w.handlerMs.p50)} |`,
      );
    }
  }
  lines.push("");

  const baseline = runtimes.typescript;
  if (baseline) {
    lines.push("### Speedup Ratios vs TypeScript");
    lines.push("");
    lines.push(
      "RPS ratio (Runtime RPS / TypeScript RPS); **> 1.00x means faster than TypeScript**.",
    );
    lines.push("");
    const header = ["Runtime", ...WORKLOADS.map((w) => w.label)].join(" | ");
    lines.push(`| ${header} |`);
    lines.push(`| --- | ${WORKLOADS.map(() => "---:").join(" | ")} |`);
    for (const name of runtimeNames) {
      const cells = [runtimes[name].name];
      for (const workload of WORKLOADS) {
        const w = runtimes[name].workloads[workload.name];
        const baseW = baseline.workloads[workload.name];
        if (!w || !baseW || !baseW.rps) {
          cells.push("n/a");
        } else {
          cells.push(`${formatNum(w.rps / baseW.rps, 2)}x`);
        }
      }
      lines.push(`| ${cells.join(" | ")} |`);
    }
    lines.push("");
  }

  if (verification && verification.workloads) {
    lines.push("### Output Parity / Checksums");
    lines.push("");
    lines.push("| Workload | Checksum (SHA-256, first 16 hex) | Runtime tags |");
    lines.push("| --- | --- | --- |");
    for (const workload of WORKLOADS) {
      const v = verification.workloads[workload.name];
      if (!v) continue;
      const tags = v.runtimeTags
        ? Object.entries(v.runtimeTags)
            .map(([name, tag]) => `${name}=${tag}`)
            .join(", ")
        : "—";
      lines.push(
        `| ${workload.label} | \`${v.checksum.slice(0, 16)}\` | ${tags} |`,
      );
    }
    lines.push("");
  }
  return lines;
}

function renderReferenceSection(reference) {
  const lines = [];
  lines.push("## External Reference (`sebastienros/SharpFlare`, darwin-arm64)");
  lines.push("");
  if (!reference) {
    lines.push("_Reference data unavailable._");
    lines.push("");
    return lines;
  }
  lines.push("> **External Reference only — not measured in this run.**");
  lines.push(
    `> Source: \`${reference.source}\` (recorded ${reference.timestamp}, platform ${reference.environment.platform}, Node ${reference.environment.node}, Wrangler ${reference.environment.wrangler}, dotnet ${reference.environment.dotnet}, ${reference.environment.rustc}).`,
  );
  lines.push("");
  lines.push(
    "| Runtime | Bundle gzip KB | Cold p50 ms | plaintext RPS | json RPS | compute100k RPS | kvRead RPS |",
  );
  lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: |");
  const labels = [
    ["net10.0-netwasm", "SharpFlare (net10.0-netwasm)"],
    ["net12.0-wasi", "SharpFlare (net12.0-wasi)"],
    ["workers-rs", "Rust (workers-rs)"],
  ];
  for (const [key, label] of labels) {
    const rt = reference.runtimes[key];
    if (!rt) continue;
    const cold = rt.coldStart.firstRequestMs;
    const workloads = rt.workloads;
    lines.push(
      `| ${label} | ${formatNum(rt.bundle.totalGzipKb, 1)} | ${formatLatency(cold.p50)} | ${formatNum(workloads.plaintext?.rps, 1)} | ${formatNum(workloads.json?.rps, 1)} | ${formatNum(workloads.compute100k?.rps, 1)} | ${formatNum(workloads.kvRead?.rps, 1)} |`,
    );
  }
  lines.push("");
  return lines;
}

function renderLiveSection(live) {
  const lines = [];
  lines.push("## Live Cloudflare Workers Results");
  lines.push("");
  if (!live) {
    lines.push(
      "_No live results recorded yet. Run `node benchmarks/run-bench.mjs --mode live --urls '<json>'` after deploying with `--emit-dist`._",
    );
    lines.push("");
    return lines;
  }
  const { config, runtimes, verification, timestamp } = live;
  lines.push(`Recorded: ${timestamp}  `);
  lines.push(
    `Config: ${config.quick ? "quick" : "full"}, ${config.rounds} round(s), ~${config.requestsPerWorkload} requests/workload  `,
  );
  lines.push(
    `Verification: ${
      verification && verification.allPassed
        ? "all available workers produced matching output checksums before timing"
        : "FAILED"
    }`,
  );
  lines.push("");
  const runtimeNames = Object.keys(runtimes);
  lines.push(
    "| Workload | Runtime | Conc. | Requests | RPS | Mean ms | p50 ms | p95 ms | p99 ms | Handler p50 ms |",
  );
  lines.push("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const workload of WORKLOADS) {
    for (const name of runtimeNames) {
      const rt = runtimes[name];
      const w = rt.workloads[workload.name];
      if (!w) {
        if (workload.name === "kv") {
          const reason =
            rt.kvStatus && !rt.kvStatus.ok ? rt.kvStatus.reason : "skipped";
          lines.push(
            `| ${workload.label} | ${rt.name} | — | skipped | — | — | — | — | — | ${reason} |`,
          );
        }
        continue;
      }
      lines.push(
        `| ${workload.label} | ${rt.name} | ${w.concurrency} | ${w.requests} | ${formatNum(w.rps, 1)} | ${formatLatency(w.latencyMs.mean)} | ${formatLatency(w.latencyMs.p50)} | ${formatLatency(w.latencyMs.p95)} | ${formatLatency(w.latencyMs.p99)} | ${formatLatency(w.handlerMs.p50)} |`,
      );
    }
  }
  lines.push("");
  if (live.urls) {
    lines.push("Deployed endpoints:");
    lines.push("");
    for (const name of runtimeNames) {
      const url = live.urls[name];
      if (url) lines.push(`- **${runtimes[name].name}**: \`${url}\``);
    }
    lines.push("");
  }
  return lines;
}

function writeReport({ local, live, reference }) {
  const lines = [];
  lines.push("# MoonFlare Benchmark Results");
  lines.push("");
  lines.push(
    "This report is generated by `benchmarks/run-bench.mjs`. Same-run measurements and external reference data are kept in separate sections and are never mixed silently.",
  );
  lines.push("");
  lines.push("## Methodology Notes");
  lines.push("");
  lines.push(
    "- The **same** MoonBit benchmark worker is compiled to `js`, `wasm-gc`, and `wasm`; all three use the same `runtime-js` shim and expose identical route behavior to the TypeScript baseline.",
  );
  lines.push(
    "- Local benchmarks run in Miniflare (`workerd`) against each worker's direct workerd socket with one instance per runtime, discarding warmup requests first (keep-alive HTTP avoids Miniflare `dispatchFetch()` per-request connection resets).",
  );
  lines.push(
    "- Every workload is verified for exact canonical output parity (JSON `runtime` tag excluded from parity, compared separately) before timing begins. K/V values, Markdown HTML, and echo payloads are checked byte-for-byte.",
  );
  const localRounds = local?.config?.rounds;
  const roundSummary =
    typeof localRounds === "number"
      ? `; this run used ${localRounds} ${localRounds === 1 ? "round" : "rounds"}`
      : "";
  lines.push(
    `- Full local runs execute 3 interleaved rounds with worker order rotated each round to reduce drift (quick smoke runs use 1 round${roundSummary}); I/O workloads use concurrency 16 and CPU-bound workloads use concurrency 8.`,
  );
  lines.push(
    "- Cold start spawns a fresh Miniflare instance per run and measures wall-clock time to the first `GET /plaintext` response.",
  );
  lines.push(
    "- Bundle size is measured from the minified worker module (`worker.mjs`) plus `.wasm` for Wasm targets; gzip uses level 9.",
  );
  lines.push(
    "- Live benchmarks hit deployed Cloudflare Workers URLs over HTTP with the same verification and interleaving, measuring wall-clock client latency plus `server-timing` handler latency.",
  );
  lines.push("");
  lines.push(...renderLocalSection(local));
  lines.push(...renderLiveSection(live));
  const hasSameRunSharpFlare = Boolean(
    local?.runtimes?.["sharpflare-netwasm"] && local?.runtimes?.["sharpflare-wasi"],
  );
  if (!hasSameRunSharpFlare) {
    lines.push(...renderReferenceSection(reference));
  }
  fs.writeFileSync(REPORT_PATH, `${lines.join("\n").trimEnd()}\n`);
  console.log(`[bench] wrote ${path.relative(ROOT, REPORT_PATH)}`);
}

function parseArgs(argv) {
  const args = {
    mode: "local",
    quick: false,
    emitDist: false,
    coldRuns: null,
    urls: null,
    requests: null,
    rounds: null,
  };
  const readValue = (i, flag) => {
    if (i + 1 >= argv.length) throw new Error(`${flag} requires a value`);
    return argv[i + 1];
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--quick") {
      args.quick = true;
    } else if (arg === "--emit-dist") {
      args.emitDist = true;
    } else if (arg === "--mode") {
      args.mode = readValue(i, arg);
      i++;
    } else if (arg.startsWith("--mode=")) {
      args.mode = arg.slice("--mode=".length);
    } else if (arg === "--urls") {
      args.urls = readValue(i, arg);
      i++;
    } else if (arg.startsWith("--urls=")) {
      args.urls = arg.slice("--urls=".length);
    } else if (arg === "--cold-runs") {
      args.coldRuns = Number.parseInt(readValue(i, arg), 10);
      i++;
    } else if (arg.startsWith("--cold-runs=")) {
      args.coldRuns = Number.parseInt(arg.slice("--cold-runs=".length), 10);
    } else if (arg === "--requests") {
      args.requests = Number.parseInt(readValue(i, arg), 10);
      i++;
    } else if (arg.startsWith("--requests=")) {
      args.requests = Number.parseInt(arg.slice("--requests=".length), 10);
    } else if (arg === "--rounds") {
      args.rounds = Number.parseInt(readValue(i, arg), 10);
      i++;
    } else if (arg.startsWith("--rounds=")) {
      args.rounds = Number.parseInt(arg.slice("--rounds=".length), 10);
    } else if (arg === "--help" || arg === "-h") {
      console.log(
        "Usage: node benchmarks/run-bench.mjs [--mode local|live] [--quick] [--emit-dist] [--cold-runs N] [--rounds N] [--requests N] [--urls JSON]",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  if (args.mode !== "local" && args.mode !== "live") {
    throw new Error(`Unsupported --mode "${args.mode}" (expected local or live)`);
  }
  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const reference = loadReference();
  if (args.mode === "local") {
    await runLocalBenchmark(args);
    const local = readJsonIfExists(RESULTS_PATH);
    const live = readJsonIfExists(LIVE_RESULTS_PATH);
    writeReport({ local, live, reference });
  } else {
    await runLiveBenchmark(args);
    const local = readJsonIfExists(RESULTS_PATH);
    const live = readJsonIfExists(LIVE_RESULTS_PATH);
    writeReport({ local, live, reference });
  }
}

if (
  process.argv[1] &&
  path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname)
) {
  main().catch((err) => {
    console.error(`[bench] failed: ${err && err.stack ? err.stack : err}`);
    process.exit(1);
  });
}

export {
  ECHO_0B,
  ECHO_1KB,
  ECHO_64KB,
  ECHO_BINARY,
  JSON_REQUEST_BODY,
  KV_KEY,
  KV_VALUE,
  MARKDOWN_DOC,
  WORKLOADS,
};
