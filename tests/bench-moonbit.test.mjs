import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  buildWorkers,
  createMiniflareWithDirectUrl,
} from "../benchmarks/moonbit-worker/build.mjs";
import { MARKDOWN_DOC } from "../benchmarks/run-bench.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(__dirname, "..");

let workers;
let miniflares;

const decoder = new TextDecoder();
const encoder = new TextEncoder();

function expectServerTiming(response) {
  const value = response.headers.get("server-timing");
  expect(value).toBeTruthy();
  expect(value).toMatch(/^handler;dur=\d+(?:\.\d+)?$/);
}

function cloneBytes(bytes) {
  return bytes instanceof Uint8Array ? bytes.slice() : bytes;
}

async function requestAll(pathname, init = {}) {
  const responses = [];
  for (const worker of workers) {
    const requestInit = {
      method: init.method || "GET",
      headers: { ...(init.headers || {}) },
    };
    if (init.body !== undefined) {
      requestInit.body = cloneBytes(init.body);
    }
    const response = await fetch(
      `${miniflares[worker.name].url}${pathname}`,
      requestInit,
    );
    const bytes = new Uint8Array(await response.arrayBuffer());
    responses.push({
      name: worker.name,
      status: response.status,
      contentType: response.headers.get("content-type"),
      serverTiming: response.headers.get("server-timing"),
      bytes,
    });
  }
  return responses;
}

function assertExactParity(responses, expectedStatus = 200) {
  expect(responses).toHaveLength(4);
  const baseline = responses[0];
  for (const response of responses) {
    expect(response.serverTiming, `${response.name} server-timing`).toMatch(
      /^handler;dur=\d+(?:\.\d+)?$/,
    );
    expect(response.status, `${response.name} status`).toBe(expectedStatus);
    expect(response.contentType, `${response.name} content-type`).toBe(
      baseline.contentType,
    );
    expect(response.bytes.byteLength, `${response.name} body length`).toBe(
      baseline.bytes.byteLength,
    );
    expect(Buffer.compare(response.bytes, baseline.bytes), `${response.name} body`).toBe(0);
  }
  return baseline;
}

beforeAll(async () => {
  workers = await buildWorkers();
  expect(workers.map((worker) => worker.name)).toEqual([
    "typescript",
    "moonbit-js",
    "moonbit-wasm-gc",
    "moonbit-wasm",
  ]);
  miniflares = {};
  for (const worker of workers) {
    // RUNTIME_NAME="typescript" forces byte-for-byte parity with the TS
    // baseline, whose runtime field is always "typescript".
    miniflares[worker.name] = await createMiniflareWithDirectUrl(worker, {
      bindings: { RUNTIME_NAME: "typescript" },
    });
  }
}, 240000);

afterAll(async () => {
  if (miniflares) {
    for (const entry of Object.values(miniflares)) {
      await entry.mf.dispose();
    }
  }
}, 60000);

describe("MoonBit benchmark worker parity (js, wasm-gc, wasm, typescript)", () => {
  it("GET /plaintext matches across all 4 workers", async () => {
    const responses = await requestAll("/plaintext");
    const baseline = assertExactParity(responses);
    expect(baseline.contentType).toBe("text/plain; charset=utf-8");
    expect(decoder.decode(baseline.bytes)).toBe("Hello, World!");
  }, 30000);

  it("POST /json matches across all 4 workers", async () => {
    const message = "Hello MoonFlare benchmarking payload!";
    const values = Array.from({ length: 50 }, (_, i) => i + 1);
    const payload = JSON.stringify({ id: 42, message, values });
    const responses = await requestAll("/json", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: payload,
    });
    const baseline = assertExactParity(responses);
    expect(baseline.contentType).toBe("application/json; charset=utf-8");
    const expected = {
      id: 42,
      reversed: Array.from(message).reverse().join(""),
      sum: values.reduce((acc, v) => acc + v, 0),
      count: values.length,
      runtime: "typescript",
    };
    expect(decoder.decode(baseline.bytes)).toBe(JSON.stringify(expected));
  }, 30000);

  it("GET /compute?n=100000 matches across all 4 workers", async () => {
    const responses = await requestAll("/compute?n=100000");
    const baseline = assertExactParity(responses);
    expect(baseline.contentType).toBe("application/json; charset=utf-8");
    expect(JSON.parse(decoder.decode(baseline.bytes))).toEqual({
      limit: 100000,
      count: 9592,
      sum: 454396537,
      runtime: "typescript",
    });

    const defaultResponses = await requestAll("/compute");
    const defaultBaseline = assertExactParity(defaultResponses);
    expect(JSON.parse(decoder.decode(defaultBaseline.bytes))).toEqual({
      limit: 50000,
      count: 5133,
      sum: 121013308,
      runtime: "typescript",
    });
  }, 30000);

  it("PUT and GET /kv/:key match across all 4 workers", async () => {
    const value = "kv-parity-value-✓-42";
    const putResponses = await requestAll("/kv/parity-key", {
      method: "PUT",
      headers: { "content-type": "text/plain; charset=utf-8" },
      body: value,
    });
    const putBaseline = assertExactParity(putResponses);
    expect(putBaseline.contentType).toBe("text/plain; charset=utf-8");
    expect(decoder.decode(putBaseline.bytes)).toBe("OK");

    const getResponses = await requestAll("/kv/parity-key");
    const getBaseline = assertExactParity(getResponses);
    expect(getBaseline.contentType).toBe("text/plain; charset=utf-8");
    expect(decoder.decode(getBaseline.bytes)).toBe(value);

    const missingResponses = await requestAll("/kv/missing-key");
    const missingBaseline = assertExactParity(missingResponses, 404);
    expect(missingBaseline.contentType).toBe("text/plain; charset=utf-8");
    expect(decoder.decode(missingBaseline.bytes)).toBe("Not Found");
  }, 30000);

  it("POST /markdown matches across all 4 workers", async () => {
    const simple =
      "# Hello\n\nA **bold** and *italic* paragraph with `code` and [link](https://example.com?a=1&b=2).\n\n- one\n- two\n\n> quoted text\n\n```\n<script>alert(\"x\")</script>\n```";
    const simpleResponses = await requestAll("/markdown", {
      method: "POST",
      headers: { "content-type": "text/markdown; charset=utf-8" },
      body: simple,
    });
    const simpleBaseline = assertExactParity(simpleResponses);
    expect(simpleBaseline.contentType).toBe("text/html; charset=utf-8");
    expect(decoder.decode(simpleBaseline.bytes)).toBe(
      '<h1>Hello</h1><p>A <strong>bold</strong> and <em>italic</em> paragraph with <code>code</code> and <a href="https://example.com?a=1&amp;b=2">link</a>.</p><ul><li>one</li><li>two</li></ul><blockquote>quoted text</blockquote><pre><code>&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;</code></pre>',
    );

    const responses = await requestAll("/markdown", {
      method: "POST",
      headers: { "content-type": "text/markdown; charset=utf-8" },
      body: MARKDOWN_DOC,
    });
    const baseline = assertExactParity(responses);
    expect(baseline.contentType).toBe("text/html; charset=utf-8");
    const html = decoder.decode(baseline.bytes);
    expect(html.startsWith("<h1>MoonFlare Benchmark Document</h1>")).toBe(true);
    expect(html).toContain("<strong>Cloudflare Workers</strong>");
    expect(html).toContain("<em>MoonBit</em>");
    expect(html).toContain("<blockquote>");
    expect(html).toContain("&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;");
  }, 30000);

  it("POST /echo matches byte-for-byte for 0B, 1KB, and binary payloads", async () => {
    const pattern = (length, seed = 0x12345678) => {
      const out = new Uint8Array(length);
      let state = seed >>> 0;
      for (let i = 0; i < length; i++) {
        state = (Math.imul(state, 22695477) + 1) >>> 0;
        out[i] = (state >>> 16) & 0xff;
      }
      return out;
    };
    const allBytes = new Uint8Array(4096);
    for (let i = 0; i < allBytes.length; i++) allBytes[i] = i & 0xff;

    const payloads = [
      ["empty", new Uint8Array(0)],
      ["1kb", pattern(1024)],
      ["1kb-utf8", encoder.encode("MoonFlare echo payload 🚀 ".repeat(40))],
      ["binary-all-bytes", allBytes],
    ];
    for (const [label, payload] of payloads) {
      const responses = await requestAll("/echo", {
        method: "POST",
        headers: { "content-type": "application/octet-stream" },
        body: payload,
      });
      const baseline = assertExactParity(responses);
      expect(baseline.contentType, label).toBe("application/octet-stream");
      expect(baseline.bytes.byteLength, label).toBe(payload.byteLength);
      expect(Buffer.compare(baseline.bytes, payload), label).toBe(0);
    }
  }, 30000);

  it("unknown routes return the same 404 across all 4 workers", async () => {
    const responses = await requestAll("/no-such-route");
    const baseline = assertExactParity(responses, 404);
    expect(baseline.contentType).toBe("text/plain; charset=utf-8");
    expect(decoder.decode(baseline.bytes)).toBe("Not Found");
  }, 30000);
});

describe("benchmark runner CLI", () => {
  it("node benchmarks/run-bench.mjs --quick --emit-dist completes and writes outputs", () => {
    const resultsPath = path.join(root, "benchmarks/results.json");
    const reportPath = path.join(root, "benchmarks/RESULTS.md");
    const prevResults = fs.existsSync(resultsPath) ? fs.readFileSync(resultsPath) : null;
    const prevReport = fs.existsSync(reportPath) ? fs.readFileSync(reportPath) : null;
    try {
      const result = spawnSync(
        process.execPath,
        ["benchmarks/run-bench.mjs", "--quick", "--emit-dist"],
        {
          cwd: root,
          encoding: "utf8",
          timeout: 180000,
        },
      );
      expect(result.status, `${result.stdout}\n${result.stderr}`).toBe(0);

      expect(fs.existsSync(resultsPath)).toBe(true);
      expect(fs.existsSync(reportPath)).toBe(true);

    const results = JSON.parse(fs.readFileSync(resultsPath, "utf8"));
    expect(results.mode).toBe("local");
    expect(results.verification.allPassed).toBe(true);
    expect(Object.keys(results.runtimes)).toEqual([
      "typescript",
      "moonbit-js",
      "moonbit-wasm-gc",
      "moonbit-wasm",
    ]);
    const workloadNames = [
      "plaintext",
      "json",
      "compute100k",
      "kv",
      "markdown",
      "echo_0b",
      "echo_1kb",
      "echo_64kb",
    ];
    for (const runtimeName of Object.keys(results.runtimes)) {
      const runtime = results.runtimes[runtimeName];
      expect(runtime.bundle.totalGzipBytes).toBeGreaterThan(0);
      expect(runtime.bundle.totalRawKb).toBeGreaterThan(0);
      expect(runtime.coldStart.runs).toBeGreaterThan(0);
      expect(runtime.coldStart.firstRequestMs.p50).toBeGreaterThanOrEqual(0);
      for (const workloadName of workloadNames) {
        const stats = runtime.workloads[workloadName];
        expect(stats, `${runtimeName}/${workloadName}`).toBeTruthy();
        expect(stats.requests).toBeGreaterThan(0);
        expect(stats.rps).toBeGreaterThan(0);
        expect(stats.latencyMs.p50).toBeGreaterThanOrEqual(0);
        expect(stats.latencyMs.p95).toBeGreaterThanOrEqual(stats.latencyMs.p50);
        expect(stats.latencyMs.p99).toBeGreaterThanOrEqual(stats.latencyMs.p95);
      }
    }
    expect(results.externalReference.label).toContain("External Reference");
    expect(results.externalReference.runtimes["net10.0-netwasm"]).toBeTruthy();
    expect(results.externalReference.runtimes["net12.0-wasi"]).toBeTruthy();
    expect(results.externalReference.runtimes["workers-rs"]).toBeTruthy();

    const report = fs.readFileSync(reportPath, "utf8");
    expect(report).toContain("External Reference (`sebastienros/SharpFlare`, darwin-arm64)");
    expect(report).toContain("net10.0-netwasm");
    expect(report).toContain("net12.0-wasi");
    expect(report).toContain("workers-rs");
    expect(report).toContain("Speedup Ratios vs TypeScript");
    expect(report).toContain("Bundle Size");

      const distRoot = path.join(root, "benchmarks/dist");
      for (const runtimeName of Object.keys(results.runtimes)) {
        const distDir = path.join(distRoot, runtimeName);
        expect(fs.existsSync(path.join(distDir, "worker.mjs")), runtimeName).toBe(true);
        expect(fs.existsSync(path.join(distDir, "wrangler.toml")), runtimeName).toBe(true);
        if (runtimeName.startsWith("moonbit-wasm")) {
          expect(fs.existsSync(path.join(distDir, "worker.wasm")), runtimeName).toBe(true);
        }
      }
    } finally {
      if (prevResults !== null) fs.writeFileSync(resultsPath, prevResults);
      if (prevReport !== null) fs.writeFileSync(reportPath, prevReport);
    }
  }, 220000);
});
