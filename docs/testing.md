# Testing MoonBit Workers & Durable Objects

MoonFlare supports **two complementary testing layers** on both `js` and `wasm-gc`:

1. **Fast pure-MoonBit unit tests (`moon test`)** using slim in-memory `TestEnv` doubles in `jmorrell/moonflare/testing` (`packages/moonflare/testing`) for HTTP handlers, routers, `Env` vars, `fetch` mocks, and Durable Object storage / SQLite / alarms — zero Node/Vite/Miniflare startup.
2. **Real `workerd` integration, binding, E2E, and Durable Object tests (`vitest` + `@cloudflare/vitest-plugin`)** using Cloudflare's `cloudflare:test` runtime (`SELF.fetch`, direct DO RPC, `runInDurableObject`, `runDurableObjectAlarm`, `evictDurableObject`, `listDurableObjectIds`, `reset`, `WorkerEntrypoint` service RPC, `introspectWorkflowInstance` for Cloudflare Workflows, and real `@cf_sys` platform bindings such as KV, D1, R2, Queues, Cache, Workflows, Pipelines, Secrets Store, Images, and Tracing).

---

## 1. Real `workerd` E2E & Durable Object Tests (`@cloudflare/vitest-plugin`)

Install `@cloudflare/vitest-plugin` alongside `vitest`:

```bash
npm install -D vitest @cloudflare/vitest-plugin
```

Register `moonflareJs()` (or `moonflareWasm()`) before `cloudflareTest({ config: "./cloudflare.config.ts" })` in `vitest.config.ts`:

```ts
// vitest.config.ts
import { defineConfig } from "vitest/config";
import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { moonflareJs } from "moonflare/vite/js";
import { moonflareWasm } from "moonflare/vite/wasm";

const target = process.env.MOONFLARE_TARGET || "js";
const moonflarePlugin =
  target === "wasm-gc"
    ? moonflareWasm({ generateTypes: true })
    : moonflareJs({ generateTypes: true });

export default defineConfig({
  plugins: [
    moonflarePlugin,
    cloudflareTest({
      config: "./cloudflare.config.ts",
      miniflare: {
        compatibilityFlags: ["nodejs_compat"],
      },
    }),
  ],
});
```

> **Tip:** Including `nodejs_compat` in `miniflare.compatibilityFlags` silences Vitest 5's optional `node:inspector` lookup inside `workerd` without changing your production `cloudflare.config.ts`.

### Testing a SQLite Durable Object directly

You can hit your Worker over HTTP with `SELF.fetch`, call MoonBit Durable Object RPC methods directly via `env.<DO>.getByName(...)` or `exports.<DO>.getByName(...)`, inspect the underlying SQLite tables via `runInDurableObject`, and verify persistence across `evictDurableObject`:

```ts
import {
  SELF,
  env,
  evictDurableObject,
  listDurableObjectIds,
  reset,
  runInDurableObject,
} from "cloudflare:test";
import { exports } from "cloudflare:workers";
import { afterEach, describe, expect, it } from "vitest";

describe("Notes SQLite DO", () => {
  afterEach(async () => {
    await reset();
  });

  it("handles HTTP routes via SELF.fetch", async () => {
    const res = await SELF.fetch("http://example.com/boards/e2e/notes", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ title: "Hello", body: "SQLite DO" }),
    });
    expect(res.status).toBe(201);
  });

  it("calls MoonBit DO RPC directly and inspects SQLite storage", async () => {
    const stub = env.NOTES.getByName("direct-room");
    const note = await stub.create_note("Direct RPC", "Stored in SQLite");

    // Inspect the DO's SQLite table directly inside its isolate:
    const rows = await runInDurableObject(stub, async (_instance, state) => {
      return state.storage.sql
        .exec("SELECT id, title, body, done FROM notes ORDER BY id ASC")
        .toArray();
    });
    expect(rows).toHaveLength(1);
    expect(rows[0].title).toBe("Direct RPC");

    // Verify state survives DO eviction:
    await stub.toggle_note(note.id);
    await evictDurableObject(stub);
    expect((await stub.find_note(note.id))?.done).toBe(1);

    // Loopback `cloudflare:workers` exports also work:
    const loopback = exports.Notes.getByName("loopback");
    expect((await loopback.stats()).total).toBe(0);
    expect((await listDurableObjectIds(env.NOTES)).length).toBeGreaterThanOrEqual(2);
  });
});
```

### Testing Durable Object alarms & in-memory state

```ts
import {
  env,
  evictDurableObject,
  runDurableObjectAlarm,
  runInDurableObject,
} from "cloudflare:test";
import { expect, it } from "vitest";

it("runs Counter::alarm() and verifies eviction resets in-memory state", async () => {
  const stub = env.COUNTER.getByName("alarm-room");
  expect(await stub.increment(10)).toBe(10);

  // Schedule an alarm directly in DO storage:
  await runInDurableObject(stub, async (_instance, state) => {
    await state.storage.setAlarm(Date.now() + 60_000);
  });

  // Evict: in-memory counter resets to 0 while persisted storage & alarm survive.
  await evictDurableObject(stub);
  expect((await stub.get_stats("after")).in_memory_calls).toBe(0);

  // Fire the MoonBit `DurableObject::alarm` hook immediately:
  expect(await runDurableObjectAlarm(stub)).toBe(true);
  expect(await stub.get_count()).toBe(0);
});
```

### Testing `WorkerEntrypoint` RPC & `.mbt?wasm`

```ts
import { SELF, env } from "cloudflare:test";
import { expect, it } from "vitest";

it("invokes MathService WorkerEntrypoint RPC and standalone .mbt?wasm", async () => {
  expect(await env.MATH.add(20, 22)).toBe(42);
  expect(await env.MATH.compute({ op: "mul", a: 6, b: 7 })).toEqual({
    op: "mul",
    value: 42,
    label: "6 mul 7 = 42",
  });

  const fibRes = await SELF.fetch("http://example.com/fib?n=10");
  expect(await fibRes.json()).toEqual({ n: 10, result: 55, source: "wasm-compute" });
});
```

### Testing Cloudflare Workflows (`introspectWorkflowInstance`)

`@cloudflare/vitest-plugin` exposes `introspectWorkflowInstance` from `cloudflare:test`, which wraps a workflow binding so you can disable sleeps, mock events, wait for individual durable step results, wait for completion, and inspect the final output:

```ts
import {
  SELF,
  env,
  introspectWorkflowInstance,
} from "cloudflare:test";
import { expect, it } from "vitest";

it("runs OrderWorkflow across do_step, sleep, waitForEvent, and retries", async () => {
  const instanceId = "order-workflow-test-1";
  await using instance = await introspectWorkflowInstance(
    env.ORDER_WORKFLOW,
    instanceId,
  );
  await instance.modify(async (m) => {
    await m.disableSleeps();
    await m.mockEvent({
      type: "order-approved",
      payload: { approvedBy: "qa" },
    });
  });

  const res = await SELF.fetch("http://example.com/orders", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ id: instanceId, orderId: "ord-42", amount: 125 }),
  });
  expect(res.status).toBe(200);
  expect(await res.json()).toEqual({ id: instanceId });

  const validated = await instance.waitForStepResult({ name: "validate-order" });
  expect(validated).toEqual({ orderId: "ord-42", amount: 125, attempt: 1 });

  await instance.waitForStatus("complete");
  expect(await instance.getOutput()).toEqual({
    orderId: "ord-42",
    approvedBy: "qa",
    status: "completed",
    attempt: 1,
  });
});
```

Run the same test suite against either target:

```bash
npx vitest run                        # Native JS (default)
MOONFLARE_TARGET=wasm-gc npx vitest run  # WasmGC
```

See the runnable suites in:
- [examples/cf-do-sqlite/worker.test.ts](../examples/cf-do-sqlite/worker.test.ts)
- [examples/cf-do-rpc/worker.test.ts](../examples/cf-do-rpc/worker.test.ts)
- [examples/cf-service-rpc/worker.test.ts](../examples/cf-service-rpc/worker.test.ts)
- [examples/cf-exports-props/worker.test.ts](../examples/cf-exports-props/worker.test.ts) — loopback `ctx.exports` / `AppExports`, `WorkerEntrypoint::fetch` + `ctx.props()`, and `bindings.json(...)` via `Env::var_json`
- [examples/cf-sys-demo/worker.test.ts](../examples/cf-sys-demo/worker.test.ts) — real `workerd` tests for generated `@cf_sys` bindings (Tracing, KV, Images, Cache, Workflow, Secrets Store, Pipeline, R2, D1, Fetcher) on JS and WasmGC
- [examples/cf-workflows/worker.test.ts](../examples/cf-workflows/worker.test.ts) — Cloudflare Workflows (`WorkflowEntrypoint` + `WorkflowStep`) with `introspectWorkflowInstance` (`disableSleeps`, `waitForStepResult`, `waitForStatus`, `getOutput`) on JS and WasmGC

> **Note on `.mbt` entrypoints and `vpw:warn`:** When `entrypoint` in `cloudflare.config.ts` points directly at `./worker.mbt`, `@cloudflare/vitest-plugin` logs a harmless `[vpw:warn] Failed to statically analyze the exports of ... worker.mbt` warning because its pre-flight export scanner uses esbuild without Vite plugins. Durable Objects declared in `cloudflare.config.ts` (`exports: { Notes: exports.durableObject(...) }`) still work automatically. If you want zero warnings or expose named `WorkerEntrypoint` classes on loopback `exports.*`, use a thin `entry.mjs` re-exporting `./worker.mbt` (as in [examples/cf-service-rpc](../examples/cf-service-rpc/entry.mjs)).

---

## 2. Pure MoonBit Unit Tests (`moon test` + `jmorrell/moonflare/testing`)

For millisecond-fast unit tests of HTTP handlers, routers, `Env` vars, `fetch` mocks, and Durable Object storage / SQLite / alarms without spinning up `workerd`, use `@testing.TestEnv` from `jmorrell/moonflare/testing` (`packages/moonflare/testing`):

```bash
moon test --target js
moon test --target wasm-gc
```

`TestEnv` is intentionally slim: it provides `with_var`, `with_fetch_mock`, `with_do_storage`, `do_context`, `with_sql_handler`, `with_sql_rows`, Durable Object state inspection helpers (`do_storage_put` / `do_storage_get` / `do_storage_list` / `do_storage_delete` / `do_storage_delete_all`, `do_alarm_set` / `do_alarm_get` / `do_alarm_delete`, `sql_exec`), and helper runners (`run`, `run_async`, `dispatch_request`). See [docs/bindings.md](bindings.md#testing-with-testenv) for the full `TestEnv` API.

Real Cloudflare platform bindings live in standalone `@cf_sys` (`jmorrell/cf_sys`) and are tested directly in `workerd` via `@cloudflare/vitest-plugin` rather than mocked in `TestEnv` — see [examples/cf-sys-demo/worker.test.ts](../examples/cf-sys-demo/worker.test.ts) for KV, D1, R2, Queues, Cache, Workflows, Tracing, Pipelines, Secrets Store, Images, and more on both JS and WasmGC.
