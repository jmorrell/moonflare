import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { bindings } from "cf/config";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(__dirname, "..");

let mf;

function expectServerTiming(response) {
  const value = response.headers.get("server-timing");
  expect(value).toBeTruthy();
  expect(value).toMatch(/^handler;dur=\d+(?:\.\d+)?$/);
  const duration = Number(value.slice("handler;dur=".length));
  expect(Number.isFinite(duration)).toBe(true);
  expect(duration).toBeGreaterThanOrEqual(0);
}

beforeAll(async () => {
  const result = await build({
    entryPoints: [path.join(root, "benchmarks/ts-worker/src/index.ts")],
    bundle: true,
    format: "esm",
    target: "es2022",
    platform: "neutral",
    write: false,
  });
  const script = result.outputFiles[0].text;
  mf = new Miniflare({
    workers: [
      {
        config: {
          name: "ts-bench-worker",
          compatibilityDate: "2026-03-01",
          env: {
            BENCH_KV: bindings.kv(),
          },
          manifest: {
            mainModule: "worker.mjs",
            modules: {
              "worker.mjs": { type: "esm", contents: script },
            },
          },
        },
      },
    ],
  });
});

afterAll(async () => {
  if (mf) {
    await mf.dispose();
  }
});

describe("TypeScript benchmark worker", () => {
  it("GET /plaintext returns Hello, World! with server-timing", async () => {
    const response = await mf.dispatchFetch("http://localhost/plaintext");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/plain; charset=utf-8");
    expectServerTiming(response);
    expect(await response.text()).toBe("Hello, World!");
  });

  it("POST /json transforms message and values", async () => {
    const payload = {
      id: 42,
      message: "hello! 😀",
      values: [1, 2, 3, 4],
    };
    const response = await mf.dispatchFetch("http://localhost/json", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload),
    });
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("application/json; charset=utf-8");
    expectServerTiming(response);
    const body = await response.json();
    expect(body).toEqual({
      id: 42,
      reversed: "😀 !olleh",
      sum: 10,
      count: 4,
      runtime: "typescript",
    });
  });

  it("GET /compute?n=100000 returns sieve oracle result", async () => {
    const response = await mf.dispatchFetch("http://localhost/compute?n=100000");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("application/json; charset=utf-8");
    expectServerTiming(response);
    const body = await response.json();
    expect(body).toEqual({
      limit: 100000,
      count: 9592,
      sum: 454396537,
      runtime: "typescript",
    });
  });

  it("GET /compute defaults and clamps n", async () => {
    const defaultRes = await mf.dispatchFetch("http://localhost/compute");
    expect(await defaultRes.json()).toMatchObject({ limit: 50000 });
    const clampRes = await mf.dispatchFetch("http://localhost/compute?n=1000000");
    const body = await clampRes.json();
    expect(body.limit).toBe(500000);
    expect(body.count).toBe(41538);
  });

  it("PUT and GET /kv/:key round-trip through BENCH_KV", async () => {
    const put = await mf.dispatchFetch("http://localhost/kv/test", {
      method: "PUT",
      body: "kv-value-123",
    });
    expect(put.status).toBe(200);
    expect(put.headers.get("content-type")).toBe("text/plain; charset=utf-8");
    expectServerTiming(put);
    expect(await put.text()).toBe("OK");

    const get = await mf.dispatchFetch("http://localhost/kv/test");
    expect(get.status).toBe(200);
    expect(get.headers.get("content-type")).toBe("text/plain; charset=utf-8");
    expectServerTiming(get);
    expect(await get.text()).toBe("kv-value-123");
  });

  it("POST /markdown renders Markdown to HTML", async () => {
    const md =
      "# Hello\n\nA **bold** and *italic* paragraph with `code` and [link](https://example.com?a=1&b=2).\n\n- one\n- two\n\n> quoted text\n\n```\n<script>alert(\"x\")</script>\n```";
    const response = await mf.dispatchFetch("http://localhost/markdown", {
      method: "POST",
      headers: { "content-type": "text/markdown; charset=utf-8" },
      body: md,
    });
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/html; charset=utf-8");
    expectServerTiming(response);
    expect(await response.text()).toBe(
      '<h1>Hello</h1><p>A <strong>bold</strong> and <em>italic</em> paragraph with <code>code</code> and <a href="https://example.com?a=1&amp;b=2">link</a>.</p><ul><li>one</li><li>two</li></ul><blockquote>quoted text</blockquote><pre><code>&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;</code></pre>',
    );
  });
});
