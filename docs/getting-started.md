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

If you are developing against a local checkout of MoonFlare instead of `mooncakes.io`, place a `moon.work` workspace manifest in the parent directory listing both modules, declare the MoonFlare module dependency in `my-worker/moon.mod`, and import MoonFlare packages from your worker's `moon.pkg`:

```text
// moon.work (parent workspace directory)
members = ["moonflare", "my-worker"]
```

```text
// my-worker/moon.mod
name = "my-org/my-worker"
version = "0.1.0"

import {
  "jmorrell/moonflare@0.1.0",
}
```

---

## 1. Create a Worker

See [examples/cf-vite-starter](../examples/cf-vite-starter) for a complete runnable project.

### `moon.pkg`

Declare your MoonFlare imports in `moon.pkg` (use `"path" @alias` whenever you want an explicit alias, e.g. for local sub-packages):

```moonbit
import {
  "jmorrell/moonflare/src/runtime",
  "jmorrell/moonflare/src/http",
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

Check and unit-test your pure MoonBit logic across both targets using the in-memory `TestEnv` mocks in `src/testing`:

```bash
moon check --target js && moon check --target wasm-gc
moon test --target js && moon test --target wasm-gc
```

For real `workerd` end-to-end and Durable Object tests (`SELF.fetch`, direct DO RPC, `runInDurableObject`, `runDurableObjectAlarm`, `evictDurableObject`), pair `moonflareJs()` / `moonflareWasm()` with `@cloudflare/vitest-plugin` (`cloudflare:test`) in `vitest.config.ts` — see [docs/testing.md](testing.md) and the runnable test suites in [examples/cf-do-sqlite/worker.test.ts](../examples/cf-do-sqlite/worker.test.ts), [examples/cf-do-rpc/worker.test.ts](../examples/cf-do-rpc/worker.test.ts), and [examples/cf-service-rpc/worker.test.ts](../examples/cf-service-rpc/worker.test.ts).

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

See the [Vite + `cf` guide](vite.md) for all plugin options and `.mbt?wasm` compute modules, the [Dual-target guide](dual-target.md) for backend details, and the [Bindings reference](bindings.md) for the full API (KV, D1, R2, Durable Objects + SQLite + WebSocket Hibernation, Queues, Cron, Streaming & SSE, and more).
