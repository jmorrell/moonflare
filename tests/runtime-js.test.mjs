import { describe, it, expect } from "vitest";
import { build } from "esbuild";
import { Miniflare } from "miniflare";
import {
  createNativeJsWorker,
  initNativeJsHandlers,
  createNativeDurableObjectClass,
  createNativeWorkerEntrypointClass,
  createNativeWorkflowEntrypointClass,
  createNativePipelineTransformationEntrypointClass,
} from "../runtime-js/native-js-worker.mjs";

describe("native-js-worker.mjs", () => {
  it("returns fetch responses untouched (including 101 WebSocket upgrades)", async () => {
    const ws = { accept() {}, send() {} };
    const upgrade = { status: 101, headers: new Headers(), webSocket: ws };
    const upgradeWorker = createNativeJsWorker(() => {
      globalThis.__mf_js_sink.fetch = async () => upgrade;
    });
    const upgradeResp = await upgradeWorker.fetch(
      new Request("https://example.com/"),
      {},
      {},
    );
    expect(upgradeResp).toBe(upgrade);
    expect(upgradeResp.webSocket).toBe(ws);

    const normalWorker = createNativeJsWorker(() => {
      globalThis.__mf_js_sink.fetch = async () =>
        new Response("ok", { status: 201, statusText: "Custom Created" });
    });
    const normalResp = await normalWorker.fetch(
      new Request("https://example.com/"),
      {},
      {},
    );
    expect(normalResp.status).toBe(201);
    expect(normalResp.statusText).toBe("Custom Created");
    expect(await normalResp.text()).toBe("ok");
  });

  it("passes the JS Durable Object instance (`this`) to DO handlers so MoonBit state stays instance-scoped", async () => {
    const seenOwners = [];
    const getHandlers = initNativeJsHandlers(() => {
      globalThis.__mf_js_sink.doFetch = {
        Room: async (_state, _request, _env, owner) => {
          seenOwners.push(owner);
          return new Response("ok");
        },
      };
    });
    const Room = createNativeDurableObjectClass("Room", getHandlers);
    const a = new Room({ id: "1" }, {});
    const b = new Room({ id: "2" }, {});
    await a.fetch(new Request("https://example.com/"));
    await b.fetch(new Request("https://example.com/"));
    expect(seenOwners[0]).toBe(a);
    expect(seenOwners[1]).toBe(b);
    expect(seenOwners[0]).not.toBe(seenOwners[1]);
  });

  it("forwards alarmInfo to Durable Object alarm handlers", async () => {
    let seen = null;
    const getHandlers = initNativeJsHandlers(() => {
      globalThis.__mf_js_sink.doAlarm = {
        Room: async (state, env, owner, alarmInfo) => {
          seen = { state, env, owner, alarmInfo };
        },
      };
    });
    const Room = createNativeDurableObjectClass("Room", getHandlers);
    const inst = new Room({ id: "1" }, { TAG: "x" });
    await inst.alarm({ retryCount: 2, isRetry: true });
    expect(seen.owner).toBe(inst);
    expect(seen.alarmInfo).toEqual({ retryCount: 2, isRetry: true });
  });

  it("dispatches scheduled, queue, tail, and email handlers", async () => {
    const seen = [];
    const worker = createNativeJsWorker(() => {
      globalThis.__mf_js_sink.scheduled = async (controller, env, ctx) => {
        seen.push(["scheduled", controller.cron, env.TAG, Boolean(ctx)]);
      };
      globalThis.__mf_js_sink.queue = async (batch, env, ctx) => {
        seen.push(["queue", batch.queue, env.TAG, Boolean(ctx)]);
      };
      globalThis.__mf_js_sink.tail = async (events, env, ctx) => {
        seen.push(["tail", events.length, env.TAG, Boolean(ctx)]);
      };
      globalThis.__mf_js_sink.email = async (message, env, ctx) => {
        seen.push(["email", message.from, env.TAG, Boolean(ctx)]);
      };
    });

    await worker.scheduled({ cron: "*/5 * * * *" }, { TAG: "s" }, {});
    await worker.queue({ queue: "jobs", messages: [] }, { TAG: "q" }, {});
    await worker.tail([{ outcome: "ok" }, { outcome: "exception" }], { TAG: "t" }, {});
    await worker.email({ from: "a@example.com" }, { TAG: "e" }, {});

    expect(seen).toEqual([
      ["scheduled", "*/5 * * * *", "s", true],
      ["queue", "jobs", "q", true],
      ["tail", 2, "t", true],
      ["email", "a@example.com", "e", true],
    ]);
  });

  it("wires DO retryable() on native JS Durable Objects and validates arguments", () => {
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

  it("dispatches WorkerEntrypoint fetch and RPC methods", async () => {
    class BaseEntrypoint {
      constructor(ctx, env) {
        this.ctx = ctx;
        this.env = env;
      }
    }
    const getHandlers = initNativeJsHandlers(() => {
      globalThis.__mf_js_sink.serviceFetch = {
        Greeter: async (request, env, ctx) =>
          new Response(`${env.PREFIX}:${new URL(request.url).pathname}:${Boolean(ctx)}`),
      };
      globalThis.__mf_js_sink.serviceRpc = {
        Greeter: async (method, args, env, ctx) =>
          `${env.PREFIX}:${method}:${args.join(",")}:${Boolean(ctx)}`,
      };
    });
    const Greeter = createNativeWorkerEntrypointClass("Greeter", getHandlers, {
      baseClass: BaseEntrypoint,
      hasFetch: true,
      rpcMethods: ["hello"],
    });
    const inst = new Greeter({ waitUntil() {} }, { PREFIX: "hi" });
    expect(inst).toBeInstanceOf(BaseEntrypoint);

    const res = await inst.fetch(new Request("https://example.com/world"));
    expect(await res.text()).toBe("hi:/world:true");
    expect(await inst.hello("alice", "bob")).toBe("hi:hello:alice,bob:true");
  });

  it("dispatches PipelineTransformationEntrypoint on native JS shim", async () => {
    class BasePipeline {
      constructor(ctx, env) {
        this.ctx = ctx;
        this.env = env;
      }
    }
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

  it("preserves NonRetryableError in native JS WorkflowEntrypoint", async () => {
    class MockNonRetryableError extends Error {
      constructor(message) {
        super(message);
        this.name = "NonRetryableError";
      }
    }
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

  it("runs native JS Durable Object fetch and storage inside workerd", async () => {
    const source = [
      'import { DurableObject } from "cloudflare:workers";',
      'import { createNativeJsWorker, initNativeJsHandlers, createNativeDurableObjectClass } from "./runtime-js/native-js-worker.mjs";',
      "const mfInit = () => {",
      "  globalThis.__mf_js_sink.fetch = async (request, env) => {",
      '    const stub = env.COUNTER.get(env.COUNTER.idFromName("room-1"));',
      "    return stub.fetch(request);",
      "  };",
      "  globalThis.__mf_js_sink.doFetch = {",
      "    Counter: async (state, request, _env) => {",
      '      if (request.method === "POST") {',
      '        await state.storage.put("data", await request.text());',
      "      }",
      '      const val = (await state.storage.get("data")) ?? "missing";',
      '      return new Response(`${state.id.name}:${val}`, { headers: { "x-do-name": String(state.id.name) } });',
      "    },",
      "  };",
      "};",
      "const getHandlers = initNativeJsHandlers(mfInit);",
      'export const Counter = createNativeDurableObjectClass("Counter", getHandlers, { baseClass: DurableObject, hasFetch: true });',
      "export default createNativeJsWorker(mfInit);",
    ].join("\n");

    const bundled = await build({
      stdin: {
        contents: source,
        resolveDir: process.cwd(),
        loader: "js",
      },
      bundle: true,
      format: "esm",
      platform: "neutral",
      target: "es2022",
      external: ["cloudflare:workers"],
      write: false,
    });

    const mf = new Miniflare({
      workers: [
        {
          config: {
            name: "runtime-js-native-do-test",
            compatibilityDate: "2026-03-01",
            env: {
              COUNTER: {
                type: "durable-object",
                worker: "runtime-js-native-do-test",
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
});
