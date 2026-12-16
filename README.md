# MoonFlare

**Write Cloudflare Workers in idiomatic MoonBit and compile the exact same Worker to JS, WasmGC, or Wasm** — with full async support (`fetch`, KV, D1, R2, Durable Objects, Queues, Cron) via MoonBit's native CPS `async` transform, native V8 JS interop on `--target js`, and zero-copy `wasm:js-string` builtins (`wasm_esm_integration_builtins`) on `--target wasm-gc`.

MoonFlare is a thin, SharpFlare-inspired library & Vite plugin: your Worker is pure MoonBit (`pub async fn fetch(...)`), `--target js` compiles straight to V8's native `Request`/`Response`/`Promise`/Cloudflare bindings with zero host shim, and `--target wasm-gc` / `--target wasm` share the exact same MoonBit API over a 1-call bulk linear-memory ABI.

---

## Quickstart (`cf` CLI + Vite — Zero Custom CLI)

Write a single MoonBit file (`worker.mbt`):

```moonbit
///|
pub async fn fetch(
  req : @http.Request,
  _env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  let name = match req.query("name") {
    Some(n) => n
    None => "World"
  }
  @http.Response::text("Hello, \{name}!")
}
```

Point `cloudflare.config.ts` directly at `./worker.mbt` and register `moonflare/vite` alongside `@cloudflare/vite-plugin` v2:

```ts
// cloudflare.config.ts
import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
  },
});
```

```ts
// vite.config.ts
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflare } from "moonflare/vite";

export default defineConfig({
  plugins: [moonflare({ target: "js" }), cloudflare()],
});
```

Then use Cloudflare's standard `cf` CLI directly:

```bash
cf dev                                # local workerd + Local Explorer + .mbt hot reload
cf build                              # native JS -> .cloudflare/output/v1/ (4.4 KB gz minimal)
MOONFLARE_TARGET=wasm-gc cf build     # exact same .mbt compiled to WasmGC + wasm-opt -Oz
MOONFLARE_TARGET=wasm cf build        # exact same .mbt compiled to linear-memory Wasm
cf deploy                             # build & deploy directly to Cloudflare Workers
```

See [examples/cf-vite-starter](examples/cf-vite-starter) for a minimal starter, [examples/cf-do-rpc](examples/cf-do-rpc) for multi-package struct-based Durable Objects with Workers RPC (`pub using @counter { type Counter }`), [examples/cf-do-sqlite](examples/cf-do-sqlite) for an embedded SQLite Durable Object (`ctx.storage.sql.exec`), and the [Vite + `cf` guide](docs/vite.md) for all plugin options.

In MoonBit v1.0-rc2, calling an `async fn` from another `async fn` needs no `await` keyword — just call it. See the [Bindings reference](docs/bindings.md) for the full API and the [Dual-target guide](docs/dual-target.md) for how the same source runs on all three backends.

---

## Features

| Feature | What you get |
| --- | --- |
| **HTTP & Router** | `@http.on_fetch`, typed `Request` / `Response` / `Headers` / `Url` / `Method`, and `@router.Router` with `:params`, `*wildcards`, middleware, 404/405 handling, and error hooks |
| **Workers KV** | `@bindings.kv` → `KvNamespace`: `get`, `get_bytes`, `get_json`, `put`, `put_bytes`, `delete`, `list` |
| **D1 SQLite** | `@bindings.d1` → `D1Database` / `D1PreparedStatement`: `prepare`, `bind`, `bind_one`, `all`, `first`, `run`, `exec`, `batch` |
| **R2 Object Storage** | `@bindings.r2` → `R2Bucket`: `get`, `get_text`, `put`, `put_text`, `head`, `delete`, `delete_many`, `list` |
| **Durable Objects + SQLite + RPC** | Struct-based DOs (`pub using @notes { type Notes }`) auto-exported as Cloudflare `extends DurableObject` classes with embedded SQLite (`ctx.storage.sql.exec` / `database_size`), real Workers RPC methods, per-instance state, KV storage, and `alarm()` across all 3 targets |
| **Queues** | Producer `@bindings.queue` → `QueueProducer` (`send`, `send_batch`) and consumer `on_queue` with `MessageBatch` (`ack`, `retry`, `ack_all`, `retry_all`) |
| **Cron Triggers** | `@bindings.on_scheduled` with `ScheduledEvent` (`cron`, `scheduled_time_ms`) |
| **Outbound `fetch`** | `@bindings.fetch` → typed `FetchResponse` (`text`, `json`, `header`, `ok`) |
| **Env & background work** | `Env::var_opt` / `Env::var_required` for secrets and vars, `ExecutionContext::wait_until` for `ctx.waitUntil` work |
| **Dual-target JS / WasmGC / Wasm** | One codebase, one async runtime: `--target js`, `--target wasm-gc`, `--target wasm` |

---

## Architecture

```text
                 Your Worker (pure MoonBit)
        @http / @router / @bindings / @runtime
                          │
           ┌──────────────┴──────────────┐
           ▼ (--target js)               ▼ (--target wasm-gc / --target wasm)
   Native JS Backend             WasmGC (wasm:js-string) / Linear Wasm
   Direct V8 Request/Response    Zero-copy externref JS strings (wasm-gc)
   Direct %async.suspend ↔       + 1-call bulk Uint8Array.set() for Bytes
   JS Promise & env[binding]     runtime-js/wasm-engine + tree-shaken ops/*
   moonflare/js (~1 KB adapter)  runtime-js/shim.mjs
           └──────────────┬──────────────┘
                          ▼
                   Cloudflare workerd
      fetch · scheduled · queue · Durable Objects · KV/D1/R2/Queues
```

On `--target js`, MoonFlare compiles directly to V8's native Web/Workers APIs with zero JSON envelope or host dispatcher overhead (`4.38 KB` gz minimal worker). On `--target wasm-gc`, MoonFlare uses Cloudflare's `wasm_esm_integration_builtins` (`wasm:js-string` + `wasm:js/string-constants`) for zero-copy strings plus 1-call bulk linear-memory binary transfer and Binaryen `wasm-opt -Oz`.

---

## Benchmarks

Measured on `darwin-arm64` inside Cloudflare's `workerd` (Miniflare `4.20260730.0`, 2 interleaved rounds, output-checksum verified) and deployed live on Cloudflare Workers (`*.workers.dev`). Full tables, p95/p99 latencies, and raw JSON live in [benchmarks/RESULTS.md](benchmarks/RESULTS.md) and the [Benchmark guide](docs/benchmarks.md).

### Same-Machine Local `workerd` (`TypeScript` vs `MoonBit JS / WasmGC / Wasm` vs `Rust`)

Measured on `darwin-arm64` inside identical `workerd 1.20261210.1` (Wrangler `4.175.0`, 2 interleaved rounds, verified SHA-256 output parity across all 5 runtimes):

| Metric | TypeScript (V8 JS) | MoonBit (JS · Native) | MoonBit (WasmGC · `js-string`) | MoonBit (Wasm) | Rust (`workers-rs`) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free limit)* | 1.60 KB | **13.47 KB** *(4.38 KB minimal)* | **51.04 KB** *(3.71 KB JS + 47.33 KB Wasm)* | **47.94 KB** *(3.71 KB JS + 44.22 KB Wasm)* | 185.80 KB *(5.67 KB JS + 180.12 KB Wasm)* |
| **Plaintext** (RPS) | 2,524 | **2,693** *(1.07×)* | 2,141 *(0.85×)* | 2,536 *(1.01×)* | 2,504 *(0.99×)* |
| **JSON POST** (RPS) | 2,425 | **2,460** *(1.01×)* | 2,383 *(0.98×)* | 2,391 *(0.99×)* | 2,421 *(1.00×)* |
| **CPU Sieve 100k** (RPS) | 1,282 | 1,187 *(0.93×)* | **1,656** *(1.29×)* | 1,543 *(1.20×)* | 1,634 *(1.27×)* |
| **KV Read** (RPS) | 2,002 | **2,014** *(1.01×)* | 1,843 *(0.92×)* | 1,769 *(0.88×)* | 1,816 *(0.91×)* |
| **Markdown 2 KB** (RPS) | **1,874** | 1,747 *(0.93×)* | 1,624 *(0.87×)* | 1,432 *(0.76×)* | 1,821 *(0.97×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | 2,498 / 2,760 / **2,302** | **2,836** / **2,808** / 2,255 | 2,668 / 2,571 / 2,090 | 2,588 / 2,515 / 2,002 | 2,722 / 2,599 / 2,111 |

### Live Cloudflare Workers (`*.workers.dev`, **1 ms** MoonBit Startup vs **3 ms** Rust)

| Workload (Live RPS / p50) | TypeScript (`2.02 KiB` gz) | MoonBit JS (`23.51 KiB` gz) | MoonBit WasmGC (`52.72 KiB` gz) | MoonBit Wasm (`48.19 KiB` gz) | Rust (`188.08 KiB` gz) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Worker Startup Time** | — | **1 ms** | **1 ms** | **1 ms** | 3 ms |
| **Plaintext** | 412.7 · 18.7 ms | 491.3 · 19.5 ms | **540.0 · 16.2 ms** | 494.4 · 20.2 ms | 497.1 · 17.6 ms |
| **JSON POST** | 683.6 · 17.9 ms | 622.5 · 20.0 ms | **760.5 · 16.5 ms** | 538.6 · 20.3 ms | 702.0 · 18.2 ms |
| **CPU Sieve 100k** | 375.9 · 17.7 ms | 394.7 · 18.5 ms | **478.6 · 14.4 ms** | 400.6 · 18.7 ms | 450.7 · 14.3 ms |
| **KV Read** | 600.9 · 19.4 ms | 550.5 · 23.4 ms | **607.3 · 21.1 ms** | 473.7 · 24.4 ms | 560.7 · 23.6 ms |
| **Markdown 2 KB** | 373.0 · 18.9 ms | 393.1 · 19.6 ms | **457.4 · 15.1 ms** | 326.7 · 20.3 ms | 435.7 · 15.8 ms |
| **Echo 64 KB** | 342.4 · 29.9 ms | 432.8 · 28.4 ms | **493.2 · 23.6 ms** | 309.8 · 34.5 ms | 432.5 · 29.8 ms |

### External Reference (`sebastienros/SharpFlare`, darwin-arm64)

> External reference snapshot from `benchmarks/sharpflare-reference.json` (different machine/Wrangler version — shown strictly for size and relative context, not direct same-run RPS comparison):
> - **Rust (`workers-rs`)**: `151.2 KB` gzipped · `19.8 ms` cold p50
> - **SharpFlare (`net10.0-netwasm`)**: `305.4 KB` gzipped · `25.3 ms` cold p50
> - **SharpFlare (`net12.0-wasi`)**: `730.9 KB` gzipped · `30.0 ms` cold p50

Reproduce locally or against live Workers:

```bash
node benchmarks/run-bench.mjs
node benchmarks/run-bench.mjs --mode live --urls '{"typescript":"...","moonbit-js":"...","moonbit-wasm-gc":"...","moonbit-wasm":"..."}'
```

---

## Documentation

- [Getting Started](docs/getting-started.md) — prerequisites, project setup, building all three targets, local dev, and deploy.
- [Vite Plugin & `cf` CLI](docs/vite.md) — `moonflare/vite`, `cloudflare.config.ts`, struct-based Durable Objects + RPC, and package exports.
- [Bindings Reference](docs/bindings.md) — complete API guide for HTTP, Router, Env/context, KV, D1, R2, Durable Objects, Queues, Cron, and outbound `fetch`.
- [Dual-Target Compilation](docs/dual-target.md) — how the CPS async transform, native JS backend, and WasmGC `wasm:js-string` builtins work across all three targets.
- [Benchmark Methodology](docs/benchmarks.md) — workloads, interleaved runs, checksum verification, bundle-size accounting, and local/live reproduction.

---

## Repository Layout

```text
moonflare/
├── src/runtime/      # Target-agnostic CPS async runtime + native JS & Wasm dispatch
├── src/host_ffi/     # WasmGC (wasm:js-string) and Wasm (bulk linear memory) host FFI
├── src/http/         # Request, Response, Headers, Url, Method (native V8 on JS)
├── src/router/       # Async router with params, wildcards, middleware, errors
├── src/bindings/     # Typed Cloudflare bindings (KV, D1, R2, DO + RPC, Queues, Cron, fetch)
├── runtime-js/       # Thin native JS adapter (moonflare/js) + Wasm shim/ops
├── vite-plugin/      # moonflare/vite plugin + automatic DO/RPC discovery
├── examples/         # cf-vite-starter, cf-do-rpc, minimal, full-showcase
├── benchmarks/       # Workloads, reference snapshot, benchmark runner
└── docs/             # Framework guides
```

## License

MIT
