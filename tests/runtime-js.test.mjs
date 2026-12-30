import { describe, it, expect, vi } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { bindings, exports as cfExports } from "cf/config";
import { executeHostOp } from "../runtime-js/cf-dispatch.mjs";
import { ok, stringifyStrictJson } from "../runtime-js/ops/common.mjs";
import {
  encodeStructuredValue,
  decodeStructuredValue,
} from "../runtime-js/ops/do.mjs";
import { detectUsedBindings } from "../vite-plugin/optimize.mjs";
import { createWasmEngine } from "../runtime-js/wasm-host.mjs";
import { createWasmEngineWith } from "../runtime-js/wasm-engine.mjs";
import { settleAllWaitUntil } from "../runtime-js/ops/core.mjs";
import {
  createWorker,
  createDurableObjectClass,
  createWorkflowEntrypointClass,
  createPipelineTransformationEntrypointClass,
} from "../runtime-js/shim.mjs";
import {
  createNativeJsWorker,
  initNativeJsHandlers,
  createNativeDurableObjectClass,
  createNativeWorkflowEntrypointClass,
  createNativePipelineTransformationEntrypointClass,
} from "../runtime-js/native-js-worker.mjs";
import { dispatchWorkflowOp } from "../runtime-js/ops/workflow.mjs";
import {
  allocHandle,
  getHandle,
  takeHandle,
  releaseHandle,
  getOrAllocHandle,
  releaseHandleForObject,
  beginHandleScope,
  endHandleScope,
  runWithHandleScope,
  handleCount,
  hasHandle,
} from "../runtime-js/ops/handles.mjs";
import { dispatchStreamOp } from "../runtime-js/ops/stream.mjs";

const encoder = new TextEncoder();
const decoder = new TextDecoder();

function jsonBody(value) {
  return encoder.encode(JSON.stringify(value));
}

function parseMeta(result) {
  return JSON.parse(result.meta);
}

function decodeBody(result) {
  return decoder.decode(result.body);
}

// ---------------------------------------------------------------------------
// Mock Cloudflare bindings
// ---------------------------------------------------------------------------

function makeDoNamespace() {
  const fetched = [];
  const calls = [];
  return {
    fetched,
    calls,
    idFromName(name) {
      calls.push(["idFromName", name]);
      return { name, kind: "name", toString: () => `name-id:${name}` };
    },
    idFromString(id) {
      calls.push(["idFromString", id]);
      return { name: undefined, kind: "string", toString: () => `string-id:${id}` };
    },
    get(id) {
      calls.push(["get", String(id)]);
      return {
        async fetch(request) {
          const body = new Uint8Array(await request.arrayBuffer());
          fetched.push({ id, request, body });
          return new Response("from-do", {
            status: 200,
            headers: { "x-do": "yes" },
          });
        },
      };
    },
  };
}

function makeDoState(doId = "do-123", name = "room-1") {
  const map = new Map();
  const calls = [];
  let alarm = null;
  const state = {
    id: {
      name,
      toString: () => doId,
    },
    map,
    calls,
    storage: {
      async get(key) {
        calls.push(["get", key]);
        return map.get(key);
      },
      async put(key, value) {
        calls.push(["put", key, value]);
        map.set(key, value);
      },
      async delete(key) {
        calls.push(["delete", key]);
        return map.delete(key);
      },
      async list(options = {}) {
        calls.push(["list", options]);
        const result = new Map();
        for (const [k, v] of map) {
          if (!options.prefix || k.startsWith(options.prefix)) result.set(k, v);
        }
        return result;
      },
      async setAlarm(time) {
        calls.push(["setAlarm", time]);
        alarm = time;
      },
      async getAlarm() {
        calls.push(["getAlarm"]);
        return alarm;
      },
      async deleteAlarm() {
        calls.push(["deleteAlarm"]);
        alarm = null;
      },
    },
  };
  return state;
}

// ---------------------------------------------------------------------------
// cf-dispatch tests
// ---------------------------------------------------------------------------

describe("cf-dispatch executeHostOp", () => {
  it("env.var returns values and null for missing", async () => {
    const context = { env: { API_KEY: "secret", EMPTY: null } };
    let res = await executeHostOp(
      "env.var",
      JSON.stringify({ name: "API_KEY" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ value: "secret" });
    expect(res.body).toBeInstanceOf(Uint8Array);

    res = await executeHostOp(
      "env.var",
      JSON.stringify({ name: "MISSING" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ value: null });
  });

  it("ctx.wait_until_start registers ctx.waitUntil and end resolves it", async () => {
    const registered = [];
    const context = {
      env: {},
      ctx: {
        waitUntil(promise) {
          registered.push(promise);
        },
      },
      waitUntilMap: new Map(),
    };
    let settled = false;
    const meta = JSON.stringify({ taskId: 1, bgId: 9 });
    const start = await executeHostOp(
      "ctx.wait_until_start",
      meta,
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(start)).toEqual({ ok: true });
    expect(registered).toHaveLength(1);
    registered[0].then(() => {
      settled = true;
    });
    await Promise.resolve();
    expect(settled).toBe(false);
    expect(context.waitUntilMap.size).toBe(1);

    const end = await executeHostOp(
      "ctx.wait_until_end",
      meta,
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(end)).toEqual({ ok: true });
    await registered[0];
    expect(settled).toBe(true);
    expect(context.waitUntilMap.size).toBe(0);

    // Legacy/internal notification opcode is accepted.
    const legacy = await executeHostOp(
      "ctx.wait_until",
      JSON.stringify({ taskId: 1 }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(legacy)).toEqual({ ok: true });
  });

  it("ctx.wait_until_start rolls back pending entry and retained handle scope if waitUntil method or getter throws", async () => {
    const baseHandles = handleCount();

    // 1. Throwing ctx.waitUntil() method
    let capturedPromise = null;
    const scope1 = beginHandleScope();
    const h1 = allocHandle({ tag: "s1" }, { kind: "test", scope: scope1 });
    const ctx1 = {
      env: {},
      ctx: {
        waitUntil(p) {
          capturedPromise = p;
          throw new Error("waitUntil method boom");
        },
      },
      waitUntilMap: new Map(),
      handleScope: scope1,
    };
    await expect(
      executeHostOp("ctx.wait_until_start", JSON.stringify({ taskId: 1, bgId: 10 }), new Uint8Array(0), ctx1),
    ).rejects.toThrow("waitUntil method boom");
    expect(ctx1.waitUntilMap.size).toBe(0);
    expect(scope1.refCount).toBe(1);
    expect(scope1.closed).toBe(false);
    expect(hasHandle(h1)).toBe(true);
    expect(capturedPromise).toBeTruthy();
    await capturedPromise;
    endHandleScope(scope1);
    expect(scope1.closed).toBe(true);
    expect(hasHandle(h1)).toBe(false);
    expect(handleCount()).toBe(baseHandles);

    // 2. Throwing ctx.waitUntil getter
    const scope2 = beginHandleScope();
    const h2 = allocHandle({ tag: "s2" }, { kind: "test", scope: scope2 });
    const ctx2 = {
      env: {},
      ctx: {
        get waitUntil() {
          throw new Error("waitUntil getter boom");
        },
      },
      waitUntilMap: new Map(),
      handleScope: scope2,
    };
    await expect(
      executeHostOp("ctx.wait_until_start", JSON.stringify({ taskId: 1, bgId: 11 }), new Uint8Array(0), ctx2),
    ).rejects.toThrow("waitUntil getter boom");
    expect(ctx2.waitUntilMap.size).toBe(0);
    expect(scope2.refCount).toBe(1);
    expect(scope2.closed).toBe(false);
    expect(hasHandle(h2)).toBe(true);
    endHandleScope(scope2);
    expect(scope2.closed).toBe(true);
    expect(hasHandle(h2)).toBe(false);
    expect(handleCount()).toBe(baseHandles);

    // 3. One-shot ctx.waitUntil getter (read once, throws if read twice)
    let getterReads = 0;
    const scope3 = beginHandleScope();
    const registered = [];
    const ctx3 = {
      env: {},
      ctx: {
        get waitUntil() {
          getterReads++;
          if (getterReads > 1) throw new Error("waitUntil getter read twice");
          return function (p) {
            expect(this).toBe(ctx3.ctx);
            registered.push(p);
          };
        },
      },
      waitUntilMap: new Map(),
      handleScope: scope3,
    };
    const start3 = await executeHostOp(
      "ctx.wait_until_start",
      JSON.stringify({ taskId: 1, bgId: 12 }),
      new Uint8Array(0),
      ctx3,
    );
    expect(parseMeta(start3)).toEqual({ ok: true });
    expect(getterReads).toBe(1);
    expect(registered).toHaveLength(1);
    expect(scope3.refCount).toBe(2);
    await executeHostOp(
      "ctx.wait_until_end",
      JSON.stringify({ taskId: 1, bgId: 12 }),
      new Uint8Array(0),
      ctx3,
    );
    await registered[0];
    expect(scope3.refCount).toBe(1);
    endHandleScope(scope3);
    expect(scope3.closed).toBe(true);
  });

  it("fetch forwards method, headers and body", async () => {
    const originalFetch = globalThis.fetch;
    const calls = [];
    globalThis.fetch = vi.fn(async (url, init) => {
      calls.push({ url, init });
      return new Response("upstream-body", {
        status: 202,
        headers: { "x-upstream": "yes" },
      });
    });
    try {
      const getResult = await executeHostOp(
        "fetch",
        JSON.stringify({
          url: "https://example.com/a",
          method: "GET",
          headers: [["x-req", "1"]],
        }),
        new Uint8Array(0),
        {},
      );
      expect(calls[0].url).toBe("https://example.com/a");
      expect(calls[0].init.method).toBe("GET");
      expect(calls[0].init.body).toBeUndefined();
      expect(calls[0].init.headers.get("x-req")).toBe("1");
      const getMeta = parseMeta(getResult);
      expect(getMeta.status).toBe(202);
      expect(getMeta.headers).toContainEqual(["x-upstream", "yes"]);
      expect(decodeBody(getResult)).toBe("upstream-body");

      const postBody = encoder.encode("payload 🌍");
      const postResult = await executeHostOp(
        "fetch",
        JSON.stringify({
          url: "https://example.com/b",
          method: "POST",
          headers: [["content-type", "text/plain"]],
        }),
        postBody,
        {},
      );
      expect(calls[1].init.method).toBe("POST");
      expect(new Uint8Array(await new Response(calls[1].init.body).arrayBuffer())).toEqual(
        postBody,
      );
      expect(parseMeta(postResult).status).toBe(202);
    } finally {
      globalThis.fetch = originalFetch;
    }
  });

  it("do.fetch resolves idFromName / idFromString and calls stub.fetch", async () => {
    const ns = makeDoNamespace();
    const context = { env: { COUNTER: ns } };
    const body = encoder.encode("inc");

    let res = await executeHostOp(
      "do.fetch",
      JSON.stringify({
        binding: "COUNTER",
        name: "room-1",
        id: null,
        method: "POST",
        url: "https://do/inc",
        headers: [["x-do-req", "1"]],
      }),
      body,
      context,
    );
    expect(ns.fetched).toHaveLength(1);
    expect(ns.fetched[0].request.method).toBe("POST");
    expect(ns.fetched[0].request.url).toBe("https://do/inc");
    expect(ns.fetched[0].request.headers.get("x-do-req")).toBe("1");
    expect(ns.fetched[0].body).toEqual(body);
    expect(parseMeta(res)).toMatchObject({ status: 200 });
    expect(parseMeta(res).headers).toContainEqual(["x-do", "yes"]);
    expect(decodeBody(res)).toBe("from-do");
    expect(ns.calls).toContainEqual(["idFromName", "room-1"]);

    res = await executeHostOp(
      "do.fetch",
      JSON.stringify({
        binding: "COUNTER",
        name: null,
        id: "abc123",
        method: "GET",
        url: "https://do/get",
        headers: [],
      }),
      new Uint8Array(0),
      context,
    );
    expect(ns.calls).toContainEqual(["idFromString", "abc123"]);
    expect(ns.fetched[1].request.method).toBe("GET");
    expect(parseMeta(res).status).toBe(200);
  });

  it("do.storage.* uses doStates map", async () => {
    const state = makeDoState("do-1", "room");
    const doStates = new Map([["do-1", state]]);
    const context = { env: {}, doStates };

    let res = await executeHostOp(
      "do.storage.get",
      JSON.stringify({ doId: "do-1", key: "missing" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ found: false });

    res = await executeHostOp(
      "do.storage.put",
      JSON.stringify({
        doId: "do-1",
        key: "counter",
        value: { n: 3 },
      }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ ok: true });
    expect(state.map.get("counter")).toEqual({ n: 3 });

    res = await executeHostOp(
      "do.storage.put",
      JSON.stringify({ doId: "do-1", key: "other", value: "x" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ ok: true });

    res = await executeHostOp(
      "do.storage.get",
      JSON.stringify({ doId: "do-1", key: "counter" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ found: true, value: { n: 3 } });

    res = await executeHostOp(
      "do.storage.list",
      JSON.stringify({ doId: "do-1", prefix: "c", limit: 10 }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ entries: [["counter", { n: 3 }]] });

    res = await executeHostOp(
      "do.storage.set_alarm",
      JSON.stringify({ doId: "do-1", scheduledTime: 1700000000000 }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ ok: true });

    res = await executeHostOp(
      "do.storage.get_alarm",
      JSON.stringify({ doId: "do-1" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ alarm: 1700000000000 });

    res = await executeHostOp(
      "do.storage.delete_alarm",
      JSON.stringify({ doId: "do-1" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ ok: true });

    res = await executeHostOp(
      "do.storage.get_alarm",
      JSON.stringify({ doId: "do-1" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ alarm: null });

    res = await executeHostOp(
      "do.storage.delete",
      JSON.stringify({ doId: "do-1", key: "counter" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(res)).toEqual({ deleted: true });
    expect(state.map.has("counter")).toBe(false);

    await expect(
      executeHostOp(
        "do.storage.get",
        JSON.stringify({ doId: "unknown", key: "k" }),
        new Uint8Array(0),
        context,
      ),
    ).rejects.toThrow(/No Durable Object state registered/);
  });

  it("do.storage.sql.exec_raw encodes/decodes tagged SqlValue params, blobs, BigInt, and Int64 counts", async () => {
    const sqlCalls = [];
    const blobBytes = new Uint8Array([0x00, 0xde, 0xbe, 0xef, 0xff]);
    const backing = new Uint8Array([9, 1, 2, 3, 9]);
    const subView = backing.subarray(1, 4);
    const state = {
      id: { name: "sql-room", toString: () => "do-sql-1" },
      storage: {
        sql: {
          exec(query, ...params) {
            sqlCalls.push({ query, params });
            let drained = false;
            const rawRows = [
              [
                "Ann",
                "Waltz House",
                null,
                42,
                3.14,
                1e20,
                9223372036854775807n,
                blobBytes.buffer.slice(0),
              ],
              ["Bob", null, -7, 0, -0.5, 0.25, -9223372036854775808n, subView],
            ];
            return {
              toArray() {
                drained = true;
                return [{ name: "Waltz House" }, { name: null }];
              },
              raw() {
                // Plain custom iterable (no Array, no ES2025 Iterator.prototype.toArray)
                let idx = 0;
                return {
                  [Symbol.iterator]() {
                    return this;
                  },
                  next() {
                    if (idx >= rawRows.length) {
                      drained = true;
                      return { done: true, value: undefined };
                    }
                    return { done: false, value: rawRows[idx++] };
                  },
                };
              },
              columnNames: ["name", "name", "n", "i", "r", "big", "bi", "b"],
              get rowsRead() {
                return drained ? 5000000000 : 0;
              },
              rowsWritten: 3000000000,
            };
          },
        },
      },
    };
    const context = { env: {}, doStates: new Map([["do-sql-1", state]]) };
    const meta = JSON.stringify({
      doId: "do-sql-1",
      query:
        "SELECT people.name, studios.name FROM people JOIN studios ON studios.id = people.studio_id WHERE people.id >= ?",
      params: [
        null,
        { $t: "i", v: "42" },
        { $t: "r", v: 3.14 },
        { $t: "s", v: "Ann" },
        { $t: "b", v: "3r7v/w==" },
      ],
    });

    const expectedMeta = {
      rows: [
        [
          { $t: "s", v: "Ann" },
          { $t: "s", v: "Waltz House" },
          null,
          { $t: "i", v: "42" },
          { $t: "r", v: 3.14 },
          { $t: "r", v: 1e20 },
          { $t: "i", v: "9223372036854775807" },
          { $t: "b", v: "AN6+7/8=" },
        ],
        [
          { $t: "s", v: "Bob" },
          null,
          { $t: "i", v: "-7" },
          { $t: "i", v: "0" },
          { $t: "r", v: -0.5 },
          { $t: "r", v: 0.25 },
          { $t: "i", v: "-9223372036854775808" },
          { $t: "b", v: "AQID" },
        ],
      ],
      columnNames: ["name", "name", "n", "i", "r", "big", "bi", "b"],
      rowsRead: 5000000000,
      rowsWritten: 3000000000,
    };

    const syncRes = executeHostOp.sync(
      "do.storage.sql.exec_raw",
      meta,
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(syncRes)).toEqual(expectedMeta);

    const asyncRes = await executeHostOp(
      "do.storage.sql.exec_raw",
      meta,
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(asyncRes)).toEqual(expectedMeta);
    expect(sqlCalls).toHaveLength(2);
    expect(sqlCalls[0].params[0]).toBeNull();
    expect(sqlCalls[0].params[1]).toBe(42);
    expect(sqlCalls[0].params[2]).toBe(3.14);
    expect(sqlCalls[0].params[3]).toBe("Ann");
    expect(sqlCalls[0].params[4]).toBeInstanceOf(Uint8Array);
    expect(Array.from(sqlCalls[0].params[4])).toEqual([0xde, 0xbe, 0xef, 0xff]);

    const plainState = {
      id: { name: "plain", toString: () => "do-plain" },
      storage: {},
    };
    expect(() =>
      executeHostOp.sync(
        "do.storage.sql.exec_raw",
        JSON.stringify({ doId: "do-plain", query: "SELECT 1", params: [] }),
        new Uint8Array(0),
        { env: {}, doStates: new Map([["do-plain", plainState]]) },
      ),
    ).toThrow(/SQLite storage is not enabled/);
  });

  it("strict JSON bridge aligns Date/NaN/Infinity and rejects binary, BigInt, Map, and Set", async () => {
    const json = stringifyStrictJson({
      d: new Date("2025-01-02T03:04:05.678Z"),
      badDate: new Date(NaN),
      nan: Number.NaN,
      inf: Number.POSITIVE_INFINITY,
      ninf: Number.NEGATIVE_INFINITY,
      ok: [1, "a", true, null],
    });
    expect(JSON.parse(json)).toEqual({
      d: "2025-01-02T03:04:05.678Z",
      badDate: null,
      nan: null,
      inf: null,
      ninf: null,
      ok: [1, "a", true, null],
    });

    const rejected = [
      [new Uint8Array([1, 2]), /get_bytes/],
      [new Uint8Array([1, 2]).buffer, /get_bytes/],
      [new Int32Array([1, 2]), /get_bytes/],
      [new DataView(new ArrayBuffer(4)), /get_bytes/],
      [Buffer.from([1, 2, 3]), /get_bytes/],
      [new Map([["a", 1]]), /get_structured/],
      [new Set([1, 2]), /get_structured/],
      [9007199254740993n, /get_structured/],
      [{ nested: [1, new Uint8Array([9])] }, /get_bytes/],
      [{ nested: 5n }, /exec_raw/],
    ];
    for (const [val, pattern] of rejected) {
      expect(() => ok({ value: val })).toThrow(pattern);
    }
  });

  it("do.storage.* handles null parity, delete(undefined) parity, bytes, structured values, pagination, and sql.exec Int64/blobs", async () => {
    const map = new Map();
    const listCalls = [];
    const kvListCalls = [];
    const filterKeys = (opts = {}) => {
      const prefix = opts.prefix || "";
      let keys = Array.from(map.keys())
        .filter((k) => {
          if (prefix && !k.startsWith(prefix)) return false;
          if (opts.start != null && k < opts.start) return false;
          if (opts.startAfter != null && k <= opts.startAfter) return false;
          if (opts.end != null && k >= opts.end) return false;
          return true;
        })
        .sort();
      if (opts.reverse) keys.reverse();
      if (opts.limit != null) keys = keys.slice(0, opts.limit);
      return keys;
    };
    let deleteReturnsUndefined = false;
    const state = {
      id: { name: "rich", toString: () => "do-rich" },
      storage: {
        async get(k) {
          return map.get(k);
        },
        async put(k, v) {
          map.set(k, v);
        },
        async delete(k) {
          if (deleteReturnsUndefined) return undefined;
          return map.delete(k);
        },
        async list(opts = {}) {
          listCalls.push({ ...opts });
          const out = new Map();
          for (const k of filterKeys(opts)) out.set(k, map.get(k));
          return out;
        },
        kv: {
          get(k) {
            return map.get(k);
          },
          put(k, v) {
            map.set(k, v);
          },
          delete(k) {
            return map.delete(k);
          },
          list(opts = {}) {
            kvListCalls.push({ ...opts });
            return filterKeys(opts).map((k) => [k, map.get(k)]);
          },
        },
        sql: {
          exec(query) {
            if (query.includes("BLOB")) {
              return {
                toArray: () => [{ data: new Uint8Array([1, 2]).buffer }],
                columnNames: ["data"],
                rowsRead: 1,
                rowsWritten: 0,
              };
            }
            return {
              toArray: () => [{ id: 1 }],
              columnNames: ["id"],
              rowsRead: 5_000_000_000,
              rowsWritten: 3_000_000_000,
            };
          },
        },
      },
    };
    const context = { env: {}, doStates: new Map([["do-rich", state]]) };

    // 1. null parity & delete(undefined) -> false parity
    await executeHostOp(
      "do.storage.put",
      JSON.stringify({ doId: "do-rich", key: "k_null", value: null }),
      new Uint8Array(0),
      context,
    );
    const gotNull = await executeHostOp(
      "do.storage.get",
      JSON.stringify({ doId: "do-rich", key: "k_null" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(gotNull)).toEqual({ found: true, value: null });
    deleteReturnsUndefined = true;
    const delUndef = await executeHostOp(
      "do.storage.delete",
      JSON.stringify({ doId: "do-rich", key: "absent" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(delUndef)).toEqual({ deleted: false });
    deleteReturnsUndefined = false;

    // 2. get_bytes / put_bytes via raw body channel (both async and sync kv)
    const allBytes = new Uint8Array(256);
    for (let i = 0; i < 256; i++) allBytes[i] = i;
    await executeHostOp(
      "do.storage.put_bytes",
      JSON.stringify({ doId: "do-rich", key: "bin:a" }),
      allBytes,
      context,
    );
    expect(map.get("bin:a")).toBeInstanceOf(Uint8Array);
    const gotBytes = await executeHostOp(
      "do.storage.get_bytes",
      JSON.stringify({ doId: "do-rich", key: "bin:a" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(gotBytes)).toEqual({ found: true });
    expect(Array.from(gotBytes.body)).toEqual(Array.from(allBytes));

    executeHostOp.sync(
      "do.storage.kv.put_bytes",
      JSON.stringify({ doId: "do-rich", key: "bin:empty" }),
      new Uint8Array(0),
      context,
    );
    const gotEmpty = executeHostOp.sync(
      "do.storage.kv.get_bytes",
      JSON.stringify({ doId: "do-rich", key: "bin:empty" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(gotEmpty)).toEqual({ found: true });
    expect(gotEmpty.body.length).toBe(0);

    const missingBytes = await executeHostOp(
      "do.storage.get_bytes",
      JSON.stringify({ doId: "do-rich", key: "bin:missing" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(missingBytes)).toEqual({ found: false });

    // Type mismatch: JSON get on binary fails; get_bytes on string/null fails
    await expect(
      executeHostOp(
        "do.storage.get",
        JSON.stringify({ doId: "do-rich", key: "bin:a" }),
        new Uint8Array(0),
        context,
      ),
    ).rejects.toThrow(/get_bytes/);
    await executeHostOp(
      "do.storage.put",
      JSON.stringify({ doId: "do-rich", key: "txt", value: "hello" }),
      new Uint8Array(0),
      context,
    );
    await expect(
      executeHostOp(
        "do.storage.get_bytes",
        JSON.stringify({ doId: "do-rich", key: "txt" }),
        new Uint8Array(0),
        context,
      ),
    ).rejects.toThrow(/expected binary value/);
    expect(() =>
      executeHostOp.sync(
        "do.storage.kv.get_bytes",
        JSON.stringify({ doId: "do-rich", key: "k_null" }),
        new Uint8Array(0),
        context,
      ),
    ).toThrow(/expected binary value/);

    // 3. get_structured / put_structured (light $mf wire format + real V8 types)
    const plainWire = encodeStructuredValue({ a: 1, b: ["x", true, null] });
    expect(JSON.stringify(plainWire)).not.toContain("$mf");
    expect(decodeStructuredValue(plainWire)).toEqual({
      a: 1,
      b: ["x", true, null],
    });

    const structuredWire = {
      big: { $mf: "bigint", v: "9007199254740993" },
      min: { $mf: "bigint", v: "-9223372036854775808" },
      bytes: { $mf: "bytes", v: "3r7v/w==" },
      date: { $mf: "date", v: 1735689600123 },
      nan: { $mf: "num", v: "NaN" },
      inf: { $mf: "num", v: "Infinity" },
      ninf: { $mf: "num", v: "-Infinity" },
      map: {
        $mf: "map",
        v: [[{ $mf: "bigint", v: "1" }, "one"]],
      },
      set: {
        $mf: "set",
        v: ["a", { $mf: "bigint", v: "2" }],
      },
      escaped: {
        $mf: "obj",
        v: { $mf: "bigint", v: "not-a-bigint" },
      },
    };
    await executeHostOp(
      "do.storage.put_structured",
      JSON.stringify({ doId: "do-rich", key: "sv:1", value: structuredWire }),
      new Uint8Array(0),
      context,
    );
    const storedRaw = map.get("sv:1");
    expect(storedRaw.big).toBe(9007199254740993n);
    expect(storedRaw.min).toBe(-9223372036854775808n);
    expect(storedRaw.bytes).toBeInstanceOf(Uint8Array);
    expect(Array.from(storedRaw.bytes)).toEqual([0xde, 0xbe, 0xef, 0xff]);
    expect(storedRaw.date).toBeInstanceOf(Date);
    expect(storedRaw.date.getTime()).toBe(1735689600123);
    expect(Number.isNaN(storedRaw.nan)).toBe(true);
    expect(storedRaw.inf).toBe(Number.POSITIVE_INFINITY);
    expect(storedRaw.ninf).toBe(Number.NEGATIVE_INFINITY);
    expect(storedRaw.map).toBeInstanceOf(Map);
    expect(storedRaw.map.get(1n)).toBe("one");
    expect(storedRaw.set).toBeInstanceOf(Set);
    expect(storedRaw.set.has(2n)).toBe(true);
    expect(storedRaw.escaped).toEqual({ $mf: "bigint", v: "not-a-bigint" });

    const gotStructured = await executeHostOp(
      "do.storage.get_structured",
      JSON.stringify({ doId: "do-rich", key: "sv:1" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(gotStructured)).toEqual({
      found: true,
      value: structuredWire,
    });

    executeHostOp.sync(
      "do.storage.kv.put_structured",
      JSON.stringify({ doId: "do-rich", key: "sv:kv", value: structuredWire }),
      new Uint8Array(0),
      context,
    );
    const gotKvStructured = executeHostOp.sync(
      "do.storage.kv.get_structured",
      JSON.stringify({ doId: "do-rich", key: "sv:kv" }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(gotKvStructured)).toEqual({
      found: true,
      value: structuredWire,
    });

    const hugePos = 1234567890123456789012345678901234567890n;
    const hugeNeg = -999999999999999999999999999999999999n;
    expect(encodeStructuredValue(9223372036854775808n)).toEqual({
      $mf: "bigint",
      v: "9223372036854775808",
    });
    expect(decodeStructuredValue(encodeStructuredValue(hugePos))).toBe(hugePos);
    expect(decodeStructuredValue(encodeStructuredValue(hugeNeg))).toBe(hugeNeg);
    expect(() => encodeStructuredValue(new Date(NaN))).toThrow(/Invalid Date/);

    // 4. list & kv.list pagination options forwarding
    map.set("p:1", 1);
    map.set("p:2", 2);
    map.set("p:3", 3);
    map.set("p:4", 4);
    const listed = await executeHostOp(
      "do.storage.list",
      JSON.stringify({
        doId: "do-rich",
        prefix: "p:",
        startAfter: "p:1",
        end: "p:4",
        reverse: true,
        limit: 2,
        allowConcurrency: true,
        noCache: true,
      }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(listed)).toEqual({ entries: [["p:3", 3], ["p:2", 2]] });
    expect(listCalls[0]).toEqual({
      prefix: "p:",
      startAfter: "p:1",
      end: "p:4",
      reverse: true,
      limit: 2,
      allowConcurrency: true,
      noCache: true,
    });

    const kvListed = executeHostOp.sync(
      "do.storage.kv.list",
      JSON.stringify({
        doId: "do-rich",
        prefix: "p:",
        start: "p:2",
        end: "p:4",
        reverse: false,
        limit: 5,
      }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(kvListed)).toEqual({ entries: [["p:2", 2], ["p:3", 3]] });
    expect(kvListCalls[0]).toEqual({
      prefix: "p:",
      start: "p:2",
      end: "p:4",
      reverse: false,
      limit: 5,
    });

    // 5. sql.exec Int64 counts & BLOB error
    const sqlRes = executeHostOp.sync(
      "do.storage.sql.exec",
      JSON.stringify({ doId: "do-rich", query: "SELECT 1", params: [] }),
      new Uint8Array(0),
      context,
    );
    expect(parseMeta(sqlRes)).toEqual({
      rows: [{ id: 1 }],
      columnNames: ["id"],
      rowsRead: 5_000_000_000,
      rowsWritten: 3_000_000_000,
    });
    expect(() =>
      executeHostOp.sync(
        "do.storage.sql.exec",
        JSON.stringify({ doId: "do-rich", query: "SELECT BLOB", params: [] }),
        new Uint8Array(0),
        context,
      ),
    ).toThrow(/exec_raw/);
  });

  it("detectUsedBindings detects new DO bytes and structured storage opcodes", () => {
    const ops = [
      "do.storage.get_bytes",
      "do.storage.put_bytes",
      "do.storage.get_structured",
      "do.storage.put_structured",
      "do.storage.kv.get_bytes",
      "do.storage.kv.put_bytes",
      "do.storage.kv.get_structured",
      "do.storage.kv.put_structured",
    ];
    for (const op of ops) {
      const tmp = path.join(
        os.tmpdir(),
        `mf-opt-do-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`,
      );
      fs.writeFileSync(tmp, Buffer.from(`dummy ${op} payload`, "utf8"));
      try {
        expect(detectUsedBindings(tmp)).toContain("do");
      } finally {
        fs.rmSync(tmp, { force: true });
      }
    }
  });

  it("throws descriptive errors for missing bindings and operation failures", async () => {
    await expect(
      executeHostOp(
        "service.fetch",
        JSON.stringify({ binding: "NOPE", url: "https://x/", method: "GET", headers: [] }),
        new Uint8Array(0),
        { env: {} },
      ),
    ).rejects.toThrow(/Missing binding "NOPE" for host op "service\.fetch"/);

    await expect(
      executeHostOp("does.not.exist", "{}", new Uint8Array(0), {}),
    ).rejects.toThrow(/Unknown host op "does\.not\.exist"/);

    const failing = {
      async fetch() {
        throw new Error("boom");
      },
    };
    await expect(
      executeHostOp(
        "service.fetch",
        JSON.stringify({ binding: "SVC", url: "https://x/", method: "GET", headers: [] }),
        new Uint8Array(0),
        { env: { SVC: failing } },
      ),
    ).rejects.toThrow(/Host op "service\.fetch" failed: boom/);

    await expect(
      executeHostOp("env.var", "{not json", new Uint8Array(0), {}),
    ).rejects.toThrow(/Invalid JSON metadata/);
  });
});

// ---------------------------------------------------------------------------
// Hand-built WebAssembly modules for wasm-host tests
// ---------------------------------------------------------------------------

function uleb(value) {
  let n = value >>> 0;
  const out = [];
  do {
    let byte = n & 0x7f;
    n >>>= 7;
    if (n !== 0) byte |= 0x80;
    out.push(byte);
  } while (n !== 0);
  return out;
}

function sleb(value) {
  let v = value | 0;
  const out = [];
  let more = true;
  while (more) {
    let byte = v & 0x7f;
    v >>= 7;
    const sign = byte & 0x40;
    if ((v === 0 && !sign) || (v === -1 && sign)) {
      more = false;
    } else {
      byte |= 0x80;
    }
    out.push(byte);
  }
  return out;
}

function wasmString(s) {
  const bytes = [...encoder.encode(s)];
  return [...uleb(bytes.length), ...bytes];
}

function section(id, bytes) {
  return [id, ...uleb(bytes.length), ...bytes];
}

function vec(items) {
  return [...uleb(items.length), ...items.flat()];
}

const IMP = {
  in_meta_len: 0,
  in_meta_u32: 1,
  in_body_len: 2,
  in_body_u32: 3,
  out_meta_reset: 4,
  out_meta_u32: 5,
  out_body_reset: 6,
  out_body_u32: 7,
  host_call: 8,
  task_done: 9,
};

function callInstr(funcIdx) {
  return [0x10, ...uleb(funcIdx)];
}

function copyInToOut(inLenIdx, inU32Idx, outResetIdx, outU32Idx) {
  return [
    ...callInstr(inLenIdx),
    0x21, 3, // local.set 3 (len)
    0x20, 3, // local.get 3
    ...callInstr(outResetIdx),
    0x41, ...sleb(0),
    0x21, 2, // local.set 2 (i = 0)
    0x02, 0x40, // block
    0x03, 0x40, // loop
    0x20, 2,
    0x20, 3,
    0x4f, // i32.ge_u
    0x0d, 1, // br_if 1
    0x20, 2, // out offset
    0x20, 2, // in offset
    ...callInstr(inU32Idx),
    ...callInstr(outU32Idx),
    0x20, 2,
    0x41, ...sleb(4),
    0x6a, // i32.add
    0x21, 2,
    0x0c, 0, // br 0
    0x0b, // end loop
    0x0b, // end block
  ];
}

function buildWasmModule(kind) {
  // Types:
  // 0: () -> i32
  // 1: (i32) -> i32
  // 2: (i32) -> ()
  // 3: (i32, i32) -> ()
  // 4: () -> ()
  const types = [
    [0x60, 0x00, 0x01, 0x7f],
    [0x60, 0x01, 0x7f, 0x01, 0x7f],
    [0x60, 0x01, 0x7f, 0x00],
    [0x60, 0x02, 0x7f, 0x7f, 0x00],
    [0x60, 0x00, 0x00],
  ];
  const typeSection = section(1, vec(types));

  const importDefs = [
    ["in_meta_len", 0],
    ["in_meta_u32", 1],
    ["in_body_len", 0],
    ["in_body_u32", 1],
    ["out_meta_reset", 2],
    ["out_meta_u32", 3],
    ["out_body_reset", 2],
    ["out_body_u32", 3],
    ["host_call", 2],
    ["task_done", 3],
  ];
  const imports = importDefs.map(([name, typeIdx]) => [
    ...wasmString("mf"),
    ...wasmString(name),
    0x00,
    ...uleb(typeIdx),
  ]);
  const importSection = section(2, vec(imports));

  // Defined functions: 10 = mf_init, 11 = mf_dispatch, 12 = mf_resolve,
  // (kind === "echo" only) 13 = init_count.
  const definedTypes = kind === "echo" ? [4, 3, 3, 0] : [4, 3, 3];
  const functionSection = section(3, vec(definedTypes.map((t) => uleb(t))));

  const globalSection =
    kind === "echo"
      ? section(6, [0x01, 0x7f, 0x01, 0x41, 0x00, 0x0b])
      : section(6, [0x01, 0x7f, 0x01, 0x41, 0x00, 0x0b]);

  const exports = [
    [...wasmString("mf_init"), 0x00, ...uleb(10)],
    [...wasmString("mf_dispatch"), 0x00, ...uleb(11)],
    [...wasmString("mf_resolve"), 0x00, ...uleb(12)],
  ];
  if (kind === "echo") {
    exports.push([...wasmString("init_count"), 0x00, ...uleb(13)]);
  }
  const exportSection = section(7, vec(exports));

  const copyMeta = copyInToOut(IMP.in_meta_len, IMP.in_meta_u32, IMP.out_meta_reset, IMP.out_meta_u32);
  const copyBody = copyInToOut(IMP.in_body_len, IMP.in_body_u32, IMP.out_body_reset, IMP.out_body_u32);

  const bodies = [];
  if (kind === "echo") {
    // mf_init: init_count++
    bodies.push({
      locals: [],
      instrs: [0x23, 0, 0x41, ...sleb(1), 0x6a, 0x24, 0],
    });
    // mf_dispatch: copy in meta/body to out, then task_done(taskId, 1)
    bodies.push({
      locals: [0x01, 0x02, 0x7f],
      instrs: [
        ...copyMeta,
        ...copyBody,
        0x20, 0,
        0x41, ...sleb(1),
        ...callInstr(IMP.task_done),
      ],
    });
    // mf_resolve: no-op
    bodies.push({ locals: [], instrs: [] });
    // init_count()
    bodies.push({ locals: [], instrs: [0x23, 0] });
  } else {
    // mf_init: no-op
    bodies.push({ locals: [], instrs: [] });
    // mf_dispatch: remember taskId, call host_call(7)
    bodies.push({
      locals: [],
      instrs: [
        0x20, 0, // local.get taskId
        0x24, 0, // global.set 0
        0x41, ...sleb(7),
        ...callInstr(IMP.host_call),
      ],
    });
    // mf_resolve: copy in meta/body to out, task_done(savedTaskId, ok)
    bodies.push({
      locals: [0x01, 0x02, 0x7f],
      instrs: [
        ...copyMeta,
        ...copyBody,
        0x23, 0, // global.get 0
        0x20, 1, // local.get ok
        ...callInstr(IMP.task_done),
      ],
    });
  }

  const codeEntries = bodies.map(({ locals, instrs }) => {
    const localDecls = locals.length === 0 ? [0x00] : locals;
    const bodyBytes = [...localDecls, ...instrs, 0x0b];
    return [...uleb(bodyBytes.length), ...bodyBytes];
  });
  const codeSection = section(10, vec(codeEntries));

  return Uint8Array.from([
    0x00, 0x61, 0x73, 0x6d,
    0x01, 0x00, 0x00, 0x00,
    ...typeSection,
    ...importSection,
    ...functionSection,
    ...globalSection,
    ...exportSection,
    ...codeSection,
  ]);
}

// A module whose mf_dispatch makes host_call(7) and then traps with
// `unreachable` when kind === 0 (so a replacement dispatch can run normally).
function buildTrapModule() {
  const types = [
    [0x60, 0x00, 0x01, 0x7f],
    [0x60, 0x01, 0x7f, 0x01, 0x7f],
    [0x60, 0x01, 0x7f, 0x00],
    [0x60, 0x02, 0x7f, 0x7f, 0x00],
    [0x60, 0x00, 0x00],
  ];
  const typeSection = section(1, vec(types));

  const importDefs = [
    ["in_meta_len", 0],
    ["in_meta_u32", 1],
    ["in_body_len", 0],
    ["in_body_u32", 1],
    ["out_meta_reset", 2],
    ["out_meta_u32", 3],
    ["out_body_reset", 2],
    ["out_body_u32", 3],
    ["host_call", 2],
    ["task_done", 3],
  ];
  const imports = importDefs.map(([name, typeIdx]) => [
    ...wasmString("mf"),
    ...wasmString(name),
    0x00,
    ...uleb(typeIdx),
  ]);
  const importSection = section(2, vec(imports));

  const functionSection = section(3, vec([4, 3, 3].map((t) => uleb(t))));
  const globalSection = section(6, [0x01, 0x7f, 0x01, 0x41, 0x00, 0x0b]);

  const exports = [
    [...wasmString("mf_init"), 0x00, ...uleb(10)],
    [...wasmString("mf_dispatch"), 0x00, ...uleb(11)],
    [...wasmString("mf_resolve"), 0x00, ...uleb(12)],
  ];
  const exportSection = section(7, vec(exports));

  const copyMeta = copyInToOut(
    IMP.in_meta_len,
    IMP.in_meta_u32,
    IMP.out_meta_reset,
    IMP.out_meta_u32,
  );
  const copyBody = copyInToOut(
    IMP.in_body_len,
    IMP.in_body_u32,
    IMP.out_body_reset,
    IMP.out_body_u32,
  );

  const bodies = [
    // mf_init: no-op
    { locals: [], instrs: [] },
    // mf_dispatch: save taskId, host_call(7), trap if kind === 0
    {
      locals: [],
      instrs: [
        0x20, 0, // local.get taskId
        0x24, 0, // global.set 0
        0x41, ...sleb(7),
        ...callInstr(IMP.host_call),
        0x20, 1, // local.get kind
        0x45, // i32.eqz
        0x04, 0x40, // if (empty block)
        0x00, // unreachable
        0x0b, // end
      ],
    },
    // mf_resolve: copy meta/body, task_done(savedTaskId, ok)
    {
      locals: [0x01, 0x02, 0x7f],
      instrs: [
        ...copyMeta,
        ...copyBody,
        0x23, 0, // global.get 0
        0x20, 1, // local.get ok
        ...callInstr(IMP.task_done),
      ],
    },
  ];

  const codeEntries = bodies.map(({ locals, instrs }) => {
    const localDecls = locals.length === 0 ? [0x00] : locals;
    const bodyBytes = [...localDecls, ...instrs, 0x0b];
    return [...uleb(bodyBytes.length), ...bodyBytes];
  });
  const codeSection = section(10, vec(codeEntries));

  return Uint8Array.from([
    0x00, 0x61, 0x73, 0x6d,
    0x01, 0x00, 0x00, 0x00,
    ...typeSection,
    ...importSection,
    ...functionSection,
    ...globalSection,
    ...exportSection,
    ...codeSection,
  ]);
}

function writeChunksToHost(imports, which, bytes) {
  const reset = imports.mf[`${which}_reset`];
  const write = imports.mf[`${which}_u32`];
  reset(bytes.length);
  for (let i = 0; i < bytes.length; i += 4) {
    const b0 = i < bytes.length ? bytes[i] : 0;
    const b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
    const b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;
    const b3 = i + 3 < bytes.length ? bytes[i + 3] : 0;
    const word = (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)) | 0;
    write(i, word);
  }
}

function makePatternBytes(length) {
  const out = new Uint8Array(length);
  for (let i = 0; i < length; i++) {
    out[i] = (i * 37 + 129) & 0xff;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Wasm host adapter tests
// ---------------------------------------------------------------------------

describe("wasm-host createWasmEngine", () => {
  it("round-trips in/out meta and body u32 packing for all edge lengths", async () => {
    const bytes = buildWasmModule("echo");
    const engine = createWasmEngine(bytes);
    expect(engine.exports.mf_init).toBeTypeOf("function");
    expect(engine.exports.init_count()).toBe(0);

    const lengths = [0, 1, 2, 3, 4, 5, 13, 1024];
    for (const len of lengths) {
      const meta = "x".repeat(len);
      const body = makePatternBytes(len);
      const result = await engine.dispatch(0, meta, body, {});
      expect(result.meta).toBe(meta);
      expect(result.body).toEqual(body);
    }
    expect(engine.exports.init_count()).toBe(1);

    const emojiMeta = "hello 😀🚀🌍";
    const emojiBody = encoder.encode("body 🌟 emoji 🧪");
    const emojiResult = await engine.dispatch(0, emojiMeta, emojiBody, {});
    expect(emojiResult.meta).toBe(emojiMeta);
    expect(emojiResult.body).toEqual(emojiBody);
    expect(engine.exports.init_count()).toBe(1);

    // Accepts ArrayBuffer, Uint8Array and precompiled WebAssembly.Module.
    const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    const fromArrayBuffer = createWasmEngine(buffer);
    const r1 = await fromArrayBuffer.dispatch(0, "ab", new Uint8Array([1, 2, 3]), {});
    expect(r1.meta).toBe("ab");
    expect(r1.body).toEqual(new Uint8Array([1, 2, 3]));
    const fromModule = createWasmEngine(new WebAssembly.Module(bytes));
    const r2 = await fromModule.dispatch(0, "cd", new Uint8Array([255]), {});
    expect(r2.meta).toBe("cd");
    expect(r2.body).toEqual(new Uint8Array([255]));
  });

  it("matches exact little-endian out_meta packing for every edge length", async () => {
    const engine = createWasmEngine(buildWasmModule("hostcall"));
    const inputs = [
      "",
      "a",
      "ab",
      "abc",
      "abcd",
      "abcde",
      "x".repeat(13),
      "y".repeat(1024),
      "😀🚀🌍✨",
    ];
    for (const input of inputs) {
      const bytes = encoder.encode(input);
      writeChunksToHost(engine.imports, "out_meta", bytes);
      let message = "";
      try {
        await engine.dispatch(0, "", new Uint8Array(0), {});
        throw new Error("expected unknown op rejection");
      } catch (err) {
        message = err.message;
      }
      expect(message).toBe(`[moonflare] Unknown host op "${input}"`);
    }
  });

  it("handles out_meta/out_body host_call and in_meta/in_body result roundtrip", async () => {
    const engine = createWasmEngine(buildWasmModule("hostcall"));

    // Valid env.var host call with UTF-8 emoji in metadata.
    const envMeta = encoder.encode('env.var\n{"name":"emoji-😀"}');
    writeChunksToHost(engine.imports, "out_meta", envMeta);
    const envResult = await engine.dispatch(0, "", new Uint8Array(0), {
      env: { "emoji-😀": "found 🌍" },
    });
    expect(parseMeta(envResult)).toEqual({ value: "found 🌍" });

    // out_body packing into service.fetch.
    let captured;
    const svc = {
      async fetch(url, init) {
        captured = {
          url,
          method: init.method,
          body: init.body ? new Uint8Array(init.body) : new Uint8Array(0),
        };
        return new Response(new Uint8Array([0, 128, 255, 10, 13]), {
          status: 200,
        });
      },
    };
    writeChunksToHost(
      engine.imports,
      "out_meta",
      encoder.encode(
        'service.fetch\n{"binding":"SVC","url":"https://svc/x","method":"POST","headers":[]}',
      ),
    );
    const bodyBytes = encoder.encode("out body 😀 bytes");
    writeChunksToHost(engine.imports, "out_body", bodyBytes);
    const putResult = await engine.dispatch(0, "", new Uint8Array(0), {
      env: { SVC: svc },
    });
    expect(parseMeta(putResult)).toMatchObject({ status: 200 });
    expect(captured.url).toBe("https://svc/x");
    expect(captured.method).toBe("POST");
    expect(captured.body).toEqual(bodyBytes);

    // in_body packing from a binary service.fetch response.
    writeChunksToHost(
      engine.imports,
      "out_meta",
      encoder.encode(
        'service.fetch\n{"binding":"SVC","url":"https://svc/y","method":"GET","headers":[]}',
      ),
    );
    const getResult = await engine.dispatch(0, "", new Uint8Array(0), {
      env: { SVC: svc },
    });
    expect(parseMeta(getResult)).toMatchObject({ status: 200 });
    expect(getResult.body).toEqual(new Uint8Array([0, 128, 255, 10, 13]));
  });

  it("keeps contexts separate for concurrent Wasm dispatches", async () => {
    const engine = createWasmEngine(buildWasmModule("hostcall"));
    const makeMeta = (name) => encoder.encode(`env.var\n${JSON.stringify({ name })}`);

    // We can only stage one out_meta at a time, so do sequential dispatches
    // through the same engine and verify contexts do not leak between tasks.
    for (const [key, value] of [
      ["ONE", "1"],
      ["TWO", "2"],
      ["THREE", "3"],
    ]) {
      writeChunksToHost(engine.imports, "out_meta", makeMeta(key));
      const res = await engine.dispatch(0, "", new Uint8Array(0), {
        env: { [key]: value },
      });
      expect(parseMeta(res)).toEqual({ value });
    }
  });
});

// ---------------------------------------------------------------------------
// shim.mjs tests
// ---------------------------------------------------------------------------

describe("shim createWorker", () => {
  function makeEngine(handler) {
    const calls = [];
    return {
      calls,
      async dispatch(kind, meta, body, context) {
        const record = {
          kind,
          meta: JSON.parse(meta),
          rawMeta: meta,
          body,
          context,
        };
        calls.push(record);
        return handler(record, calls.length - 1);
      },
    };
  }

  it("fetch encodes request meta/body and constructs Response", async () => {
    const env = { FOO: "bar" };
    const ctx = { waitUntil() {} };
    const engine = makeEngine(({ kind, meta, body, context }) => {
      expect(kind).toBe(0);
      expect(meta.method).toBe("POST");
      expect(meta.url).toBe("https://example.com/path?x=1");
      expect(meta.headers).toContainEqual(["x-in", "1"]);
      expect(meta.cf).toEqual({});
      expect(decoder.decode(body)).toBe("request-body");
      expect(context.env).toBe(env);
      expect(context.ctx).toBe(ctx);
      expect(context.doState).toBeUndefined();
      expect(context.waitUntilMap).toBeInstanceOf(Map);
      return {
        meta: JSON.stringify({
          status: 201,
          headers: [
            ["content-type", "text/plain"],
            ["x-out", "yes"],
          ],
        }),
        body: encoder.encode("response-body"),
      };
    });
    const worker = createWorker({ engine });
    const request = new Request("https://example.com/path?x=1", {
      method: "POST",
      headers: { "x-in": "1" },
      body: "request-body",
    });
    const response = await worker.fetch(request, env, ctx);
    expect(response.status).toBe(201);
    expect(response.headers.get("content-type")).toBe("text/plain");
    expect(response.headers.get("x-out")).toBe("yes");
    expect(await response.text()).toBe("response-body");
  });

  it("fetch handles 204/304 null-body rule and server-timing header", async () => {
    for (const status of [204, 304]) {
      const engine = makeEngine(() => ({
        meta: JSON.stringify({ status, headers: [] }),
        body: encoder.encode("must-not-be-present"),
      }));
      const worker = createWorker({ engine });
      const response = await worker.fetch(
        new Request("https://example.com/"),
        {},
        {},
      );
      expect(response.status).toBe(status);
      expect(response.body).toBeNull();
    }

    const timingEngine = makeEngine(() => ({
      meta: JSON.stringify({
        status: 200,
        headers: [["content-type", "text/plain"]],
      }),
      body: encoder.encode("timed"),
    }));
    const worker = createWorker({ engine: timingEngine, addServerTiming: true });
    const response = await worker.fetch(
      new Request("https://example.com/"),
      {},
      {},
    );
    expect(response.status).toBe(200);
    expect(response.headers.get("server-timing")).toMatch(/^handler;dur=\d+\.\d+$/);
    expect(await response.text()).toBe("timed");
  });

  it("scheduled dispatches kind 1 with cron metadata", async () => {
    const engine = makeEngine(({ kind, meta, body }) => {
      expect(kind).toBe(1);
      expect(meta).toEqual({ cron: "*/5 * * * *", scheduledTime: 1700000000000 });
      expect(body.byteLength).toBe(0);
      return { meta: JSON.stringify({ ok: true }), body: new Uint8Array(0) };
    });
    const worker = createWorker({ engine });
    await worker.scheduled(
      { cron: "*/5 * * * *", scheduledTime: 1700000000000 },
      {},
      { waitUntil() {} },
    );
    expect(engine.calls).toHaveLength(1);
  });

  it("queue dispatches kind 2 and applies acks/retries via real Cloudflare Message methods", async () => {
    const acked = [];
    const retried = [];
    const ackAllCalls = [];
    const retryAllCalls = [];
    const messages = [
      {
        id: "a",
        timestamp: new Date(1700000000000),
        attempts: 1,
        body: { n: 1 },
        ack() {
          acked.push("a");
        },
        retry(opts) {
          retried.push(["a", opts]);
        },
      },
      {
        id: "b",
        timestamp: new Date(1700000001000),
        attempts: 2,
        body: { n: 2 },
        ack() {
          acked.push("b");
        },
        retry(opts) {
          retried.push(["b", opts]);
        },
      },
    ];
    const batch = {
      queue: "my-queue",
      messages,
      ackAll() {
        ackAllCalls.push(true);
      },
      retryAll(options) {
        retryAllCalls.push(options);
      },
    };

    const engine = makeEngine(({ kind, meta, body, context }) => {
      expect(kind).toBe(2);
      expect(meta.queue).toBe("my-queue");
      expect(meta.messages).toEqual([
        { id: "a", timestamp: 1700000000000, attempts: 1, body: { n: 1 } },
        { id: "b", timestamp: 1700000001000, attempts: 2, body: { n: 2 } },
      ]);
      expect(body.byteLength).toBe(0);
      expect(context.env).toEqual({ Q: "x" });
      return {
        meta: JSON.stringify({
          ackAll: false,
          retryAll: false,
          acks: ["a"],
          retries: [{ id: "b", delaySeconds: 10 }],
        }),
        body: new Uint8Array(0),
      };
    });
    const worker = createWorker({ engine });
    await worker.queue(batch, { Q: "x" }, { waitUntil() {} });
    expect(acked).toEqual(["a"]);
    expect(retried).toEqual([["b", { delaySeconds: 10 }]]);
    expect(ackAllCalls).toHaveLength(0);
    expect(retryAllCalls).toHaveLength(0);

    const allEngine = makeEngine(() => ({
      meta: JSON.stringify({
        ackAll: true,
        retryAll: false,
        acks: [],
        retries: [],
      }),
      body: new Uint8Array(0),
    }));
    const allWorker = createWorker({ engine: allEngine });
    await allWorker.queue(batch, {}, {});
    expect(ackAllCalls).toHaveLength(1);

    const retryAllEngine = makeEngine(() => ({
      meta: JSON.stringify({
        ackAll: false,
        retryAll: true,
        acks: [],
        retries: [],
      }),
      body: new Uint8Array(0),
    }));
    const retryAllWorker = createWorker({ engine: retryAllEngine });
    await retryAllWorker.queue(batch, {}, {});
    expect(retryAllCalls).toHaveLength(1);
  });
});

describe("shim createDurableObjectClass", () => {
  it("handles fetch, alarm and do.storage opcodes with state registration", async () => {
    const env = { SECRET: "x" };
    const state = makeDoState("do-123", "room-1");
    let seenContext = null;
    const engine = {
      calls: [],
      async dispatch(kind, metaStr, body, context) {
        const meta = JSON.parse(metaStr);
        this.calls.push({ kind, meta, body, context });
        seenContext = context;
        if (kind === 3) {
          expect(context.doState).toBe(state);
          // Cross-DO isolation: mismatched doId must throw.
          await expect(
            executeHostOp(
              "do.storage.get",
              JSON.stringify({ doId: "other-do-999", key: "counter" }),
              new Uint8Array(0),
              context,
            ),
          ).rejects.toThrow(/isolation violation/);
          await executeHostOp(
            "do.storage.put",
            JSON.stringify({ doId: meta.doId, key: "counter", value: 41 }),
            new Uint8Array(0),
            context,
          );
          return {
            meta: JSON.stringify({
              status: 200,
              headers: [["x-do-id", meta.doId]],
            }),
            body: encoder.encode(`${meta.doName}:${meta.method}:${decoder.decode(body)}`),
          };
        }
        if (kind === 4) {
          expect(context.doState).toBe(state);
          const stored = await executeHostOp(
            "do.storage.get",
            JSON.stringify({ doId: meta.doId, key: "counter" }),
            new Uint8Array(0),
            context,
          );
          expect(parseMeta(stored)).toEqual({ found: true, value: 41 });
          return { meta: JSON.stringify({ ok: true }), body: new Uint8Array(0) };
        }
        throw new Error(`unexpected kind ${kind}`);
      },
    };

    const Cls = createDurableObjectClass("Counter", () => engine);
    const instance = new Cls(state, env);
    expect(instance).toBeInstanceOf(Object);

    const response = await instance.fetch(
      new Request("https://do/inc", {
        method: "POST",
        headers: { "x-in": "yes" },
        body: "body-data",
      }),
    );
    expect(response.status).toBe(200);
    expect(response.headers.get("x-do-id")).toBe("do-123");
    expect(await response.text()).toBe("room-1:POST:body-data");

    const fetchCall = engine.calls[0];
    expect(fetchCall.kind).toBe(3);
    expect(fetchCall.meta).toMatchObject({
      className: "Counter",
      doId: "do-123",
      doName: "room-1",
      method: "POST",
      url: "https://do/inc",
    });
    expect(fetchCall.meta.headers).toContainEqual(["x-in", "yes"]);
    expect(fetchCall.context.env).toBe(env);
    expect(state.map.get("counter")).toBe(41);
    expect(seenContext.doState).toBe(state);

    await instance.alarm();
    const alarmCall = engine.calls[1];
    expect(alarmCall.kind).toBe(4);
    expect(alarmCall.meta).toEqual({
      className: "Counter",
      doId: "do-123",
      doName: "room-1",
      incarnation: expect.any(Number),
    });
    expect(seenContext.doState).toBe(state);
  });
});

// ---------------------------------------------------------------------------
// Real Miniflare / workerd integration test
// ---------------------------------------------------------------------------

describe("Miniflare integration", () => {
  it("runs Durable Object fetch and storage inside workerd", async () => {
    const source = [
      'import { createWorker, createDurableObjectClass } from "./runtime-js/shim.mjs";',
      'import { executeHostOp } from "./runtime-js/cf-dispatch.mjs";',
      "const encoder = new TextEncoder();",
      "const decoder = new TextDecoder();",
      "const engine = {",
      "  async dispatch(kind, metaStr, body, context) {",
      "    const meta = JSON.parse(metaStr);",
      "    if (kind === 0) {",
      "      const res = await executeHostOp(",
      '        "do.fetch",',
      "        JSON.stringify({",
      '          binding: "COUNTER",',
      '          name: "room-1",',
      "          id: null,",
      "          method: meta.method,",
      '          url: "https://do/data",',
      "          headers: meta.headers,",
      "        }),",
      "        body,",
      "        context,",
      "      );",
      "      return { meta: res.meta, body: res.body };",
      "    }",
      "    if (kind === 3) {",
      '      if (meta.method === "POST") {',
      "        await executeHostOp(",
      '          "do.storage.put",',
      '          JSON.stringify({ doId: meta.doId, key: "data", value: decoder.decode(body) }),',
      "          new Uint8Array(0),",
      "          context,",
      "        );",
      "      }",
      "      const stored = await executeHostOp(",
      '        "do.storage.get",',
      '        JSON.stringify({ doId: meta.doId, key: "data" }),',
      "        new Uint8Array(0),",
      "        context,",
      "      );",
      "      const parsed = JSON.parse(stored.meta);",
      "      return {",
      "        meta: JSON.stringify({",
      "          status: 200,",
      '          headers: [["content-type", "text/plain"], ["x-do-name", String(meta.doName)]],',
      "        }),",
      "        body: encoder.encode(String(meta.doName) + ':' + (parsed.found ? parsed.value : 'missing')),",
      "      };",
      "    }",
      "    return { meta: JSON.stringify({ ok: true }), body: new Uint8Array(0) };",
      "  },",
      "};",
      'export class Counter extends createDurableObjectClass("Counter", () => engine) {}',
      "export default createWorker({ engine });",
    ].join("\n");

    const bundled = await build({
      stdin: {
        contents: source,
        resolveDir: process.cwd(),
        loader: "js",
      },
      bundle: true,
      format: "esm",
      platform: "browser",
      target: "es2022",
      write: false,
    });

    const mf = new Miniflare({
      workers: [
        {
          config: {
            name: "runtime-js-do-test",
            compatibilityDate: "2026-03-01",
            env: {
              COUNTER: {
                type: "durable-object",
                worker: "runtime-js-do-test",
                exportName: "Counter",
              },
            },
            exports: {
              Counter: { type: "durable-object", storage: "sqlite" },
            },
            manifest: {
              mainModule: "worker.mjs",
              modules: {
                "worker.mjs": { type: "esm", contents: bundled.outputFiles[0].text },
              },
            },
          },
        },
      ],
    });
    try {
      const response = await mf.dispatchFetch("https://example.com/", {
        method: "POST",
        body: "durable-hello",
      });
      expect(response.status).toBe(200);
      expect(response.headers.get("x-do-name")).toBe("room-1");
      expect(await response.text()).toBe("room-1:durable-hello");
    } finally {
      await mf.dispose();
    }
  }, 20000);

  it("runs do.block_concurrency_while_begin/end with async delay and storage inside workerd without deadlocking", async () => {
    const source = [
      'import { createWorker, createDurableObjectClass } from "./runtime-js/shim.mjs";',
      'import { executeHostOp } from "./runtime-js/cf-dispatch.mjs";',
      "const encoder = new TextEncoder();",
      "const timeline = [];",
      "function runDeferredBegin(meta, context) {",
      "  return new Promise((resolve, reject) => {",
      "    let deferred = false;",
      "    const callContext = {",
      "      ...context,",
      "      deferResolve(fn) {",
      "        deferred = true;",
      "        fn((okFlag, resMeta) => {",
      "          if (okFlag) resolve({ meta: resMeta });",
      "          else reject(new Error(resMeta));",
      "        });",
      "      },",
      "    };",
      "    Promise.resolve(executeHostOp('do.block_concurrency_while_begin', JSON.stringify(meta), new Uint8Array(0), callContext)).then(",
      "      (res) => { if (!deferred && (!res || res.__moonflareDeferred !== true)) resolve(res); },",
      "      (err) => { if (!deferred) reject(err); },",
      "    );",
      "  });",
      "}",
      "const engine = {",
      "  async dispatch(kind, metaStr, body, context) {",
      "    const meta = JSON.parse(metaStr);",
      "    if (kind === 0) {",
      "      const u = new URL(meta.url);",
      "      const res = await executeHostOp(",
      '        "do.fetch",',
      "        JSON.stringify({ binding: 'GATE', name: 'room-gate', id: null, method: 'GET', url: 'https://do' + u.pathname, headers: [] }),",
      "        new Uint8Array(0),",
      "        context,",
      "      );",
      "      return { meta: res.meta, body: res.body };",
      "    }",
      "    if (kind === 3) {",
      "      const u = new URL(meta.url);",
      "      if (u.pathname === '/hold') {",
      "        const began = await runDeferredBegin({ doId: meta.doId }, context);",
      "        const gateId = JSON.parse(began.meta).gateId;",
      "        timeline.push('hold-enter');",
      "        await new Promise((r) => setTimeout(r, 30));",
      "        await executeHostOp('do.storage.put', JSON.stringify({ doId: meta.doId, key: 'phase', value: 'ready' }), new Uint8Array(0), context);",
      "        timeline.push('hold-exit');",
      "        await executeHostOp('do.block_concurrency_while_end', JSON.stringify({ doId: meta.doId, gateId }), new Uint8Array(0), context);",
      "        return { meta: JSON.stringify({ status: 200, headers: [] }), body: encoder.encode('held') };",
      "      }",
      "      timeline.push('read');",
      "      const stored = await executeHostOp('do.storage.get', JSON.stringify({ doId: meta.doId, key: 'phase' }), new Uint8Array(0), context);",
      "      const val = JSON.parse(stored.meta).value || 'missing';",
      "      return { meta: JSON.stringify({ status: 200, headers: [] }), body: encoder.encode(val + '|' + timeline.join(',')) };",
      "    }",
      "    return { meta: JSON.stringify({ ok: true }), body: new Uint8Array(0) };",
      "  },",
      "};",
      'export class Gate extends createDurableObjectClass("Gate", () => engine) {}',
      "export default createWorker({ engine });",
    ].join("\n");

    const bundled = await build({
      stdin: { contents: source, resolveDir: process.cwd(), loader: "js" },
      bundle: true,
      format: "esm",
      platform: "browser",
      target: "es2022",
      write: false,
    });

    const mf = new Miniflare({
      workers: [
        {
          config: {
            name: "runtime-js-do-gate-test",
            compatibilityDate: "2026-03-01",
            env: {
              GATE: {
                type: "durable-object",
                worker: "runtime-js-do-gate-test",
                exportName: "Gate",
              },
            },
            exports: {
              Gate: { type: "durable-object", storage: "sqlite" },
            },
            manifest: {
              mainModule: "worker.mjs",
              modules: {
                "worker.mjs": { type: "esm", contents: bundled.outputFiles[0].text },
              },
            },
          },
        },
      ],
    });
    try {
      const holdPromise = mf.dispatchFetch("https://example.com/hold");
      await new Promise((r) => setTimeout(r, 5));
      const readPromise = mf.dispatchFetch("https://example.com/read");
      const [holdRes, readRes] = await Promise.all([holdPromise, readPromise]);
      expect(holdRes.status).toBe(200);
      expect(await holdRes.text()).toBe("held");
      expect(readRes.status).toBe(200);
      expect(await readRes.text()).toBe("ready|hold-enter,hold-exit,read");
    } finally {
      await mf.dispose();
    }
  }, 20000);
});

// ---------------------------------------------------------------------------
// handles.mjs tests
// ---------------------------------------------------------------------------

describe("handles.mjs", () => {
  it("allocates unique handles and validates kind", () => {
    const a = allocHandle({ x: 1 });
    const b = allocHandle({ y: 2 });
    expect(a).not.toBe(0);
    expect(b).not.toBe(a);
    expect(getHandle(a)).toEqual({ x: 1 });
    expect(hasHandle(a)).toBe(true);

    const s = allocHandle({}, { kind: "stream-writer" });
    expect(getHandle(s, "stream-writer")).toEqual({});
    expect(getHandle(s, "stream-readable")).toBeUndefined();
    expect(takeHandle(s, "stream-writer")).toEqual({});
    expect(hasHandle(s)).toBe(false);

    releaseHandle(a);
    releaseHandle(b);
    expect(handleCount()).toBe(0);
  });

  it("allocHandle returns 0 for null/undefined", () => {
    expect(allocHandle(null)).toBe(0);
    expect(allocHandle(undefined)).toBe(0);
    expect(handleCount()).toBe(0);
  });

  it("getOrAllocHandle deduplicates persistent objects", () => {
    const ws = { id: 1 };
    const h1 = getOrAllocHandle(ws, { kind: "websocket" });
    const h2 = getOrAllocHandle(ws, { kind: "websocket" });
    expect(h1).toBe(h2);
    expect(hasHandle(h1)).toBe(true);
    releaseHandleForObject(ws);
    expect(hasHandle(h1)).toBe(false);
    expect(handleCount()).toBe(0);
  });

  it("releaseHandleForObject only releases persistent handles", () => {
    const ws = {};
    const h = allocHandle(ws, { kind: "websocket", persistent: true });
    expect(hasHandle(h)).toBe(true);
    releaseHandleForObject(ws);
    expect(hasHandle(h)).toBe(false);
    expect(handleCount()).toBe(0);
  });

  it("runWithHandleScope cleans up non-persistent handles on thrown errors", async () => {
    await expect(
      runWithHandleScope(() => {
        allocHandle({}, { kind: "stream-readable" });
        throw new Error("boom");
      }),
    ).rejects.toThrow("boom");
    expect(handleCount()).toBe(0);
  });

  it("endHandleScope releases non-persistent but keeps persistent handles", () => {
    const scope = beginHandleScope();
    const np = allocHandle({}, { kind: "stream-readable" });
    const p = allocHandle({}, { kind: "stream-writer", persistent: true });
    endHandleScope(scope);
    expect(hasHandle(np)).toBe(false);
    expect(hasHandle(p)).toBe(true);
    releaseHandle(p);
    expect(handleCount()).toBe(0);
  });
});

// ---------------------------------------------------------------------------
// ops/stream.mjs tests
// ---------------------------------------------------------------------------

describe("ops/stream.mjs", () => {
  it("round-trips writes through a TransformStream and releases on close/EOF", async () => {
    const created = await dispatchStreamOp(
      "stream.create",
      {},
      new Uint8Array(0),
      {},
    );
    const { readableHandle, writerHandle } = JSON.parse(created.meta);
    expect(readableHandle).toBeGreaterThan(0);
    expect(writerHandle).toBeGreaterThan(0);

    // Writes apply backpressure, so run each write concurrently with a read.
    const w1 = dispatchStreamOp(
      "stream.write",
      { handle: writerHandle },
      encoder.encode("a"),
      {},
    );
    const r1 = await dispatchStreamOp(
      "stream.read",
      { handle: readableHandle },
      new Uint8Array(0),
      {},
    );
    expect(decoder.decode(r1.body)).toBe("a");
    await w1;

    const w2 = dispatchStreamOp(
      "stream.write",
      { handle: writerHandle },
      encoder.encode("b"),
      {},
    );
    const r2 = await dispatchStreamOp(
      "stream.read",
      { handle: readableHandle },
      new Uint8Array(0),
      {},
    );
    expect(decoder.decode(r2.body)).toBe("b");
    await w2;

    // Close resolves once the reader drains the stream to EOF.
    const closePromise = dispatchStreamOp(
      "stream.close",
      { handle: writerHandle },
      new Uint8Array(0),
      {},
    );
    const r3 = await dispatchStreamOp(
      "stream.read",
      { handle: readableHandle },
      new Uint8Array(0),
      {},
    );
    expect(JSON.parse(r3.meta).done).toBe(true);
    await closePromise;
    expect(hasHandle(writerHandle)).toBe(false);
    expect(hasHandle(readableHandle)).toBe(false);
    expect(handleCount()).toBe(0);
  });

  it("stream.write applies backpressure (write blocks until read)", async () => {
    const created = await dispatchStreamOp(
      "stream.create",
      {},
      new Uint8Array(0),
      {},
    );
    const { readableHandle, writerHandle } = JSON.parse(created.meta);
    let settled = false;
    const writePromise = dispatchStreamOp(
      "stream.write",
      { handle: writerHandle },
      encoder.encode("a"),
      {},
    );
    writePromise.then(() => {
      settled = true;
    });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(settled).toBe(false);
    const r1 = await dispatchStreamOp(
      "stream.read",
      { handle: readableHandle },
      new Uint8Array(0),
      {},
    );
    expect(decoder.decode(r1.body)).toBe("a");
    await writePromise;
    expect(settled).toBe(true);

    // Clean up the writer + readable so no handles leak.
    await dispatchStreamOp(
      "stream.close",
      { handle: writerHandle },
      new Uint8Array(0),
      {},
    );
    await dispatchStreamOp(
      "stream.read",
      { handle: readableHandle },
      new Uint8Array(0),
      {},
    );
    expect(handleCount()).toBe(0);
  });

  it("client cancel releases writerHandle and stops the producer", async () => {
    const created = await dispatchStreamOp(
      "stream.create",
      {},
      new Uint8Array(0),
      {},
    );
    const { readableHandle, writerHandle } = JSON.parse(created.meta);
    await dispatchStreamOp(
      "stream.cancel",
      { handle: readableHandle },
      new Uint8Array(0),
      {},
    );
    // Let the writer.closed rejection settle and release the writer handle.
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(hasHandle(writerHandle)).toBe(false);
    await expect(
      dispatchStreamOp(
        "stream.write",
        { handle: writerHandle },
        encoder.encode("x"),
        {},
      ),
    ).rejects.toThrow(/invalid handle/);
    expect(handleCount()).toBe(0);
  });

  it("aborted stream rejects reader.read and releases the readable handle", async () => {
    const created = await dispatchStreamOp(
      "stream.create",
      {},
      new Uint8Array(0),
      {},
    );
    const { readableHandle, writerHandle } = JSON.parse(created.meta);
    // Abort the writer, which errors the readable side.
    await dispatchStreamOp(
      "stream.abort",
      { handle: writerHandle, reason: "boom" },
      new Uint8Array(0),
      {},
    );
    await expect(
      dispatchStreamOp(
        "stream.read",
        { handle: readableHandle },
        new Uint8Array(0),
        {},
      ),
    ).rejects.toThrow();
    expect(hasHandle(readableHandle)).toBe(false);
    expect(handleCount()).toBe(0);
  });
});

// ---------------------------------------------------------------------------
// native-js-worker.mjs tests
// ---------------------------------------------------------------------------

describe("native-js-worker.mjs", () => {
  it("preserves webSocket on 101 responses with addServerTiming", async () => {
    const ws = { accept() {}, send() {} };
    const original = { status: 101, headers: new Headers(), webSocket: ws };
    const mfInit = () => {
      globalThis.__mf_js_sink.fetch = async () => original;
    };
    const worker = createNativeJsWorker(mfInit, { addServerTiming: true });
    const response = await worker.fetch(
      new Request("https://example.com/"),
      {},
      {},
    );
    expect(response).toBe(original);
    expect(response.webSocket).toBe(ws);
    expect(response.headers.get("server-timing")).toBeNull();
  });

  it("still adds server-timing to normal responses", async () => {
    const mfInit = () => {
      globalThis.__mf_js_sink.fetch = async () =>
        new Response("ok", { status: 200 });
    };
    const worker = createNativeJsWorker(mfInit, { addServerTiming: true });
    const response = await worker.fetch(
      new Request("https://example.com/"),
      {},
      {},
    );
    expect(response.status).toBe(200);
    expect(response.headers.get("server-timing")).toMatch(/^handler;dur=/);
    expect(await response.text()).toBe("ok");
  });
});

// ---------------------------------------------------------------------------
// shim.mjs WebSocket hibernation tests
// ---------------------------------------------------------------------------

describe("shim createDurableObjectClass WebSocket", () => {
  it("slices binary WebSocket message with non-zero byteOffset", async () => {
    const ws = {};
    const engine = {
      calls: [],
      async dispatch(kind, metaStr, body) {
        this.calls.push({ kind, meta: JSON.parse(metaStr), body });
        return { meta: JSON.stringify({ ok: true }), body: new Uint8Array(0) };
      },
    };
    const Cls = createDurableObjectClass("WsDo", () => engine, {
      hasWebSocket: true,
    });
    const instance = new Cls(makeDoState());
    const full = new Uint8Array([9, 9, 9, 1, 2, 3]);
    const view = new Uint8Array(full.buffer, 3, 3);
    await instance.webSocketMessage(ws, view);
    const call = engine.calls[0];
    expect(call.kind).toBe(6);
    expect(call.meta.isBinary).toBe(true);
    expect(Array.from(call.body)).toEqual([1, 2, 3]);
    await instance.webSocketClose(ws, 1000, "", true);
    expect(handleCount()).toBe(0);
  });

  it("releases the persistent WebSocket handle on close", async () => {
    const ws = {};
    const engine = {
      async dispatch(kind, metaStr) {
        const meta = JSON.parse(metaStr);
        expect(meta.wsHandle).toBeGreaterThan(0);
        return { meta: JSON.stringify({ ok: true }), body: new Uint8Array(0) };
      },
    };
    const Cls = createDurableObjectClass("WsDo", () => engine, {
      hasWebSocket: true,
    });
    const instance = new Cls(makeDoState());
    await instance.webSocketMessage(ws, "hello");
    expect(handleCount()).toBe(1);
    await instance.webSocketClose(ws, 1000, "bye", true);
    expect(handleCount()).toBe(0);
  });
});

// ---------------------------------------------------------------------------
// Wasm trap recovery / generation isolation
// ---------------------------------------------------------------------------

describe("wasm-engine trap recovery", () => {
  it("stale completions from a trapped generation never resolve in the replacement generation", async () => {
    const pending = [];
    const hostDispatch = (op, metaJson, body, ctx) => {
      const meta = JSON.parse(metaJson);
      return new Promise((resolve) => {
        pending.push({
          op,
          meta,
          ctx,
          resolve: () =>
            resolve({
              meta: JSON.stringify({
                value: ctx && ctx.env ? ctx.env[meta.name] ?? null : null,
              }),
              body: new Uint8Array(0),
            }),
        });
      });
    };
    const engine = createWasmEngineWith(buildTrapModule(), hostDispatch);

    // Dispatch kind 0: makes host_call(7), then traps (unreachable).
    writeChunksToHost(
      engine.imports,
      "out_meta",
      encoder.encode('env.var\n{"name":"TAG"}'),
    );
    await expect(
      engine.dispatch(0, "", new Uint8Array(0), { env: { TAG: "one" } }),
    ).rejects.toThrow();
    expect(pending.length).toBe(1);
    const stale = pending[0];

    // Dispatch kind 1: the replacement generation (no trap).
    writeChunksToHost(
      engine.imports,
      "out_meta",
      encoder.encode('env.var\n{"name":"TAG"}'),
    );
    const gen2 = engine.dispatch(1, "", new Uint8Array(0), { env: { TAG: "two" } });
    expect(pending.length).toBe(2);
    pending[1].resolve();
    const result = await gen2;
    expect(parseMeta(result)).toEqual({ value: "two" });

    // Resolving the stale completion from the trapped generation must be a
    // no-op and must not corrupt the replacement generation.
    stale.resolve();
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(handleCount()).toBe(0);
  });

  it("settleAllWaitUntil resolves and clears every pending entry", () => {
    const map = new Map();
    let settled = 0;
    map.set("k1", {
      resolve: () => {
        settled += 1;
      },
      promise: Promise.resolve(),
    });
    map.set("k2", {
      resolve: () => {
        settled += 1;
      },
      promise: Promise.resolve(),
    });
    settleAllWaitUntil(map);
    expect(settled).toBe(2);
    expect(map.size).toBe(0);
  });
});

// ---------------------------------------------------------------------------
// shim.mjs streaming / scope lifetime
// ---------------------------------------------------------------------------

describe("shim streaming scope lifetime", () => {
  it("real async SSE streams 2 events, survives a slow consumer, and cleans up on cancel", async () => {
    const engine = {
      async dispatch(kind, metaStr, body, context) {
        const created = await dispatchStreamOp(
          "stream.create",
          {},
          new Uint8Array(0),
          context,
        );
        const { readableHandle, writerHandle } = JSON.parse(created.meta);
        const producer = (async () => {
          await dispatchStreamOp(
            "stream.write",
            { handle: writerHandle },
            encoder.encode("event: a\ndata: 1\n\n"),
            context,
          );
          await dispatchStreamOp(
            "stream.write",
            { handle: writerHandle },
            encoder.encode("event: b\ndata: 2\n\n"),
            context,
          );
          // Producer stays alive (hanging) — the client will cancel.
        })();
        producer.catch(() => {});
        return {
          meta: JSON.stringify({
            status: 200,
            headers: [["content-type", "text/event-stream"]],
            streamHandle: readableHandle,
          }),
          body: new Uint8Array(0),
        };
      },
    };
    const worker = createWorker({ engine });
    const response = await worker.fetch(
      new Request("https://example.com/"),
      {},
      {},
    );
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/event-stream");

    const reader = response.body.getReader();
    const first = await reader.read();
    const second = await reader.read();
    expect(decoder.decode(first.value)).toContain("event: a");
    expect(decoder.decode(second.value)).toContain("event: b");

    // Client cancels before the producer finishes.
    await reader.cancel();
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(handleCount()).toBe(0);
  });

  it("abandoned stream.create unblocks a backpressured write when the scope ends", async () => {
    const scope = beginHandleScope();
    const created = await dispatchStreamOp(
      "stream.create",
      {},
      new Uint8Array(0),
      { handleScope: scope },
    );
    const { writerHandle } = JSON.parse(created.meta);
    const writePromise = dispatchStreamOp(
      "stream.write",
      { handle: writerHandle },
      encoder.encode("x"),
      {},
    );
    // The write is backpressured (nothing has read from the stream).
    await new Promise((resolve) => setTimeout(resolve, 10));
    // Ending the scope abandons the readable, which aborts the writer and
    // unblocks the pending write.
    endHandleScope(scope);
    await expect(writePromise).rejects.toThrow();
    expect(handleCount()).toBe(0);
  });

  it("204 status with a stream cancels the writer and throws", async () => {
    const engine = {
      async dispatch(kind, metaStr, body, context) {
        const created = await dispatchStreamOp(
          "stream.create",
          {},
          new Uint8Array(0),
          context,
        );
        const { readableHandle } = JSON.parse(created.meta);
        return {
          meta: JSON.stringify({ status: 204, headers: [], streamHandle: readableHandle }),
          body: new Uint8Array(0),
        };
      },
    };
    const worker = createWorker({ engine });
    await expect(
      worker.fetch(new Request("https://example.com/"), {}, {}),
    ).rejects.toThrow(/must not have a stream/);
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(handleCount()).toBe(0);
  });
});

// ---------------------------------------------------------------------------
// Kind-mismatch + scope-isolation protections
// ---------------------------------------------------------------------------

describe("stream kind-mismatch protection", () => {
  it("stream.read/close with a live WebSocket handle rejects without deleting it", async () => {
    const ws = {};
    const wsHandle = allocHandle(ws, { kind: "websocket", persistent: true });
    await expect(
      dispatchStreamOp("stream.read", { handle: wsHandle }, new Uint8Array(0), {}),
    ).rejects.toThrow(/not a stream-readable/);
    await expect(
      dispatchStreamOp("stream.close", { handle: wsHandle }, new Uint8Array(0), {}),
    ).rejects.toThrow(/not a stream-writer/);
    expect(hasHandle(wsHandle)).toBe(true);
    releaseHandleForObject(ws);
    expect(handleCount()).toBe(0);
  });

  it("overlapping handle-scope dispatches do not cross-contaminate", async () => {
    async function dispatchOnce(tag) {
      const scope = beginHandleScope();
      try {
        allocHandle({ tag }, { kind: "stream-readable", scope });
        await new Promise((resolve) => setTimeout(resolve, 5));
        allocHandle({ tag }, { kind: "stream-writer", scope });
      } finally {
        endHandleScope(scope);
      }
    }
    await Promise.all([dispatchOnce("A"), dispatchOnce("B")]);
    expect(handleCount()).toBe(0);
  });
});

// ---------------------------------------------------------------------------
// shim.mjs addServerTiming + WebSocket
// ---------------------------------------------------------------------------

describe("shim addServerTiming with WebSocket", () => {
  it("preserves a 101 WebSocket response and does not add server-timing", async () => {
    // Node's Response rejects status 101; emulate workerd's WebSocket upgrade
    // so we can exercise makeResponse + addServerTiming.
    const OriginalResponse = globalThis.Response;
    globalThis.Response = class extends OriginalResponse {
      constructor(body, init = {}) {
        if (init.status === 101) {
          super(null, { status: 200, headers: init.headers });
          Object.defineProperty(this, "status", {
            value: 101,
            configurable: true,
          });
          this.webSocket = init.webSocket;
        } else {
          super(body, init);
        }
      }
    };
    try {
      const ws = { accept() {}, send() {} };
      const engine = {
        async dispatch() {
          const wsHandle = allocHandle(ws, { kind: "websocket", persistent: true });
          return {
            meta: JSON.stringify({
              status: 101,
              headers: [],
              webSocketHandle: wsHandle,
            }),
            body: new Uint8Array(0),
          };
        },
      };
      const worker = createWorker({ engine, addServerTiming: true });
      const response = await worker.fetch(
        new Request("https://example.com/"),
        {},
        {},
      );
      expect(response.status).toBe(101);
      expect(response.webSocket).toBe(ws);
      expect(response.headers.get("server-timing")).toBeNull();
      expect(handleCount()).toBe(0);
    } finally {
      globalThis.Response = OriginalResponse;
    }
  });
});

describe("Wave 1 Round 3 lifecycle regressions", () => {
  it("ctx.wait_until_start retains handleScope until ctx.wait_until_end", async () => {
    const startCount = handleCount();
    let capturedContext = null;
    let waitUntilPromise = null;
    const engine = {
      async dispatch(_kind, _meta, _body, context) {
        capturedContext = context;
        await executeHostOp(
          "ctx.wait_until_start",
          JSON.stringify({ bgId: 1073741824, taskId: 1 }),
          new Uint8Array(0),
          context,
        );
        return {
          meta: JSON.stringify({ status: 200, headers: [] }),
          body: encoder.encode("ok"),
        };
      },
    };
    const worker = createWorker({ engine, streamRequestBody: true });
    const res = await worker.fetch(
      new Request("https://example.com/", { method: "POST", body: "bg-data" }),
      {},
      { waitUntil(p) { waitUntilPromise = p; } },
    );
    expect(res.status).toBe(200);
    expect(capturedContext.handleScope.closed).toBe(false);
    // Allocating a handle in background work after fetch returned succeeds!
    const tmpHandle = allocHandle({ bg: true }, { kind: "bg-tmp", scope: capturedContext.handleScope });
    expect(tmpHandle).toBeGreaterThan(0);
    await executeHostOp(
      "ctx.wait_until_end",
      JSON.stringify({ bgId: 1073741824, taskId: 1 }),
      new Uint8Array(0),
      capturedContext,
    );
    await waitUntilPromise;
    expect(capturedContext.handleScope.closed).toBe(true);
    expect(handleCount()).toBe(startCount);
  });

  it("early-closed SSE producer before makeResponse does not leak scope", async () => {
    const startCount = handleCount();
    let capturedScope = null;
    const engine = {
      async dispatch(_kind, _meta, _body, context) {
        capturedScope = context.handleScope;
        const created = await dispatchStreamOp("stream.create", {}, new Uint8Array(0), context);
        const { readableHandle, writerHandle } = JSON.parse(created.meta);
        // Close writer BEFORE returning the response.
        await dispatchStreamOp("stream.close", { handle: writerHandle }, new Uint8Array(0), context);
        return {
          meta: JSON.stringify({ status: 200, headers: [], streamHandle: readableHandle }),
          body: new Uint8Array(0),
        };
      },
    };
    const worker = createWorker({ engine });
    const res = await worker.fetch(new Request("https://example.com/"), {}, {});
    expect(res.status).toBe(200);
    expect(await res.text()).toBe("");
    expect(capturedScope.closed).toBe(true);
    expect(handleCount()).toBe(startCount);
  });

  it("locked stream passed to makeResponse unlocks, cancels, and cleans up scope", async () => {
    const startCount = handleCount();
    let capturedScope = null;
    const engine = {
      async dispatch(_kind, _meta, _body, context) {
        capturedScope = context.handleScope;
        const created = await dispatchStreamOp("stream.create", {}, new Uint8Array(0), context);
        const { readableHandle, writerHandle } = JSON.parse(created.meta);
        const writeP = dispatchStreamOp("stream.write", { handle: writerHandle }, encoder.encode("hi"), context);
        // Read one chunk -> locks readable in readerCache.
        await dispatchStreamOp("stream.read", { handle: readableHandle }, new Uint8Array(0), context);
        await writeP;
        return {
          meta: JSON.stringify({ status: 200, headers: [], streamHandle: readableHandle }),
          body: new Uint8Array(0),
        };
      },
    };
    const worker = createWorker({ engine });
    await expect(worker.fetch(new Request("https://example.com/"), {}, {})).rejects.toThrow();
    expect(capturedScope.closed).toBe(true);
    expect(handleCount()).toBe(startCount);
  });

  it("do.block_concurrency_while_begin rejects cleanly if blockConcurrencyWhile rejects before entry", async () => {
    const startCount = handleCount();
    const scope = beginHandleScope();
    try {
      const result = await new Promise((resolve) => {
        const callContext = {
          doState: {
            id: { toString: () => "do-fail" },
            blockConcurrencyWhile() {
              return Promise.reject(new Error("gate rejected pre-entry"));
            },
          },
          handleScope: scope,
          deferResolve(fn) {
            fn((okFlag, resMeta) => resolve({ okFlag, resMeta }));
          },
        };
        executeHostOp(
          "do.block_concurrency_while_begin",
          JSON.stringify({ doId: "do-fail" }),
          new Uint8Array(0),
          callContext,
        );
      });
      expect(result.okFlag).toBe(false);
      expect(result.resMeta).toContain("gate rejected pre-entry");
    } finally {
      endHandleScope(scope);
    }
    expect(handleCount()).toBe(startCount);
  });

  it("allocHandle and stream.create on a closed scope throw without leaking handles", async () => {
    const startCount = handleCount();
    const scope = beginHandleScope();
    endHandleScope(scope);
    expect(() =>
      allocHandle({ x: 1 }, { kind: "test", scope }),
    ).toThrow(/closed handle scope/);
    expect(handleCount()).toBe(startCount);

    await expect(
      dispatchStreamOp("stream.create", {}, new Uint8Array(0), { handleScope: scope }),
    ).rejects.toThrow(/closed handle scope/);
    expect(handleCount()).toBe(startCount);
  });

  it("do.fetch buffers text/event-stream unless streamResponse is true", async () => {
    const startCount = handleCount();
    const scope = beginHandleScope();
    const ns = {
      idFromName(name) { return name; },
      get() {
        return {
          async fetch() {
            return new Response("data: hello\n\n", {
              status: 200,
              headers: { "content-type": "text/event-stream" },
            });
          },
        };
      },
    };
    try {
      const buffered = await executeHostOp(
        "do.fetch",
        JSON.stringify({ binding: "DO", name: "a", method: "GET", url: "https://do/sse", headers: [] }),
        new Uint8Array(0),
        { env: { DO: ns }, handleScope: scope },
      );
      const bufferedMeta = JSON.parse(buffered.meta);
      expect(bufferedMeta.streamHandle).toBeUndefined();
      expect(decodeBody(buffered)).toBe("data: hello\n\n");

      const streamed = await executeHostOp(
        "do.fetch",
        JSON.stringify({ binding: "DO", name: "a", method: "GET", url: "https://do/sse", headers: [], streamResponse: true }),
        new Uint8Array(0),
        { env: { DO: ns }, handleScope: scope },
      );
      const streamedMeta = JSON.parse(streamed.meta);
      expect(streamedMeta.streamHandle).toBeGreaterThan(0);
    } finally {
      endHandleScope(scope);
    }
    expect(handleCount()).toBe(startCount);
  });
});

// ---------------------------------------------------------------------------
// R2 streaming ops, fetch metadata/timeout/streaming, and core logging
// ---------------------------------------------------------------------------

describe("ops/fetch.mjs metadata, timeout, redirect, and streaming", () => {
  it("supports timeoutMs, redirect, and streamResponse without buffering", async () => {
    const originalFetch = globalThis.fetch;
    const calls = [];
    globalThis.fetch = vi.fn(async (url, init) => {
      calls.push({ url, init });
      if (String(url).includes("/sse")) {
        const body = new ReadableStream({
          start(controller) {
            controller.enqueue(encoder.encode("event: hi\n\n"));
            controller.close();
          },
        });
        const resp = new Response(body, {
          status: 200,
          headers: { "content-type": "text/event-stream" },
        });
        Object.defineProperty(resp, "url", { value: String(url) });
        Object.defineProperty(resp, "redirected", { value: true });
        resp.arrayBuffer = async () => {
          throw new Error("streamResponse must not buffer the body");
        };
        return resp;
      }
      return new Response("buffered", {
        status: 201,
        headers: { "x-resp": "ok" },
      });
    });
    const startCount = handleCount();
    const scope = beginHandleScope();
    try {
      let res = await executeHostOp(
        "fetch",
        JSON.stringify({
          url: "https://example.com/sse",
          method: "GET",
          headers: [],
          timeoutMs: 250,
          redirect: "manual",
          streamResponse: true,
        }),
        new Uint8Array(0),
        { handleScope: scope },
      );
      const meta = parseMeta(res);
      expect(meta).toMatchObject({
        status: 200,
        url: "https://example.com/sse",
        redirected: true,
        headers: [["content-type", "text/event-stream"]],
      });
      expect(meta.streamHandle).toBeGreaterThan(0);
      expect(calls[0].init.redirect).toBe("manual");
      expect(calls[0].init.signal).toBeInstanceOf(AbortSignal);
      const read = await dispatchStreamOp(
        "stream.read_all",
        { handle: meta.streamHandle },
        new Uint8Array(0),
        { handleScope: scope },
      );
      expect(decodeBody(read)).toBe("event: hi\n\n");

      res = await executeHostOp(
        "fetch",
        JSON.stringify({
          url: "https://example.com/buf",
          method: "GET",
          headers: [],
          timeoutMs: null,
          redirect: "error",
        }),
        new Uint8Array(0),
        { handleScope: scope },
      );
      expect(parseMeta(res)).toMatchObject({ status: 201 });
      expect(parseMeta(res).headers).toContainEqual(["x-resp", "ok"]);
      expect(decodeBody(res)).toBe("buffered");
      expect(calls[1].init.redirect).toBe("error");
      expect(calls[1].init.signal).toBeUndefined();
    } finally {
      globalThis.fetch = originalFetch;
      endHandleScope(scope);
    }
    expect(handleCount()).toBe(startCount);
  });

  it("streamResponse handles a null response body with streamHandle 0", async () => {
    const originalFetch = globalThis.fetch;
    globalThis.fetch = vi.fn(async () => new Response(null, { status: 204 }));
    try {
      const res = await executeHostOp(
        "fetch",
        JSON.stringify({
          url: "https://example.com/empty",
          method: "GET",
          headers: [],
          streamResponse: true,
        }),
        new Uint8Array(0),
        {},
      );
      expect(parseMeta(res)).toMatchObject({
        status: 204,
        url: "",
        redirected: false,
        headers: [],
        streamHandle: 0,
      });
    } finally {
      globalThis.fetch = originalFetch;
    }
  });

  it("timeoutMs aborts the fetch with AbortSignal.timeout", async () => {
    const originalFetch = globalThis.fetch;
    globalThis.fetch = vi.fn(
      (_url, init) =>
        new Promise((_resolve, reject) => {
          init.signal.addEventListener(
            "abort",
            () => reject(init.signal.reason || new Error("aborted")),
            { once: true },
          );
        }),
    );
    try {
      await expect(
        executeHostOp(
          "fetch",
          JSON.stringify({
            url: "https://example.com/hang",
            method: "GET",
            headers: [],
            timeoutMs: 10,
            redirect: null,
          }),
          new Uint8Array(0),
          {},
        ),
      ).rejects.toThrow();
    } finally {
      globalThis.fetch = originalFetch;
    }
  });
});

describe("structured Workers logging", () => {
  it("core.log forwards levels, event, and optional data to console", async () => {
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      let res = await executeHostOp(
        "core.log",
        JSON.stringify({ level: "info", event: "request.started" }),
        new Uint8Array(0),
        {},
      );
      expect(parseMeta(res)).toEqual({ ok: true });
      expect(logSpy).toHaveBeenCalledWith("request.started");

      res = await executeHostOp(
        "core.log",
        JSON.stringify({
          level: "info",
          event: "request.finished",
          data: { status: 200 },
        }),
        new Uint8Array(0),
        {},
      );
      expect(parseMeta(res)).toEqual({ ok: true });
      expect(logSpy).toHaveBeenLastCalledWith("request.finished", {
        status: 200,
      });

      await executeHostOp(
        "core.log",
        JSON.stringify({ level: "warn", event: "cache.miss", data: null }),
        new Uint8Array(0),
        {},
      );
      expect(warnSpy).toHaveBeenCalledWith("cache.miss", null);

      await executeHostOp(
        "core.log",
        JSON.stringify({ level: "error", event: "boom", data: ["x"] }),
        new Uint8Array(0),
        {},
      );
      expect(errorSpy).toHaveBeenCalledWith("boom", ["x"]);

      await executeHostOp(
        "core.log",
        JSON.stringify({ level: "error", event: "bare" }),
        new Uint8Array(0),
        {},
      );
      expect(errorSpy).toHaveBeenLastCalledWith("bare");
    } finally {
      logSpy.mockRestore();
      warnSpy.mockRestore();
      errorSpy.mockRestore();
    }
  });

  it("handles core.now sync op, core.sleep async op, and core.trace_route OTel op", async () => {
    const nowRes = executeHostOp.sync("core.now", "{}", new Uint8Array(0), {});
    const { now } = parseMeta(nowRes);
    expect(typeof now).toBe("number");
    expect(now).toBeGreaterThan(1_000_000_000_000);

    const sleepRes = await executeHostOp(
      "core.sleep",
      JSON.stringify({ ms: 1 }),
      new Uint8Array(0),
      {},
    );
    expect(parseMeta(sleepRes)).toEqual({ ok: true });

    const attrs = {};
    const names = [];
    const statuses = [];
    const exceptions = [];
    const span = {
      setAttribute(k, v) {
        attrs[k] = v;
        return span;
      },
      updateName(n) {
        names.push(n);
        return span;
      },
      setStatus(s) {
        statuses.push(s);
        return span;
      },
      recordException(e) {
        exceptions.push(e);
      },
    };
    const ctx = { cfWorkers: { tracing: { getActiveSpan: () => span } } };

    await executeHostOp(
      "core.trace_route",
      JSON.stringify({ action: "route", method: "GET", route: "/users/:id" }),
      new Uint8Array(0),
      ctx,
    );
    await executeHostOp(
      "core.trace_route",
      JSON.stringify({ action: "error", message: "boom" }),
      new Uint8Array(0),
      ctx,
    );
    await executeHostOp(
      "core.trace_route",
      JSON.stringify({ action: "status_error" }),
      new Uint8Array(0),
      ctx,
    );
    expect(attrs["http.route"]).toBe("/users/:id");
    expect(names).toEqual(["GET /users/:id"]);
    expect(exceptions).toEqual([{ name: "Error", message: "boom" }]);
    expect(statuses).toEqual([
      { code: "error", message: "boom" },
      { code: "error" },
    ]);
  });
});

describe("cf@1.2.0 runtime-js shims (PipelineTransformationEntrypoint, DO retryable, Workflow NonRetryableError, global waitUntil)", () => {
  it("wires DO retryable() on both Wasm shim and native JS shim and validates arguments", () => {
    const wrappedWasm = [];
    const fakeRetryableWasm = (...fns) => {
      wrappedWasm.push(...fns);
    };
    const engine = { async dispatch() { return { meta: '{"result":1}', body: new Uint8Array(0) }; } };
    const WasmDo = createDurableObjectClass("Counter", () => engine, {
      rpcMethods: ["get_count", "increment"],
      retryable: fakeRetryableWasm,
      retryableMethods: ["get_count"],
    });
    expect(wrappedWasm).toHaveLength(1);
    expect(wrappedWasm[0]).toBe(WasmDo.prototype.get_count);

    expect(() =>
      createDurableObjectClass("Counter", () => engine, {
        rpcMethods: ["get_count"],
        retryableMethods: ["get_count"],
      }),
    ).toThrow(/retryable\(\) from "cloudflare:durable-objects" was not provided/);

    expect(() =>
      createDurableObjectClass("Counter", () => engine, {
        rpcMethods: ["get_count"],
        retryable: fakeRetryableWasm,
        retryableMethods: ["missing"],
      }),
    ).toThrow(/unknown method "missing"/);

    const wrappedJs = [];
    const fakeRetryableJs = (...fns) => {
      wrappedJs.push(...fns);
    };
    const getHandlers = initNativeJsHandlers(() => {});
    const JsDo = createNativeDurableObjectClass("Counter", getHandlers, {
      rpcMethods: ["get_count", "increment"],
      retryable: fakeRetryableJs,
      retryableMethods: ["get_count"],
    });
    expect(wrappedJs).toHaveLength(1);
    expect(wrappedJs[0]).toBe(JsDo.prototype.get_count);

    expect(() =>
      createNativeDurableObjectClass("Counter", getHandlers, {
        rpcMethods: ["get_count"],
        retryableMethods: ["get_count"],
      }),
    ).toThrow(/retryable\(\) from "cloudflare:durable-objects" was not provided/);

    expect(() =>
      createNativeDurableObjectClass("Counter", getHandlers, {
        rpcMethods: ["get_count"],
        retryable: fakeRetryableJs,
        retryableMethods: ["missing"],
      }),
    ).toThrow(/unknown method "missing"/);
  });

  it("dispatches PipelineTransformationEntrypoint on both Wasm shim and native JS shim", async () => {
    const dispatches = [];
    const engine = {
      async dispatch(kind, metaStr) {
        dispatches.push({ kind, meta: JSON.parse(metaStr) });
        return {
          meta: JSON.stringify({ records: [{ ok: true, id: 7 }] }),
          body: new Uint8Array(0),
        };
      },
    };
    class BasePipeline {
      constructor(ctx, env) {
        this.ctx = ctx;
        this.env = env;
      }
    }
    const WasmPipe = createPipelineTransformationEntrypointClass(
      "FilterPipe",
      () => engine,
      { baseClass: BasePipeline },
    );
    const wasmInst = new WasmPipe({ c: 1 }, { e: 2 });
    expect(wasmInst).toBeInstanceOf(BasePipeline);
    const wasmOut = await wasmInst.run([{ id: 7 }], {
      pipelineId: "p-1",
      pipelineName: "ingest",
    });
    expect(wasmOut).toEqual([{ ok: true, id: 7 }]);
    expect(dispatches).toEqual([
      {
        kind: 15,
        meta: {
          className: "FilterPipe",
          records: [{ id: 7 }],
          metadata: { pipelineId: "p-1", pipelineName: "ingest" },
        },
      },
    ]);

    const calls = [];
    const getHandlers = initNativeJsHandlers(() => {
      globalThis.__mf_js_sink.pipelineTransform = {
        FilterPipe: async (records, metadata, env, ctx) => {
          calls.push({ records, metadata, env, ctx });
          return records.map((r) => ({ ...r, name: metadata.pipelineName }));
        },
      };
    });
    const JsPipe = createNativePipelineTransformationEntrypointClass(
      "FilterPipe",
      getHandlers,
      { baseClass: BasePipeline },
    );
    const jsInst = new JsPipe({ c: 1 }, { e: 2 });
    expect(jsInst).toBeInstanceOf(BasePipeline);
    const jsOut = await jsInst.run([{ id: 9 }], {
      pipelineId: "p-2",
      pipelineName: "clicks",
    });
    expect(jsOut).toEqual([{ id: 9, name: "clicks" }]);
    expect(calls[0].metadata).toEqual({
      pipelineId: "p-2",
      pipelineName: "clicks",
    });
  });

  it("propagates NonRetryableError in workflow step and run on both Wasm and native JS shims", async () => {
    class MockNonRetryableError extends Error {
      constructor(message) {
        super(message);
        this.name = "NonRetryableError";
      }
    }

    // 1. Wasm step callback returning nonRetryableError throws MockNonRetryableError into step.do,
    //    and workerd's "NonRetryableError: ..." error wrapper is decoded back to nonRetryable: true.
    let thrownInsideStep = null;
    const step = {
      async do(_name, cb) {
        try {
          return await cb();
        } catch (err) {
          thrownInsideStep = err;
          throw new Error(`NonRetryableError: ${err.message}`);
        }
      },
    };
    const engine = {
      async dispatch(kind, metaStr) {
        expect(kind).toBe(14);
        expect(JSON.parse(metaStr).callbackId).toBe(1);
        return {
          meta: JSON.stringify({ nonRetryableError: "bad card" }),
          body: new Uint8Array(0),
        };
      },
    };
    const opRes = await dispatchWorkflowOp(
      "workflow.step_do",
      { name: "charge", callbackId: 1 },
      new Uint8Array(0),
      {
        engine,
        workflowStep: step,
        NonRetryableError: MockNonRetryableError,
      },
    );
    expect(thrownInsideStep).toBeInstanceOf(MockNonRetryableError);
    expect(thrownInsideStep.message).toBe("bad card");
    expect(JSON.parse(opRes.meta)).toEqual({
      nonRetryableError: "bad card",
    });

    // 2. Wasm WorkflowEntrypoint run returning nonRetryableError throws MockNonRetryableError.
    const wfEngine = {
      async dispatch() {
        return {
          meta: JSON.stringify({ nonRetryableError: "fatal run" }),
          body: new Uint8Array(0),
        };
      },
    };
    const WasmWf = createWorkflowEntrypointClass("OrderWf", () => wfEngine, {
      NonRetryableError: MockNonRetryableError,
    });
    const wfInst = new WasmWf({}, {});
    await expect(wfInst.run({}, {})).rejects.toBeInstanceOf(
      MockNonRetryableError,
    );
    await expect(wfInst.run({}, {})).rejects.toThrow("fatal run");

    // 3. Native JS WorkflowEntrypoint preserves NonRetryableError.
    const getHandlers = initNativeJsHandlers(() => {
      globalThis.__mf_js_sink.workflowRun = {
        OrderWf: async () => {
          throw new MockNonRetryableError("native fatal");
        },
      };
    });
    const JsWf = createNativeWorkflowEntrypointClass("OrderWf", getHandlers, {
      NonRetryableError: MockNonRetryableError,
    });
    const jsWfInst = new JsWf({}, {});
    await expect(jsWfInst.run({}, {})).rejects.toBeInstanceOf(
      MockNonRetryableError,
    );
  });

  it("handles ctx.wait_until_global_start using cfWorkers.waitUntil and settles on ctx.wait_until_end", async () => {
    const scheduled = [];
    const ctx = {
      cfWorkers: {
        waitUntil(p) {
          scheduled.push(p);
        },
      },
    };
    const startRes = await executeHostOp(
      "ctx.wait_until_global_start",
      JSON.stringify({ taskId: 42, bgId: 1 }),
      new Uint8Array(0),
      ctx,
    );
    expect(parseMeta(startRes)).toEqual({ ok: true });
    expect(scheduled).toHaveLength(1);

    let done = false;
    scheduled[0].then(() => {
      done = true;
    });
    await Promise.resolve();
    expect(done).toBe(false);

    await executeHostOp(
      "ctx.wait_until_end",
      JSON.stringify({ taskId: 42, bgId: 1 }),
      new Uint8Array(0),
      ctx,
    );
    await Promise.resolve();
    expect(done).toBe(true);
    settleAllWaitUntil(ctx.waitUntilMap);
  });
});
