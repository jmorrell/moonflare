import { SELF, createExecutionContext, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import worker from "./worker.mbt";

async function fetchWithTestEnv(path: string, extraEnv: Record<string, unknown>) {
  const testEnv = { ...env, ...extraEnv };
  const ctx = createExecutionContext();
  return worker.fetch(new Request(`http://example.com${path}`), testEnv as never, ctx);
}

describe("Generated @cf_sys bindings in workerd (js + wasm-gc)", () => {
  it("calls real cloudflare:workers built-in tracing API with native set_attribute values", async () => {
    const res = await SELF.fetch("http://example.com/tracing");
    expect(res.status).toBe(200);
    const data = await res.json<{
      has_active_span: boolean;
      is_traced: boolean;
      trace_id_len: number;
      span_id_len: number;
    }>();
    expect(typeof data.has_active_span).toBe("boolean");
    expect(typeof data.is_traced).toBe("boolean");
    expect(data.trace_id_len).toBeGreaterThanOrEqual(0);
    expect(data.span_id_len).toBeGreaterThanOrEqual(0);
  });

  it("exercises generated KVNamespace with typed option structs", async () => {
    const res = await SELF.fetch("http://example.com/kv");
    expect(res.status).toBe(200);
    const data = await res.json<{
      text: string;
      json: { mode: string; n: number };
      with_meta: { value: { mode: string; n: number }; metadata: { version: number } };
      listed: { keys: Array<{ name: string }> };
      deleted: boolean;
    }>();
    expect(data.text).toBe("hello from cf_sys");
    expect(data.json).toEqual({ mode: "auto", n: 7 });
    expect(data.with_meta).toMatchObject({
      value: { mode: "auto", n: 7 },
      metadata: { version: 1 },
    });
    expect(data.listed.keys.map((k) => k.name)).toEqual(["greeting"]);
    expect(data.deleted).toBe(true);
  });

  it("exercises generated ImagesBinding fluent builder chain with typed ImageTransform/ImageOutputOptions", async () => {
    const recorded: Array<{ op: string; arg: unknown }> = [];
    const mockImages = {
      async info(stream: unknown) {
        recorded.push({ op: "info", arg: stream });
        return { format: "image/png", width: 800, height: 600 };
      },
      input(stream: unknown) {
        recorded.push({ op: "input", arg: stream });
        const transformer = {
          transform(t: unknown) {
            recorded.push({ op: "transform", arg: t });
            return transformer;
          },
          draw(img: unknown, opts?: unknown) {
            recorded.push({ op: "draw", arg: { img, opts } });
            return transformer;
          },
          async output(opts: { format: string; quality?: number }) {
            recorded.push({ op: "output", arg: opts });
            return {
              contentType() {
                return opts.format;
              },
              response() {
                return new Response("webp-bytes", {
                  headers: { "content-type": opts.format },
                });
              },
              image() {
                return new ReadableStream();
              },
            };
          },
        };
        return transformer;
      },
    };

    const res = await fetchWithTestEnv("/images", { IMAGES: mockImages });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      info: { format: "image/png", width: 800, height: 600 },
      content_type: "image/webp",
    });
    expect(recorded).toEqual([
      { op: "info", arg: "fake-png-stream" },
      { op: "input", arg: "fake-png-stream" },
      { op: "transform", arg: { width: 320, fit: "scale-down", rotate: 90 } },
      { op: "output", arg: { format: "image/webp", quality: 80 } },
    ]);
  });

  it("calls cloudflare:workers cache().purge(...) with typed CachePurgeOptions", async () => {
    const purgeCalls: unknown[] = [];
    const mockCache = {
      async purge(options: unknown) {
        purgeCalls.push(options);
        return { success: true, errors: [] };
      },
    };
    const g = globalThis as Record<string, unknown>;
    const previous = g.__mf_cf_workers;
    g.__mf_cf_workers = { cache: mockCache };
    try {
      const res = await SELF.fetch("http://example.com/cache");
      expect(res.status).toBe(200);
      expect(await res.json()).toEqual({ success: true, errors: [] });
    } finally {
      if (previous === undefined) delete g.__mf_cf_workers;
      else g.__mf_cf_workers = previous;
    }
    expect(purgeCalls).toEqual([{ tags: ["demo-tag"], purgeEverything: false }]);
  });

  it("exercises generated Workflow + WorkflowInstance methods", async () => {
    const calls: Array<[string, unknown?]> = [];
    const instance = {
      id: "wf-1",
      async pause() {
        calls.push(["pause"]);
      },
      async resume() {
        calls.push(["resume"]);
      },
      async terminate(options?: unknown) {
        calls.push(["terminate", options]);
      },
      async restart(options?: unknown) {
        calls.push(["restart", options]);
      },
      async delete() {
        calls.push(["delete"]);
      },
      async status() {
        calls.push(["status"]);
        return { status: "running" };
      },
      async sendEvent(event: unknown) {
        calls.push(["sendEvent", event]);
      },
    };
    const mockWorkflow = {
      async create(options?: unknown) {
        calls.push(["create", options]);
        return instance;
      },
      async get(id: string) {
        calls.push(["get", id]);
        return instance;
      },
      async createBatch(options?: unknown) {
        calls.push(["createBatch", options]);
        return { created: [{ id: "wf-1" }], errors: [] };
      },
      async deleteBatch(ids: string[]) {
        calls.push(["deleteBatch", ids]);
        return { deleted: [], errors: [] };
      },
    };

    const res = await fetchWithTestEnv("/workflow", { DEMO_WORKFLOW: mockWorkflow });
    expect(res.status).toBe(200);
    const data = await res.json<{
      created_id: string;
      existing_id: string;
      batch: { created: Array<{ id: string }>; errors: unknown[] };
      status: { status: string };
    }>();
    expect(data.created_id).toBe("wf-1");
    expect(data.existing_id).toBe("wf-1");
    expect(data.batch).toEqual({ created: [{ id: "wf-1" }], errors: [] });
    expect(data.status).toEqual({ status: "running" });
    expect(calls).toEqual([
      ["create", { id: "wf-1", params: { n: 1 } }],
      ["get", "wf-1"],
      ["createBatch", { count: 2, params: { n: 2 } }],
      ["status"],
      ["sendEvent", { type: "tick", payload: { x: 5 } }],
      ["pause"],
      ["resume"],
      ["restart", { from: { name: "step-1" } }],
      ["terminate", { rollback: true }],
    ]);
  });

  it("exercises generated SecretsStoreSecret.get()", async () => {
    const mockSecret = {
      async get() {
        return "s3cr3t";
      },
    };
    const res = await fetchWithTestEnv("/secrets", { DEMO_SECRET: mockSecret });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ value: "s3cr3t" });
  });

  it("exercises generated Pipeline.send()", async () => {
    const sent: unknown[] = [];
    const mockPipeline = {
      async send(records: unknown) {
        sent.push(records);
      },
    };
    const res = await fetchWithTestEnv("/pipeline", { DEMO_PIPELINE: mockPipeline });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ sent: true });
    expect(sent).toEqual([[{ event: "demo", n: 1 }]]);
  });

  it("exercises generated R2Bucket + R2Object + R2ObjectBody", async () => {
    const store = new Map<string, string>();
    const putCalls: Array<{ key: string; value: unknown }> = [];
    const makeObject = (key: string, value: string) => {
      const bytes = new TextEncoder().encode(value);
      return {
        key,
        version: "v1",
        size: bytes.length,
        etag: `etag-${key}`,
        httpEtag: `"etag-${key}"`,
        storageClass: "Standard",
        body: new ReadableStream({
          start(controller) {
            controller.enqueue(bytes);
            controller.close();
          },
        }),
        bodyUsed: false,
        async text() {
          return value;
        },
        async json() {
          return JSON.parse(value);
        },
      };
    };
    const mockR2 = {
      async put(key: string, value: unknown) {
        putCalls.push({ key, value });
        store.set(key, String(value));
        return makeObject(key, String(value));
      },
      async get(key: string) {
        const value = store.get(key);
        return value === undefined ? null : makeObject(key, value);
      },
      async head(key: string) {
        const value = store.get(key);
        return value === undefined ? null : makeObject(key, value);
      },
      async delete(key: string) {
        store.delete(key);
      },
      async list() {
        return {
          objects: Array.from(store.entries()).map(([key, value]) => ({
            key,
            size: new TextEncoder().encode(value).length,
            etag: `etag-${key}`,
          })),
          truncated: false,
          cursor: undefined,
        };
      },
    };

    const res = await fetchWithTestEnv("/r2", { DEMO_R2: mockR2 });
    expect(res.status).toBe(200);
    const data = await res.json<{
      text: string;
      body_present: boolean;
      json: { mode: string; n: number };
      meta: { key: string; size: number; etag: string; http_etag: string };
      listed: { objects: Array<{ key: string }>; truncated: boolean };
      deleted: boolean;
    }>();
    expect(data.text).toBe("hello r2");
    expect(data.body_present).toBe(true);
    expect(data.json).toEqual({ mode: "r2", n: 2 });
    expect(data.meta).toEqual({
      key: "greeting",
      size: 8,
      etag: "etag-greeting",
      http_etag: '"etag-greeting"',
    });
    expect(data.listed.objects.map((o) => o.key).sort()).toEqual(["cfg", "greeting"]);
    expect(data.listed.truncated).toBe(false);
    expect(data.deleted).toBe(true);
    expect(putCalls[0]).toEqual({ key: "greeting", value: "hello r2" });
  });

  it("exercises generated D1Database + D1PreparedStatement", async () => {
    const prepared: Array<{ query: string; bound: unknown[] }> = [];
    let batchSize = 0;
    const makeStatement = (query: string) => {
      const record = { query, bound: [] as unknown[] };
      prepared.push(record);
      const stmt = {
        bind(...values: unknown[]) {
          record.bound = values;
          return stmt;
        },
        async first() {
          return { id: 1 };
        },
        async all() {
          return { results: [{ id: 1 }], success: true, meta: {} };
        },
        async run() {
          return { success: true, meta: { changes: 1 } };
        },
        async raw() {
          return [[1]];
        },
      };
      return stmt;
    };
    const mockD1 = {
      prepare(query: string) {
        return makeStatement(query);
      },
      async batch(statements: unknown[]) {
        batchSize = statements.length;
        return [{ results: [], success: true }];
      },
      async exec(query: string) {
        prepared.push({ query, bound: [] });
        return { count: 0, duration: 1 };
      },
    };

    const res = await fetchWithTestEnv("/d1", { DEMO_D1: mockD1 });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      all: { results: [{ id: 1 }], success: true, meta: {} },
      first: { id: 1 },
      run: { success: true, meta: { changes: 1 } },
      raw: [[1]],
      batch: [{ results: [], success: true }],
      exec: { count: 0, duration: 1 },
    });
    expect(prepared[0]).toEqual({
      query: "SELECT id FROM users WHERE name = ?",
      bound: ["ada"],
    });
    expect(batchSize).toBe(2);
  });

  it("exercises generated Fetcher.fetch() (Browser Rendering / Assets / Service bindings)", async () => {
    const fetches: Array<{ input: unknown; init: unknown }> = [];
    const mockFetcher = {
      async fetch(input: unknown, init?: unknown) {
        fetches.push({ input, init });
        return { ok: true };
      },
    };
    const res = await fetchWithTestEnv("/fetcher", { DEMO_FETCHER: mockFetcher });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ fetched: true });
    expect(fetches).toEqual([
      { input: "https://demo.test/ping", init: { method: "POST" } },
    ]);
  });
});
