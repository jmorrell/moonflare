# Getting Started

MoonFlare is a **MoonBit library + Vite plugin** that compiles the exact same MoonBit Cloudflare Worker to **JS**, **WasmGC**, or **Wasm**, integrated directly with Cloudflare's **`cf` CLI** and **`@cloudflare/vite-plugin` v2**.

> All examples target MoonBit **v1.0-rc2** syntax. Remember: there is no `await` keyword — async functions are simply called from other async functions.

---

## Prerequisites

| Tool | Why you need it | Check |
| --- | --- | --- |
| **MoonBit** (`moon`, `moonc`) | Compiles your Worker for `js`, `wasm-gc`, and `wasm`. | `moon version` |
| **Node.js** (`^22.23.0 \|\| ^24.22.0 \|\| ^26.12.0`) | Runs Vite 8 (`^20.19.0 \|\| >=22.12.0`) and Cloudflare's `cf` CLI. | `node --version` |
| **`cf` + `@cloudflare/vite-plugin` v2** | Local `workerd`, Local Explorer, `.cloudflare/output/v1/` builds, and deployment. | `npx cf --version` |
| **Binaryen (`wasm-opt`)** *(optional)* | Shrinks `.wasm` / WasmGC binaries by ~25% automatically when installed. | `wasm-opt --version` |

Install the JS toolchain and initialize a MoonBit module in your project directory:

```bash
npm install -D vite @cloudflare/vite-plugin cf moonflare
moon new my-worker    # creates moon.mod + package scaffold
cd my-worker
moon add jmorrell/moonflare
```

#### Developing against a local MoonFlare checkout

If you are developing against a local checkout of MoonFlare instead of `mooncakes.io`, add `my-worker` to the repository's root `moon.work` workspace manifest (which already lists `./packages/cf_sys`, `./packages/moonflare`, `./examples`, and `./benchmarks`), declare the MoonFlare module dependency in `my-worker/moon.mod`, and import MoonFlare packages from your worker's `moon.pkg`:

```text
// moon.work (repository root workspace directory)
members = [
  "./packages/cf_sys",
  "./packages/moonflare",
  "./examples",
  "./benchmarks",
  "./my-worker",
]
```

```text
// my-worker/moon.mod
name = "my-org/my-worker"
version = "0.1.0"

import {
  "jmorrell/moonflare@0.1.0",
  "jmorrell/cf_sys@0.1.0",
}
```

---

## 1. Create a Worker

See [examples/cf-vite-starter](../examples/cf-vite-starter) for a complete runnable project.

### `moon.pkg`

Declare your MoonFlare imports in `moon.pkg` (use `"path" @alias` whenever you want an explicit alias, e.g. for local sub-packages):

```moonbit
import {
  "jmorrell/moonflare/runtime",
  "jmorrell/moonflare/http",
  "jmorrell/moonflare/bindings",
  // Cloudflare platform bindings live in standalone jmorrell/cf_sys
  // (KV, D1, R2, Queue producer, AI, Vectorize, Hyperdrive, ...):
  "jmorrell/cf_sys",
  // Aliased import example:
  // "my-org/my-worker/notes" @notes,
}
```

### `worker.mbt`

Write a single MoonBit file exporting `pub async fn fetch`:

```moonbit
///|
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/") =>
      @http.Response::text("Hello from MoonFlare + cf + Vite!")
    (@http.Method::Get, "/json") => {
      let greeting = match (env.var_opt("GREETING") catch { _ => None }) {
        Some(v) => v
        None => "moonflare"
      }
      let body : Map[String, Json] = Map([])
      body.set("ok", Json::boolean(true))
      body.set("greeting", Json::string(greeting))
      @http.Response::json(Json::object(body))
    }
    (@http.Method::Post, "/echo") => @http.Response::bytes(req.bytes())
    _ => @http.Response::not_found()
  }
}
```

### `cloudflare.config.ts`

Point `entrypoint` directly at `./worker.mbt`:

```ts
import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-moonflare-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      GREETING: bindings.text("hello-from-cf-config"),
    },
  },
});
```

### `vite.config.ts`

Choose either a **fixed single-backend** config or an **env-selectable dual-target** config:

- **Fixed native JS** (`moonflareJs` is fixed to `--target js`; setting `MOONFLARE_TARGET` does **not** switch it):

```ts
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";

export default defineConfig({
  plugins: [moonflareJs({ generateTypes: true }), cloudflare()],
});
```

- **Env-selectable dual-target** (switch between `js`, `wasm-gc`, and `wasm` with `MOONFLARE_TARGET`, matching [examples/cf-do-rpc](../examples/cf-do-rpc) and [examples/cf-do-sqlite](../examples/cf-do-sqlite); keep `compatibilityFlags: ["wasm_esm_integration_builtins"]` in `cloudflare.config.ts` when targeting `wasm-gc`):

```ts
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";
import { moonflareWasm } from "moonflare/vite/wasm";

const target = process.env.MOONFLARE_TARGET || "js";
const moonflarePlugin =
  target === "wasm-gc"
    ? moonflareWasm({ generateTypes: true })
    : moonflareJs({ generateTypes: true });

export default defineConfig({
  plugins: [moonflarePlugin, cloudflare()],
});
```

---

## Building a MoonBit Library Against Cloudflare Types

You do **not** need MoonFlare, npm, or Vite to write a MoonBit library that accepts Cloudflare Workers types. The standalone **`jmorrell/cf_sys`** module (`packages/cf_sys/`) depends only on `moonbitlang/core/json` — **zero dependency on `jmorrell/moonflare`** — and is the **single source of truth for all Cloudflare platform bindings** (KV, D1, R2, Queue producer, AI, Vectorize, Hyperdrive, Analytics Engine, Rate Limit, Cache, Images, Workflows client, Tracing, Pipelines, Secrets Store, Stream, Container, DispatchNamespace, SendEmail, WorkerLoader, Crypto, and Web `fetch`/`Request`/`Response`/`Headers`). It is auto-generated from `@cloudflare/workers-types` with thin pure-MoonBit ergonomic extensions (`packages/cf_sys/extensions.mbt`) and ships **39 Cloudflare & Web interfaces**, **12 literal-union enums**, **15 typed option structs** plus typed result structs, singletons/globals, and Web constructors for both `js` and `wasm-gc`. MoonFlare's `jmorrell/moonflare/bindings` package stays focused on entrypoint wiring, traits, and runtime bridges (Durable Objects, `WorkerEntrypoint` / `WorkflowEntrypoint`, handlers, WebSockets, TCP Sockets, and outbound `fetch`).

For example, a third-party JSON-RPC library can depend only on `jmorrell/cf_sys`:

```moonbit
// my-jsonrpc/moon.mod — the only MoonBit dependency; no MoonFlare, npm, or Vite
name = "example/jsonrpc"
version = "0.1.0"

import {
  "jmorrell/cf_sys@0.1.0",
}
```

```moonbit
// my-jsonrpc/moon.pkg
import {
  "jmorrell/cf_sys",
  "moonbitlang/core/json",
}
```

```moonbit
// my-jsonrpc/jsonrpc.mbt
///|
pub fn handle(
  req : @cf_sys.Request,
  env : @cf_sys.JsValue,
  result : @json.Json,
) -> @cf_sys.Response raise @cf_sys.CfError {
  let _ = req
  let _kv = @cf_sys.KVNamespace::from_env(env, "KV") // any @cf_sys.EnvLike works
  let headers = @cf_sys.Headers::new()
  headers.set("content-type", "application/json")
  let _ = headers
  @cf_sys.Response::from_json(
    @json.Json::object(Map([("jsonrpc", @json.Json::string("2.0")), ("result", result)])),
  )
}
```

- **Only CF types needed?** Depend on `jmorrell/cf_sys` alone: `Headers`, `Request`, `Response`, `KVNamespace`, `R2Bucket`, `D1Database`, `Fetcher`, `Tracing`, `Queue`, `Ai`, `Vectorize`, `Hyperdrive`, `AnalyticsEngineDataset`, `RateLimit`, `Cache` / `CacheStorage`, `ImagesBinding`, `Workflow`, `Pipeline`, `SecretsStoreSecret`, `StreamBinding`, `Container`, `DispatchNamespace`, `SendEmail`, `WorkerLoader`, `Crypto` / `SubtleCrypto`, and the rest of the 39-interface surface, with `CfError` errors.
- **Need idiomatic HTTP helpers too?** Use `@http` from the pure-MoonBit `jmorrell/moonflare/http` package (`Request`, `Response`, `Headers`, `Url`, `Method`, streams, cookies, `FormData`) — still zero npm/Vite required; those are only needed when bundling/deploying a Worker for `workerd`.
- **Environment access:** interface constructors accept any `E : @cf_sys.EnvLike` via `Type::from_env(env, "BINDING")`. `EnvLike` is implemented for raw `JsValue` **and** for MoonFlare's `@runtime.Env`, so the same library works in workers and standalone host code. Singletons are available as `@cf_sys.tracing()`, `@cf_sys.cache()`, `@cf_sys.crypto()`, `@cf_sys.caches()`, plus `@cf_sys.fetch(...)` / `@cf_sys.fetch_request(...)`.

---

## 2. Develop, Build, and Deploy with `cf`

```bash
# Local workerd dev server + Local Explorer (/cdn-cgi/local/explorer) + .mbt hot reload
cf dev

# Production builds into .cloudflare/output/v1/
cf build                              # Native JS (default)

# With the env-selectable vite.config.ts above:
MOONFLARE_TARGET=wasm-gc cf build     # WasmGC with zero-copy wasm:js-string builtins

# Validate or deploy directly
cf deploy --dry-run
cf deploy
```

---

## 3. Testing (`moon test` + `@cloudflare/vitest-plugin`)

Check and unit-test your pure MoonBit logic across both targets using the slim in-memory `TestEnv` doubles in `jmorrell/moonflare/testing` (`packages/moonflare/testing`) for HTTP handlers, routers, `Env` vars, `fetch` mocks, and Durable Object storage / SQLite / alarms:

```bash
moon check --target js && moon check --target wasm-gc
moon test --target js && moon test --target wasm-gc
```

For real `workerd` tests of Cloudflare bindings (KV, D1, R2, Queues, Cache, Workflows, Tracing, etc.), end-to-end flows, and Durable Objects (`SELF.fetch`, direct DO RPC, `runInDurableObject`, `runDurableObjectAlarm`, `evictDurableObject`), pair `moonflareJs()` / `moonflareWasm()` with `@cloudflare/vitest-plugin` (`cloudflare:test`) in `vitest.config.ts` — see [docs/testing.md](testing.md) and the runnable test suites in [examples/cf-do-sqlite/worker.test.ts](../examples/cf-do-sqlite/worker.test.ts), [examples/cf-do-rpc/worker.test.ts](../examples/cf-do-rpc/worker.test.ts), [examples/cf-service-rpc/worker.test.ts](../examples/cf-service-rpc/worker.test.ts), and [examples/cf-sys-demo/worker.test.ts](../examples/cf-sys-demo/worker.test.ts).

---

## Runnable examples

| Example | Shows |
| --- | --- |
| [cf-vite-starter](../examples/cf-vite-starter) | Minimal `moonflare/vite` + `cf` starter |
| [cf-do-rpc](../examples/cf-do-rpc) | Multi-package struct-based Durable Objects with Workers RPC |
| [cf-do-sqlite](../examples/cf-do-sqlite) | Embedded SQLite Durable Object (`ctx.storage.sql.exec`) |
| [cf-streaming-sse](../examples/cf-streaming-sse) | Streaming responses & Server-Sent Events |
| [cf-ws-chat](../examples/cf-ws-chat) | WebSocket Hibernation Durable Object chat room |
| [cf-service-rpc](../examples/cf-service-rpc) | `WorkerEntrypoint` Service Bindings RPC |

---

See the [Vite + `cf` guide](vite.md) for all plugin options and `.mbt?wasm` compute modules, the [Dual-target guide](dual-target.md) for backend details, and the [Bindings reference](bindings.md) for the full API (`@cf_sys` platform bindings such as KV, D1, R2, Queue producer, AI, Vectorize, Hyperdrive, Analytics Engine, Rate Limit, Cache, Images, Workflows, Tracing, plus Durable Objects + SQLite + WebSocket Hibernation, Queues consumer, Cron, Streaming & SSE, and more).
