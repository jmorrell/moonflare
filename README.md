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

### Same-Machine Local `workerd` (7 Runtimes: `TypeScript` vs `MoonBit` vs `Rust` vs `SharpFlare`)

Measured on `darwin-arm64` inside identical `workerd 1.20261210.1` (Miniflare `5.20261210.1`, **64-req JIT warmup**, 3 interleaved rounds, verified SHA-256 output parity across all 7 runtimes × 8 workloads):

| Metric | TypeScript (V8 JS) | MoonBit (JS · Native) | MoonBit (WasmGC · `js-string`) | MoonBit (Wasm) | Rust (`workers-rs`) | SharpFlare (`net10.0-netwasm`) | SharpFlare (`net12.0-wasi`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free)* | 1.60 KB | **13.47 KB** *(4.38 KB min)* | **51.08 KB** *(3.72 + 47.36)* | **48.00 KB** *(3.72 + 44.28)* | 185.80 KB *(5.67 + 180.12)* | 303.54 KB *(43.70 + 259.84)* | 728.00 KB *(8.10 + 719.90)* |
| **Cold start p50** (ms) | **103.4** | 107.2 | 106.5 | 108.5 | 106.9 | 132.5 | 115.5 |
| **Plaintext** (RPS) | **2,569** | 2,529 *(0.98×)* | 2,238 *(0.87×)* | 2,360 *(0.92×)* | 2,535 *(0.99×)* | 2,394 *(0.93×)* | 2,504 *(0.97×)* |
| **JSON POST** (RPS) | **2,250** | 2,156 *(0.96×)* | 2,111 *(0.94×)* | 2,066 *(0.92×)* | 2,131 *(0.95×)* | 2,033 *(0.90×)* | 2,146 *(0.95×)* |
| **CPU Sieve 100k** (RPS) | 1,328 | 1,370 *(1.03×)* | 1,511 *(1.14×)* | 1,466 *(1.10×)* | 1,469 *(1.11×)* | 1,722 *(1.30×)* | **1,723** *(1.30×)* |
| **KV Read** (RPS) | **1,918** | 1,917 *(1.00×)* | 1,810 *(0.94×)* | 1,706 *(0.89×)* | 1,573 *(0.82×)* | 1,633 *(0.85×)* | 1,817 *(0.95×)* |
| **Markdown 2 KB** (RPS) | 1,731 | 1,745 *(1.01×)* | 1,716 *(0.99×)* | 1,684 *(0.97×)* | 1,747 *(1.01×)* | 1,604 *(0.93×)* | **1,799** *(1.04×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | **2,885** / 2,848 / **2,381** | 2,817 / **2,861** / 2,263 | 2,756 / 2,568 / 2,058 | 2,647 / 2,528 / 1,972 | 2,676 / 2,446 / 2,026 | 2,425 / 2,423 / 1,877 | 2,871 / 2,720 / 1,769 |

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
