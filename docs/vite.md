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
| `durableObjects` | `string[]` | `[]` | Durable Object class names to re-export from the Worker module. |
| `addServerTiming` | `boolean` | `false` | Emit `Server-Timing: handler;dur=...` on HTTP responses. |
| `wasmOpt` | `boolean` | `true` | Run Binaryen `wasm-opt -Oz` with V8-safe WasmGC flags when installed. |
| `minify` | `boolean` | `true` | Enable SSR/Worker minification during `cf build`. |
| `release` | `boolean` | `true` | Pass `--release` to `moon build`. |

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
