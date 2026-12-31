import {
  SELF,
  createExecutionContext,
  env,
  waitOnExecutionContext,
} from "cloudflare:test";
import { EmailMessage } from "cloudflare:email";
import { RpcTarget } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker from "./src/worker.mbt";

async function fetchWithTestEnv(path: string, extraEnv: Record<string, unknown>) {
  const testEnv = { ...env, ...extraEnv };
  const ctx = createExecutionContext();
  return worker.fetch(new Request(`http://example.com${path}`), testEnv as never, ctx);
}

describe("Generated @cf_sys bindings in workerd (js)", () => {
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

  it("calls Tracing::enter_span, enter_span_async, with_active_span, and propagates errors", async () => {
    const res = await SELF.fetch("http://example.com/tracing-enter");
    expect(res.status).toBe(200);
    const data = await res.json<{
      sync_val: string;
      sync_err_caught: boolean;
      async_val: string;
      async_err_caught: boolean;
      with_sync: string;
      with_async: string;
    }>();
    expect(["sync-active", "sync-ok"]).toContain(data.sync_val);
    expect(data.sync_err_caught).toBe(true);
    expect(data.async_val).toBe("enter-span-val");
    expect(data.async_err_caught).toBe(true);
    expect(data.with_sync).toBe("with-sync-ok");
    expect(data.with_async).toBe("enter-span-val");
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
          delimitedPrefixes: [],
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
    const baseMeta = {
      duration: 0.25,
      size_after: 4096,
      rows_read: 1,
      rows_written: 0,
      last_row_id: 1,
      changed_db: false,
      changes: 0,
    };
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
          return { results: [{ id: 1 }], success: true, meta: baseMeta };
        },
        async run() {
          return {
            success: true,
            meta: { ...baseMeta, changes: 1, rows_written: 1, changed_db: true },
            results: [],
          };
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
        return [{ results: [], success: true, meta: baseMeta }];
      },
      async exec(query: string) {
        prepared.push({ query, bound: [] });
        return { count: 0, duration: 1 };
      },
    };

    const res = await fetchWithTestEnv("/d1", { DEMO_DB: mockD1 });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      all: { results: [{ id: 1 }], success: true, meta: baseMeta },
      first: { id: 1 },
      run: {
        success: true,
        meta: { ...baseMeta, changes: 1, rows_written: 1, changed_db: true },
        results: [],
      },
      raw: [[1]],
      batch: [{ results: [], success: true, meta: baseMeta }],
      exec: { count: 0, duration: 1 },
    });
    expect(prepared[0]).toEqual({
      query: "SELECT id FROM users WHERE name = ?",
      bound: ["ada"],
    });
    expect(batchSize).toBe(2);
  });

  it("streams R2 round-trip through real workerd R2 with @http.ReadableStream from_cf_sys/to_cf_sys", async () => {
    const res = await SELF.fetch("http://example.com/r2-stream");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/plain");
    expect(await res.text()).toBe("stream-body-preserved");
  });

  it("exercises real workerd D1 binding execute/insert/query", async () => {
    const res = await SELF.fetch("http://example.com/d1-e2e");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      rows: [{ id: 1, name: "ada" }],
      success: true,
    });
  });

  it("exercises duplicate Set-Cookie HeadersInit, real workerd D1 BLOB bind_typed/bind_js, and R2 list_raw checksums", async () => {
    const res = await SELF.fetch("http://example.com/parity-extensions");
    expect(res.status).toBe(200);
    const data = await res.json<{
      h_cookies: string[];
      resp_cookies: string[];
      req_dup: string;
      blob_rows: Array<Record<string, unknown>>;
      md5_len: number;
    }>();
    expect(data.h_cookies).toEqual(["s1=a; Path=/", "s2=b; HttpOnly"]);
    expect(data.resp_cookies).toEqual(["s1=a; Path=/", "s2=b; HttpOnly"]);
    expect(data.req_dup).toBe("one, two");
    expect(data.blob_rows).toEqual([
      {
        id: 1,
        n: 42,
        ts: 1700000000000,
        d: 3.5,
        s: "typed",
        tb: "blob",
        hb: "00017F80FF",
        flag: 1,
        tz: "null",
      },
      {
        id: 2,
        n: null,
        ts: null,
        d: null,
        s: "raw",
        tb: "blob",
        hb: "DEADBEEF",
        flag: null,
        tz: "null",
      },
    ]);
    expect(data.md5_len).toBe(16);
  });

  it("exercises ergonomic KV extensions (bytes, typed values, typed list)", async () => {
    const res = await SELF.fetch("http://example.com/kv-ergonomic");
    expect(res.status).toBe(200);
    const data = await res.json<{
      bytes_ok: boolean;
      typed_ok: boolean;
      listed_ok: boolean;
      listed: {
        list_complete: boolean;
        keys: Array<{ name: string; expiration?: number; metadata?: unknown }>;
      };
    }>();
    expect(data.bytes_ok).toBe(true);
    expect(data.typed_ok).toBe(true);
    expect(data.listed_ok).toBe(true);
    expect(data.listed.list_complete).toBe(true);
    expect(data.listed.keys.map((k) => k.name).sort()).toEqual([
      "ergo-bin",
      "ergo-typed",
    ]);
  });

  it("round-trips Bytes through js_from_bytes/js_as_bytes", async () => {
    const res = await SELF.fetch("http://example.com/bytes");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      roundtrip_ok: true,
      len: 11,
      non_binary_rejected: true,
    });
  });

  it("exercises Cache URL helpers put_url/match_url/delete_url", async () => {
    const res = await SELF.fetch("http://example.com/cache-url");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      matched: { cached: "via-url" },
      deleted: true,
      after_none: true,
    });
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

  it("exercises generated Headers, Request, Response, constructors and static methods", async () => {
    const res = await SELF.fetch("http://example.com/web");
    expect(res.status).toBe(200);
    const data = await res.json<{
      init_value: string;
      alpha_value: string;
      all: string[];
      has_before: boolean;
      has_after: boolean;
      cookie_count: number;
      req_method: string;
      req_url: string;
      req_redirect: string;
      req_header: string;
      req_text: string;
      req_clone_text: string;
      resp_status: number;
      resp_ok: boolean;
      resp_header: string;
      resp_json: { hello: string };
      resp_clone_text: string;
      rnew_text: string;
      redir_status: number;
      redir_location: string;
    }>();
    expect(data.init_value).toBe("v1");
    expect(data.alpha_value).toBe("one, two");
    expect(data.all).toEqual([]);
    expect(data.has_before).toBe(true);
    expect(data.has_after).toBe(false);
    expect(data.cookie_count).toBe(0);
    expect(data.req_method).toBe("POST");
    expect(data.req_url).toBe("https://demo.test/api");
    expect(data.req_redirect).toBe("follow");
    expect(data.req_header).toBe("yes");
    expect(data.req_text).toBe("hi-body");
    expect(data.req_clone_text).toBe("hi-body");
    expect(data.resp_status).toBe(201);
    expect(data.resp_ok).toBe(true);
    expect(data.resp_header).toBe("ok");
    expect(data.resp_json).toEqual({ hello: "world" });
    expect(data.resp_clone_text).toBe('{"hello":"world"}');
    expect(data.rnew_text).toBe("plain-text");
    expect(data.redir_status).toBe(302);
    expect(data.redir_location).toBe("https://demo.test/elsewhere");
  });

  it("exercises global fetch() and fetch_request()", async () => {
    const originalFetch = globalThis.fetch;
    const calls: Array<{ url: string; method: string }> = [];
    globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
      const request = input instanceof Request ? input : new Request(input, init);
      calls.push({ url: request.url, method: request.method });
      return Response.json({ fetched: true });
    }) as typeof fetch;
    try {
      const res = await SELF.fetch("http://example.com/global-fetch");
      expect(res.status).toBe(200);
      expect(await res.json()).toEqual({
        resp: { fetched: true },
        resp2: { fetched: true },
      });
      expect(calls).toEqual([
        { url: "http://example.com/fetch-target", method: "GET" },
        { url: "http://example.com/fetch-target", method: "GET" },
      ]);
    } finally {
      globalThis.fetch = originalFetch;
    }
  });

  it("exercises global crypto() randomUUID and subtle.digest / timingSafeEqual", async () => {
    const res = await SELF.fetch("http://example.com/crypto");
    expect(res.status).toBe(200);
    const data = await res.json<{
      uuid: string;
      uuid_len: number;
      digest_present: boolean;
      digest_same: boolean;
    }>();
    expect(data.uuid_len).toBe(36);
    expect(data.uuid).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i,
    );
    expect(data.digest_present).toBe(true);
    expect(data.digest_same).toBe(true);
  });

  it("exercises global caches() CacheStorage open / default / Cache put / match / delete", async () => {
    const res = await SELF.fetch("http://example.com/caches");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      default_present: true,
      matched: { cached: true },
      deleted: true,
      after_none: true,
    });
  });

  it("exercises generated Ai binding methods", async () => {
    const calls: Array<[string, unknown?]> = [];
    const mockAi = {
      aiGatewayLogId: "log-123",
      gateway(gatewayId: string) {
        calls.push(["gateway", gatewayId]);
        return { gateway: gatewayId };
      },
      async run(model: string, inputs: unknown, options?: unknown) {
        calls.push(["run", { model, inputs, options }]);
        return { response: "ok" };
      },
      async models(params?: unknown) {
        calls.push(["models", params]);
        return [
          {
            id: "m1",
            source: 1,
            name: "m1",
            description: "demo",
            task: { id: "t1", name: "text", description: "text" },
            tags: [],
            properties: [],
          },
        ];
      },
      async toMarkdown(files: unknown, options?: unknown) {
        calls.push(["toMarkdown", { files, options }]);
        return [{ data: "# md" }];
      },
    };
    const res = await fetchWithTestEnv("/ai", { DEMO_AI: mockAi });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      log_id: "log-123",
      gw_present: true,
      run: { response: "ok" },
      models: [{ id: "m1" }],
      markdown: [{ data: "# md" }],
    });
    expect(calls).toEqual([
      ["gateway", "gw-1"],
      [
        "run",
        {
          model: "model-x",
          inputs: { prompt: "hi" },
          options: { prefix: "p" },
        },
      ],
      ["models", { search: "m" }],
      [
        "toMarkdown",
        {
          files: [{ name: "doc", blob: "x" }],
          options: { extraHeaders: {} },
        },
      ],
    ]);
  });

  it("exercises generated Vectorize binding + VectorizeQueryOptions", async () => {
    const calls: Array<[string, unknown]> = [];
    const mockVectorize = {
      async describe() {
        calls.push(["describe", null]);
        return {
          vectorCount: 1,
          dimensions: 2,
          processedUpToDatetime: 0,
          processedUpToMutation: "mut-0",
        };
      },
      async query(vector: unknown, options?: unknown) {
        calls.push(["query", { vector, options }]);
        return { matches: [{ id: "vec-1", score: 0.9 }], count: 1 };
      },
      async queryById(id: string, options?: unknown) {
        calls.push(["queryById", { id, options }]);
        return { matches: [], count: 0 };
      },
      async insert(vectors: unknown) {
        calls.push(["insert", vectors]);
        return { mutationId: "m-insert" };
      },
      async upsert(vectors: unknown) {
        calls.push(["upsert", vectors]);
        return { mutationId: "m-upsert" };
      },
      async deleteByIds(ids: unknown) {
        calls.push(["deleteByIds", ids]);
        return { mutationId: "m-delete" };
      },
      async getByIds(ids: unknown) {
        calls.push(["getByIds", ids]);
        return [{ id: "vec-1", values: [0.1] }];
      },
    };
    const res = await fetchWithTestEnv("/vectorize", {
      DEMO_VECTORIZE: mockVectorize,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      describe: { vectorCount: 1, dimensions: 2 },
      query: { matches: [{ id: "vec-1", score: 0.9 }], count: 1 },
      query_by_id: { matches: [], count: 0 },
      insert: { mutationId: "m-insert" },
      upsert: { mutationId: "m-upsert" },
      delete: { mutationId: "m-delete" },
      get: [{ id: "vec-1" }],
    });
    const opts = {
      topK: 5,
      namespace: "demo",
      returnValues: true,
      returnMetadata: "all",
      filter: { kind: "doc" },
    };
    expect(calls).toEqual([
      ["describe", null],
      ["query", { vector: [0.1, 0.2], options: opts }],
      ["queryById", { id: "vec-1", options: opts }],
      [
        "insert",
        [{ id: "vec-1", values: [0.1] }],
      ],
      [
        "upsert",
        [{ id: "vec-1", values: [0.1] }],
      ],
      ["deleteByIds", ["vec-1", "vec-2"]],
      ["getByIds", ["vec-1"]],
    ]);
  });

  it("exercises generated Queue binding + QueueSendOptions", async () => {
    const calls: Array<[string, unknown]> = [];
    const mockQueue = {
      async send(message: unknown, options?: unknown) {
        calls.push(["send", { message, options }]);
        return { metadata: { metrics: { backlogCount: 1 } } };
      },
      async sendBatch(messages: unknown, options?: unknown) {
        calls.push(["sendBatch", { messages, options }]);
        return { metadata: { metrics: { backlogCount: 2 } } };
      },
    };
    const res = await fetchWithTestEnv("/queue", { DEMO_QUEUE: mockQueue });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      sent: { metadata: { metrics: { backlogCount: 1 } } },
      batch: { metadata: { metrics: { backlogCount: 2 } } },
    });
    expect(calls).toEqual([
      [
        "send",
        {
          message: { task: "a" },
          options: { contentType: "json", delaySeconds: 3 },
        },
      ],
      [
        "sendBatch",
        {
          messages: [{ body: "b" }],
          options: { delaySeconds: 1 },
        },
      ],
    ]);
  });

  it("exercises generated Hyperdrive binding properties and connect()", async () => {
    const mockHyperdrive = {
      connectionString: "postgres://u:p@h:5432/db",
      host: "h",
      ip: "240.0.0.1",
      port: 5432,
      user: "u",
      password: "p",
      database: "db",
      connect() {
        return { socket: true };
      },
    };
    const res = await fetchWithTestEnv("/hyperdrive", {
      DEMO_HYPERDRIVE: mockHyperdrive,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      connection_string: "postgres://u:p@h:5432/db",
      host: "h",
      ip: "240.0.0.1",
      port: 5432,
      user: "u",
      password: "p",
      database: "db",
      connected: true,
    });
  });

  it("exercises generated AnalyticsEngineDataset.write_data_point + AnalyticsEngineDataPoint", async () => {
    const events: unknown[] = [];
    const mockAnalytics = {
      writeDataPoint(event?: unknown) {
        events.push(event);
      },
    };
    const res = await fetchWithTestEnv("/analytics", {
      DEMO_ANALYTICS: mockAnalytics,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ written: true });
    expect(events).toEqual([
      { indexes: ["idx-1"], doubles: [1.5, 2.5], blobs: ["blob-1"] },
    ]);
  });

  it("exercises generated RateLimit.limit + RateLimitOptions", async () => {
    const calls: unknown[] = [];
    const mockRateLimit = {
      async limit(options: unknown) {
        calls.push(options);
        return { success: true };
      },
    };
    const res = await fetchWithTestEnv("/ratelimit", {
      DEMO_RATELIMIT: mockRateLimit,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ success: true });
    expect(calls).toEqual([{ key: "user-1", delta: 1 }]);
  });

  it("exercises generated DispatchNamespace.get -> Fetcher", async () => {
    const calls: unknown[] = [];
    const fetches: unknown[] = [];
    const mockFetcher = {
      async fetch(input: unknown, init?: unknown) {
        fetches.push({ input, init });
        return { ok: true };
      },
    };
    const mockDispatch = {
      get(name: string, args?: unknown, options?: unknown) {
        calls.push({ name, args, options });
        return mockFetcher;
      },
    };
    const res = await fetchWithTestEnv("/dispatch", {
      DEMO_DISPATCH: mockDispatch,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ fetched: true });
    expect(calls).toEqual([
      {
        name: "worker-a",
        args: { x: "1" },
        options: { limits: { cpuMs: 10 } },
      },
    ]);
    expect(fetches[0]).toEqual({
      input: "https://worker.test/hello",
      init: undefined,
    });
  });

  it("exercises generated SendEmail.send", async () => {
    const sent: unknown[] = [];
    const mockEmail = {
      async send(message: unknown) {
        sent.push(message);
        return { messageId: "msg-1" };
      },
    };
    const res = await fetchWithTestEnv("/email", { DEMO_EMAIL: mockEmail });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ messageId: "msg-1" });
    expect(sent).toEqual([
      {
        from: "a@example.com",
        to: "b@example.com",
        subject: "Hi",
        text: "hello",
      },
    ]);
  });

  it("exercises generated Container methods", async () => {
    const calls: unknown[] = [];
    const mockTcpFetcher = {
      async fetch(input: unknown) {
        calls.push(["tcp.fetch", input]);
        return { ok: true };
      },
    };
    const mockContainer = {
      get running() {
        return true;
      },
      get images() {
        return { app: "v1" };
      },
      start(options?: unknown) {
        calls.push(["start", options]);
      },
      async monitor() {
        calls.push(["monitor"]);
      },
      async destroy(error?: unknown) {
        calls.push(["destroy", error]);
      },
      signal(signo: number) {
        calls.push(["signal", signo]);
      },
      getTcpPort(port: number) {
        calls.push(["getTcpPort", port]);
        return mockTcpFetcher;
      },
      async setInactivityTimeout(ms: number) {
        calls.push(["setInactivityTimeout", ms]);
      },
      async exec(cmd: unknown, options?: unknown) {
        calls.push(["exec", { cmd, options }]);
        return { exitCode: 0, stdout: "ok" };
      },
      async inspect() {
        calls.push(["inspect"]);
        return { image: "img:1", labels: { a: "b" } };
      },
    };
    const res = await fetchWithTestEnv("/container", {
      DEMO_CONTAINER: mockContainer,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      tcp_ok: true,
      exec: { exitCode: 0, stdout: "ok" },
      inspect: { image: "img:1", labels: { a: "b" } },
      running: true,
      images: { app: "v1" },
    });
    expect(calls).toEqual([
      ["start", { image: "img:1", enableInternet: false }],
      ["monitor"],
      ["signal", 15],
      ["getTcpPort", 8080],
      ["tcp.fetch", "https://container.test/"],
      ["setInactivityTimeout", 5000],
      ["exec", { cmd: ["echo", "hi"], options: { cwd: "/app" } }],
      ["inspect"],
      ["destroy", "done"],
    ]);
  });

  it("exercises generated WorkerLoader.get / load", async () => {
    const calls: unknown[] = [];
    const mockLoader = {
      get(name: unknown, getCode: () => unknown) {
        expect(typeof getCode).toBe("function");
        calls.push(["get", { name, getCode: getCode() }]);
        return { id: "stub-get" };
      },
      load(code: unknown) {
        calls.push(["load", code]);
        return { id: "stub-load" };
      },
    };
    const res = await fetchWithTestEnv("/worker-loader", {
      DEMO_WORKER_LOADER: mockLoader,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      loaded: { id: "stub-load" },
      got: { id: "stub-get" },
    });
    expect(calls).toEqual([
      [
        "load",
        {
          compatibilityDate: "2024-01-01",
          mainModule: "index.js",
          modules: { "index.js": "export default {}" },
        },
      ],
      ["get", { name: "named", getCode: "worker-code" }],
    ]);
  });

  it("constructs a real cloudflare:email EmailMessage and passes it to SendEmail::send", async () => {
    const sent: unknown[] = [];
    const mockEmail = {
      async send(message: unknown) {
        sent.push(message);
        return { messageId: "real-email-msg-1" };
      },
    };
    const res = await fetchWithTestEnv("/email-message", {
      DEMO_EMAIL: mockEmail,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      from: "from@example.com",
      to: "to@example.com",
      messageId: "real-email-msg-1",
    });
    expect(sent).toHaveLength(1);
    const emailObj = sent[0] as EmailMessage;
    expect(emailObj.from).toBe("from@example.com");
    expect(emailObj.to).toBe("to@example.com");
    expect(emailObj.raw).toBeInstanceOf(ReadableStream);
    expect(Object.getPrototypeOf(emailObj)).toBe(
      Object.getPrototypeOf(new EmailMessage("a@b.com", "c@d.com", "hi")),
    );
    expect(await new Response(emailObj.raw).text()).toContain("Body text");
  });

  it("exercises upgraded BrowserRun binding (fetch, quick_action, acquire, limits, close_session)", async () => {
    const calls: unknown[] = [];
    const mockBrowser = {
      async fetch(input: unknown, init?: unknown) {
        calls.push(["fetch", input, init]);
        return new Response("browser-fetch-ok", { status: 200 });
      },
      async quickAction(action: string, options: unknown) {
        calls.push(["quickAction", action, options]);
        return new Response(new Uint8Array([137, 80, 78, 71]), {
          status: 200,
          headers: { "content-type": "image/png" },
        });
      },
      async acquire(options?: unknown) {
        calls.push(["acquire", options]);
        return { sessionId: "sess-42" };
      },
      async limits() {
        calls.push(["limits"]);
        return {
          activeSessions: [{ id: "sess-42" }],
          maxConcurrentSessions: 10,
          allowedBrowserAcquisitions: 5,
          timeUntilNextAllowedBrowserAcquisition: 0,
        };
      },
      async closeSession(sessionId: string) {
        calls.push(["closeSession", sessionId]);
        return { status: "closed" };
      },
    };
    const res = await fetchWithTestEnv("/browser-run", {
      DEMO_BROWSER: mockBrowser,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      fetched_text: "browser-fetch-ok",
      shot_ct: "image/png",
      session_id: "sess-42",
      max_sessions: 10,
      closed: { status: "closed" },
    });
    expect(calls).toEqual([
      ["fetch", "https://example.com/", undefined],
      ["quickAction", "screenshot", { url: "https://example.com" }],
      ["acquire", { keepAlive: 60000 }],
      ["limits"],
      ["closeSession", "sess-42"],
    ]);
  });

  it("exercises all new cf@1.2.0 bindings (AiSearch, AgentMemory, AnalyticsSQL, Artifacts, Flagship, Media, OidcToken, RealtimeKit, VersionMetadata, K2, OTLP, FederatedCredential/AWS)", async () => {
    let k2Bytes: Uint8Array | null = null;
    let otlpBytes: Uint8Array | null = null;
    let otlpOpts: unknown = null;
    const mockEnv = {
      DEMO_AI_SEARCH_NS: {
        get(name: string) {
          return {
            async search(params: unknown) {
              return { instance: name, query: (params as { query: string }).query };
            },
            items: {
              get(id: string) {
                return {
                  async info() {
                    return { id, key: id, status: "completed" };
                  },
                };
              },
            },
            jobs: {
              async create(params?: { description?: string }) {
                return {
                  id: "job-7",
                  source: "user",
                  description: params?.description,
                };
              },
            },
          };
        },
      },
      DEMO_AGENT_MEMORY: {
        async getProfile(profileName: string) {
          return {
            async remember(mem: { content: string }) {
              return {
                id: `mem-${profileName}`,
                type: "fact",
                summary: mem.content,
                content: mem.content,
                sessionId: null,
                createdAt: new Date("2026-01-01T00:00:00Z"),
                updatedAt: new Date("2026-01-01T00:00:00Z"),
              };
            },
            async recall(query: string) {
              return {
                count: 1,
                answer: `answer:${query}`,
                candidates: [],
              };
            },
          };
        },
      },
      DEMO_ANALYTICS_SQL: {
        async query() {
          return {
            data: [{ c: 9 }],
            rows: 1,
            statistics: { elapsed_ms: 4, rows_read: 10, bytes_read: 128 },
          };
        },
      },
      DEMO_ARTIFACTS: {
        async get(name: string) {
          return {
            async info() {
              return {
                id: "repo-1",
                name,
                description: null,
                defaultBranch: "main",
                createdAt: "2026-01-01T00:00:00Z",
                updatedAt: "2026-01-01T00:00:00Z",
                lastPushAt: null,
                source: null,
                readOnly: false,
                remote: "https://artifacts.cloudflare.com/my-repo",
              };
            },
            async createToken(scope?: string) {
              return {
                id: "tok-1",
                plaintext: "secret",
                scope: scope ?? "write",
                expiresAt: "2026-01-02T00:00:00Z",
              };
            },
          };
        },
      },
      DEMO_FLAGSHIP: {
        async getBooleanValue(_key: string, _def: boolean) {
          return true;
        },
        async getStringValue(_key: string, _def: string) {
          return "dark";
        },
      },
      DEMO_MEDIA: {
        input(_stream: ReadableStream) {
          return {
            transform() {
              return {
                output() {
                  return {
                    async contentType() {
                      return "image/jpeg";
                    },
                  };
                },
              };
            },
          };
        },
      },
      DEMO_OIDC: {
        async getToken() {
          return "eyJ.oidc.jwt";
        },
      },
      DEMO_RTK: {
        async createMeeting(opts?: { title?: string }) {
          return {
            id: "meet-1",
            title: opts?.title,
            created_at: "2026-01-01T00:00:00Z",
            updated_at: "2026-01-01T00:00:00Z",
            async addParticipant(p: {
              custom_participant_id: string;
              preset_name: string;
              name?: string;
            }) {
              return {
                id: "part-1",
                custom_participant_id: p.custom_participant_id,
                preset_name: p.preset_name,
                name: p.name ?? null,
                created_at: "2026-01-01T00:00:00Z",
                updated_at: "2026-01-01T00:00:00Z",
                token: "join-token-xyz",
              };
            },
          };
        },
      },
      DEMO_VERSION: {
        id: "ver-abc",
        tag: "v1.2.0",
        timestamp: "2026-12-19T00:00:00Z",
      },
      DEMO_K2: {
        async send(records: Array<{ content: Uint8Array; headers?: Array<[string, string]> }>) {
          k2Bytes = records[0]?.content ?? null;
          return { success: true };
        },
      },
      DEMO_OTLP: {
        async ingest(payload: Uint8Array, options?: unknown) {
          otlpBytes = payload;
          otlpOpts = options;
          return new Response(null, { status: 202 });
        },
      },
      DEMO_FED: {
        async fetch() {
          return new Response("ok", { status: 201 });
        },
      },
      DEMO_AWS: {
        async handle() {
          return {
            response: {
              statusCode: 200,
              headers: { "x-amz-request-id": "req-1" },
              body: null,
            },
          };
        },
      },
    };

    const res = await fetchWithTestEnv("/cf-1-2-bindings", mockEnv);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      ai_search: { instance: "docs", query: "moonbit workers" },
      ai_item: { id: "item-1", status: "completed" },
      ai_job_id: "job-7",
      memory_id: "mem-user-42",
      recall_answer: "answer:language",
      sql_rows: 1,
      repo_name: "my-repo",
      token_id: "tok-1",
      flag_on: true,
      flag_str: "dark",
      media_ct: "image/jpeg",
      oidc_jwt: "eyJ.oidc.jwt",
      meeting_id: "meet-1",
      participant_token: "join-token-xyz",
      version: "ver-abc:v1.2.0:2026-12-19T00:00:00Z",
      k2_ok: true,
      otlp_status: 202,
      fed_status: 201,
      aws_status: 200,
    });
    expect(new TextDecoder().decode(k2Bytes!)).toBe("hello-k2");
    expect(Array.from(otlpBytes!)).toEqual([0x0a, 0x00]);
    expect(otlpOpts).toEqual({ contentType: "application/x-protobuf" });
  });

  it("exercises real cloudflare:workers wait_until, with_env/with_exports/with_env_and_exports, and RpcStub", async () => {
    let disposed = false;
    class DemoTarget extends RpcTarget {
      ping(who: string) {
        return `pong:${who}`;
      }
      [Symbol.dispose]() {
        disposed = true;
      }
    }
    const ctx = createExecutionContext();
    const res = await worker.fetch(
      new Request("http://example.com/workers-builtins"),
      { ...env, DEMO_RPC_TARGET: new DemoTarget() } as never,
      ctx,
    );
    await waitOnExecutionContext(ctx);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      sync_env: "from-with-env",
      async_env: "from-with-env:scoped-val",
      exports_val: "exp-tag",
      both_val: "from-with-env|exp-tag",
      is_target: true,
      rpc_res: "pong:moonflare",
    });
    // Poll with timeout until both top-level waitUntil tasks finish writing to KV.
    const waitForKv = async (key: string, expected: string, timeoutMs = 2000) => {
      const deadline = Date.now() + timeoutMs;
      while (Date.now() < deadline) {
        const val = await env.DEMO_KV.get(key);
        if (val === expected) return val;
        await new Promise((r) => setTimeout(r, 10));
      }
      return await env.DEMO_KV.get(key);
    };
    expect(await waitForKv("cf-wait-until", "done-cf-handle")).toBe("done-cf-handle");
    expect(await waitForKv("rt-wait-until", "done-rt")).toBe("done-rt");
    expect(disposed).toBe(true);
  });
});
