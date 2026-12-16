# `cf` CLI & Vite Plugin (`moonflare/vite`)

MoonFlare is a **pure MoonBit library + Vite plugin** designed to work directly with Cloudflare's **`cf` CLI** and **`@cloudflare/vite-plugin` v2** — with no Wrangler dependency and no custom build CLI to learn.

---

## Project Layout

```text
my-worker/
├── moon.mod
├── moon.pkg
├── worker.mbt            # pub async fn fetch(req, env, ctx) -> @http.Response
├── cloudflare.config.ts  # standard cf/config pointing entrypoint at ./worker.mbt
├── vite.config.ts        # plugins: [moonflare(), cloudflare()]
└── package.json          # dev: "cf dev", build: "cf build", deploy: "cf deploy"
```

---

## `cloudflare.config.ts`

Point `worker.entrypoint` directly at your MoonBit file, and add `compatibilityFlags: ["wasm_esm_integration_builtins"]` so `--target wasm-gc` uses zero-copy `wasm:js-string` builtins in both local `workerd` and Cloudflare's edge runtime:

```ts
import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      MY_KV: bindings.kv(),
      GREETING: bindings.text("hello-from-cf-config"),
    },
  },
});
```

---

## `vite.config.ts`

```ts
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflare } from "moonflare/vite";

export default defineConfig({
  plugins: [
    moonflare({
      target: (process.env.MOONFLARE_TARGET as "js" | "wasm-gc" | "wasm") || "js",
    }),
    cloudflare(),
  ],
});
```

### Plugin Options

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `target` | `"js" \| "wasm-gc" \| "wasm"` | `process.env.MOONFLARE_TARGET \|\| "js"` | MoonBit compilation backend. |
| `durableObjects` | `string[]` | `[]` | Legacy override for callback-style DOs. Struct-based DOs (`pub struct Name` / `pub using @pkg { type Name }`) are **auto-discovered** with zero config. |
| `addServerTiming` | `boolean` | `false` | Emit `Server-Timing: handler;dur=...` on HTTP responses. |
| `wasmOpt` | `boolean` | `true` | Run Binaryen `wasm-opt -Oz` with V8-safe WasmGC flags when installed. |
| `minify` | `boolean` | `true` | Enable SSR/Worker minification during `cf build`. |
| `release` | `boolean` | `true` | Pass `--release` to `moon build`. |

---

## Handlers & Struct-Based Durable Objects

`moonflare/vite` discovers top-level handlers in `worker.mbt` automatically (mirroring JS's `export default { fetch, scheduled, queue }`):

- `pub async fn fetch(req, env, ctx) -> @http.Response`
- `pub async fn scheduled(event, env, ctx) -> Unit`
- `pub async fn queue(batch, env, ctx) -> Unit`

And it discovers **trait-based Durable Objects** — either defined directly in your worker package (`pub struct Counter`) or re-exported from another package via `pub using @counter { type Counter }` — with explicit, compiler-checked opt-in:

- Implement `@bindings.DurableObject` on your struct (`pub impl @bindings.DurableObject for Name with init(ctx, env)`). Plain structs without that `impl` are never accidentally exported.
- Override `with fetch` and/or `with alarm` on `@bindings.DurableObject` only when needed (both have defaults).
- Every `pub [async] fn Name::<method>(self, ...)` becomes a real Cloudflare Workers RPC method (while non-`pub` methods stay private), working identically across **`js`, `wasm-gc`, and `wasm`** (including embedded SQLite via `ctx.storage.sql.exec(...)`).
- `moonflare/vite` also cross-checks `exports.<Name>: exports.durableObject(...)` in `cloudflare.config.ts` and fails loudly at build time if a declared DO is missing its trait impl or re-export.

```moonbit
// counter/counter.mbt
pub struct Counter {
  ctx : @bindings.DurableObjectContext
  env : @runtime.Env
  mut in_memory_calls : Int32
}

pub impl @bindings.DurableObject for Counter with init(ctx, env) {
  { ctx, env, in_memory_calls: 0 }
}

pub async fn Counter::increment(self : Counter, amount : Int32) -> Int32 raise Error {
  self.in_memory_calls += 1
  let current = match self.ctx.storage.get("count") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  let next = current + amount
  self.ctx.storage.put("count", Json::number(next.to_double()))
  next
}

pub impl @bindings.DurableObject for Counter with alarm(self) {
  self.ctx.storage.put("count", Json::number(0.0))
}
```

```moonbit
// worker.mbt
pub using @counter { type Counter }

let app : @router.Router = @router.Router::new()
  .post("/rooms/:name/inc", async fn(req, env, _ctx) {
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(req.param("name").unwrap_or("default"))
    let next = stub.rpc("increment", args=[Json::number(1.0)])
    @http.Response::json(next)
  })

pub async fn fetch(req : @http.Request, env : @runtime.Env, ctx : @runtime.ExecutionContext) -> @http.Response {
  app.handle(req, env, ctx)
}
```

See [examples/cf-do-rpc](../examples/cf-do-rpc) for the full multi-package example.

---

## `cf` Workflow

```bash
# Local development on workerd with Local Explorer (/cdn-cgi/local/explorer) and .mbt watch/reload
cf dev

# Build to Cloudflare Build Output Specification (.cloudflare/output/v1/)
cf build                              # Native JS backend (default)
MOONFLARE_TARGET=wasm-gc cf build     # WasmGC with wasm:js-string builtins + wasm-opt -Oz
MOONFLARE_TARGET=wasm cf build        # Linear-memory Wasm + wasm-opt -Oz

# Validate or deploy directly
cf deploy --dry-run
cf deploy
```

---

## Package Exports

If you wire a custom bundler or Worker entrypoint without Vite, MoonFlare also exports its thin runtime adapters directly:

- `moonflare/vite` — Vite plugin for `cf` + `@cloudflare/vite-plugin` v2
- `moonflare/js` — Zero-overhead native JS Worker adapter (`createNativeJsWorker`, `createNativeDurableObjectClass`)
- `moonflare/wasm` — Wasm / WasmGC host engine (`createWasmEngine`)
- `moonflare/shim` — Cloudflare Worker & Durable Object shims for Wasm targets (`createWorker`, `createDurableObjectClass`)
