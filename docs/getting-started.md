# Getting Started

MoonFlare is a **MoonBit library + Vite plugin** that compiles the exact same MoonBit Cloudflare Worker to **JS**, **WasmGC**, or **Wasm**, integrated directly with Cloudflare's **`cf` CLI** and **`@cloudflare/vite-plugin` v2**.

> All examples target MoonBit **v1.0-rc2** syntax. Remember: there is no `await` keyword — async functions are simply called from other async functions.

---

## Prerequisites

| Tool | Why you need it | Check |
| --- | --- | --- |
| **MoonBit** (`moon`, `moonc`) | Compiles your Worker for `js`, `wasm-gc`, and `wasm`. | `moon version` |
| **Node.js 22+** | Runs Vite 7/8 and Cloudflare's `cf` CLI. | `node --version` |
| **`cf` + `@cloudflare/vite-plugin` v2** | Local `workerd`, Local Explorer, `.cloudflare/output/v1/` builds, and deployment. | `npx cf --version` |
| **Binaryen (`wasm-opt`)** *(optional)* | Shrinks `.wasm` / WasmGC binaries by ~25% automatically when installed. | `wasm-opt --version` |

---

## 1. Create a Worker

See [examples/cf-vite-starter](../examples/cf-vite-starter) for a complete runnable project.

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

Use the dedicated **`moonflare/vite/js`** plugin for the fastest builds and native V8 JS execution (the recommended default for Cloudflare Workers):

```ts
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";

export default defineConfig({
  plugins: [
    moonflareJs({
      generateTypes: true,
    }),
    cloudflare(),
  ],
});
```

Prefer WasmGC or linear Wasm instead? Swap in `moonflareWasm` from `moonflare/vite/wasm` — see the [Vite guide](vite.md) for both plugins and their options.

---

## 2. Develop, Build, and Deploy with `cf`

```bash
# Local workerd dev server + Local Explorer (/cdn-cgi/local/explorer) + .mbt hot reload
cf dev

# Production builds into .cloudflare/output/v1/
cf build                              # Native JS (moonflare/vite/js)
MOONFLARE_TARGET=wasm-gc cf build     # WasmGC with zero-copy wasm:js-string builtins
MOONFLARE_TARGET=wasm cf build        # Linear-memory Wasm

# Validate or deploy directly
cf deploy --dry-run
cf deploy
```

---

## 3. Testing with `moon test`

Check and test your pure MoonBit logic across all three targets directly, including the in-memory `TestEnv` mocks from `src/testing`:

```bash
moon check --target js && moon check --target wasm-gc && moon check --target wasm
moon test --target js && moon test --target wasm-gc && moon test --target wasm
```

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
