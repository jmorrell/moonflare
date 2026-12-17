# MoonFlare

**Write Cloudflare Workers in idiomatic MoonBit and compile the exact same Worker to JS, WasmGC, or Wasm** — with full async support (`fetch`, KV, D1, R2, Durable Objects + SQLite + WebSocket Hibernation, Queues, Cron, Streaming/SSE, Service Bindings RPC) via MoonBit's native CPS `async` transform, native V8 JS interop on `--target js`, and zero-copy `wasm:js-string` builtins (`wasm_esm_integration_builtins`) on `--target wasm-gc`.

MoonFlare is a thin, SharpFlare-inspired library & two dedicated Vite plugins: your Worker is pure MoonBit (`pub async fn fetch(...)`), `moonflare/vite/js` compiles straight to V8's native `Request`/`Response`/`Promise`/Cloudflare bindings with zero host shim, and `moonflare/vite/wasm` shares the exact same MoonBit API over a 1-call bulk linear-memory ABI (`wasm-gc` with `wasm:js-string` or linear `wasm`).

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

Point `cloudflare.config.ts` directly at `./worker.mbt` and register **`moonflare/vite/js`** alongside `@cloudflare/vite-plugin` v2:

```ts
// cloudflare.config.ts
import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    // Required when targeting WasmGC (--target wasm-gc):
    compatibilityFlags: ["wasm_esm_integration_builtins"],
  },
});
```

```ts
// vite.config.ts (fixed single-backend JS — recommended default)
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";

export default defineConfig({
  plugins: [
    moonflareJs({ generateTypes: true }),
    cloudflare(),
  ],
});
```

`moonflareJs()` is fixed to `--target js` (it ignores `MOONFLARE_TARGET`). To switch between `js`, `wasm-gc`, and `wasm` from the CLI, branch on `MOONFLARE_TARGET` in `vite.config.ts` (or use the `moonflare()` wrapper from `moonflare/vite`):

```ts
// vite.config.ts (env-selectable JS / WasmGC / Wasm)
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";
import { moonflareWasm } from "moonflare/vite/wasm";

const target = process.env.MOONFLARE_TARGET || "js";
const moonflarePlugin =
  target === "wasm-gc" || target === "wasm"
    ? moonflareWasm({ target, generateTypes: true })
    : moonflareJs({ generateTypes: true });

export default defineConfig({
  plugins: [moonflarePlugin, cloudflare()],
});
```

Then use Cloudflare's standard `cf` CLI directly:

```bash
cf dev                                # local workerd + Local Explorer + .mbt hot reload
cf build                              # native JS -> .cloudflare/output/v1/ (4.38 KB gz minimal)
# With the env-selectable vite.config.ts above:
MOONFLARE_TARGET=wasm-gc cf build     # exact same .mbt compiled to WasmGC + wasm-opt -Oz
MOONFLARE_TARGET=wasm cf build        # exact same .mbt compiled to linear-memory Wasm
cf deploy                             # build & deploy directly to Cloudflare Workers
```

See the [runnable examples](#examples) below and the [Vite + `cf` guide](docs/vite.md) for all plugin options (including `.mbt?wasm` compute modules and `generateTypes`).

In MoonBit v1.0-rc2, calling an `async fn` from another `async fn` needs no `await` keyword — just call it. See the [Bindings reference](docs/bindings.md) for the full API and the [Dual-target guide](docs/dual-target.md) for how the same source runs on all three backends.

---

## Features

| Feature | What you get |
| --- | --- |
| **HTTP & Router** | `@http.on_fetch`, typed `Request` / `Response` / `Headers` / `Url` / `Method`, and `@router.Router` with `:params`, `*wildcards`, middleware, 404/405 handling, and error hooks |
| **Streaming & SSE** | `ReadableStream`, `StreamWriter`, `create_stream_pair`, `Response::stream`, and `Response::sse` with backpressure & cancellation on all three targets |
| **WebSockets & DO Hibernation** | `WebSocketPair`, `WebSocket`, `WebSocketMessage`, `DurableObjectResponse::websocket_upgrade`, `ctx.accept_websocket` / `get_websockets` / `get_tags` / `set_websocket_auto_response`, and `web_socket_message` / `close` / `error` hooks |
| **Durable Objects + SQLite + RPC** | Struct-based DOs (`pub using @notes { type Notes }`) auto-exported as Cloudflare `extends DurableObject` classes with embedded SQLite (`ctx.storage.sql.exec` / `database_size`), typed helpers (`get_as`, `put_value`, `rows_as`, `one_as`), `block_concurrency_while`, `incarnation`-safe caching, real Workers RPC methods, and `alarm()` |
| **`WorkerEntrypoint` Service RPC** | `@bindings.WorkerEntrypoint` trait + `ServiceFetcher` + typed RPC stubs via `#derive(ToJson, FromJson)` |
| **Typed `AppEnv` & RPC Codegen** | `generateTypes: true` generates `moonflare.generated.mbt` with type-safe `AppEnv`, `<DO>Namespace`, `<DO>Stub`, and `<Svc>Client` — zero stringly-typed binding names or manual JSON |
| **Workers KV** | `@bindings.kv` → `KvNamespace`: `get`, `get_bytes`, `get_json`, `get_as`, `put`, `put_bytes`, `put_value`, `delete`, `list` |
| **D1 SQLite** | `@bindings.d1` → `D1Database` / `D1PreparedStatement`: `prepare`, `bind`, `bind_one`, `all`, `first`, `first_as`, `run`, `exec`, `batch`, `rows_as` |
| **R2 Object Storage** | `@bindings.r2` → `R2Bucket`: `get` (byte ranges + `only_if_etag`), `get_text`, `put`, `put_text`, `head`, `delete`, `delete_many`, `list` |
| **Full Platform Bindings** | Cache API, Assets, Workers AI, Vectorize, Hyperdrive, TCP Sockets (`connect_tcp`), Analytics Engine, Rate Limiter, Tail & Email handlers, `FormData`, Cookies (`parse_cookies` / `SetCookie`), `Request::cf()`, `ctx.pass_through_on_exception()` |
| **Queues** | Producer `@bindings.queue` → `QueueProducer` (`send`, `send_batch`, `send_value`) and consumer `on_queue` with `MessageBatch` (`ack`, `retry`, `ack_all`, `retry_all`) and `QueueMessage` (`body_as`) |
| **Cron Triggers** | `@bindings.on_scheduled` with `ScheduledEvent` (`cron`, `scheduled_time_ms`) |
| **Outbound `fetch`** | `@bindings.fetch` → typed `FetchResponse` (`text`, `json`, `header`, `ok`) |
| **Pure MoonBit testing** | `src/testing` → in-memory `TestEnv` mocks (`with_kv`, `with_d1_mock`, `with_r2`, `with_queue`, `with_cache`, `with_do_storage`, `with_sql_rows`, `do_context`, `run`, `run_async`) running on JS, WasmGC, and Wasm |
| **Env & background work** | `Env::var_opt` / `Env::var_required` for secrets and vars, `ExecutionContext::wait_until` for `ctx.waitUntil` work |
| **Dual-target JS / WasmGC / Wasm** | One codebase, one async runtime: `--target js`, `--target wasm-gc`, `--target wasm` |

---

## Architecture

```text
                 Your Worker (pure MoonBit)
        @http / @router / @bindings / @runtime
                          │
           ┌──────────────┴──────────────┐
           ▼ (moonflare/vite/js)         ▼ (moonflare/vite/wasm)
   Native JS Backend             WasmGC (wasm:js-string) / Linear Wasm
   Direct V8 Request/Response    Zero-copy externref JS strings (wasm-gc)
   Direct %async.suspend ↔       + 1-call bulk Uint8Array.set() for Bytes
   JS Promise & env[binding]     runtime-js/wasm-engine + tree-shaken ops/*
   moonflare/js (~1 KB adapter)  runtime-js/shim.mjs
           └──────────────┬──────────────┘
                          ▼
                   Cloudflare workerd
      fetch · scheduled · queue · tail · email · Durable Objects
      KV/D1/R2/Queues/Cache/AI/Vectorize/Hyperdrive/Sockets · WebSockets
```

On `--target js`, MoonFlare compiles directly to V8's native Web/Workers APIs with zero JSON envelope or host dispatcher overhead (`4.38 KB` gz minimal worker). On `--target wasm-gc`, MoonFlare uses Cloudflare's `wasm_esm_integration_builtins` (`wasm:js-string` + `wasm:js/string-constants`) for zero-copy strings plus 1-call bulk linear-memory binary transfer and Binaryen `wasm-opt -Oz`.

---

## Benchmarks

Measured on `darwin-arm64` inside Cloudflare's `workerd` (Miniflare `5.20261210.1` / `workerd 1.20261210.1`, 64-req JIT warmup, 3 interleaved rounds, SHA-256 output parity verified before timing) and deployed live on Cloudflare Workers (`*.workers.dev`). Full tables, p95/p99 latencies, and raw JSON live in [benchmarks/RESULTS.md](benchmarks/RESULTS.md) and the [Benchmark guide](docs/benchmarks.md).

### Same-Machine Local `workerd` (7 Runtimes: `TypeScript` vs `MoonBit` vs `Rust` vs `SharpFlare`)

One isolated `workerd` instance per runtime (all on identical `workerd 1.20261210.1` via Miniflare `5.20261210.1`), 64 discarded warmup requests, 3 interleaved rounds, verified SHA-256 output parity across all 7 runtimes × 8 workloads:

| Metric | TypeScript (V8 JS) | MoonBit (JS · Native) | MoonBit (WasmGC · `js-string`) | MoonBit (Wasm) | Rust (`workers-rs`) | SharpFlare (`net10.0-netwasm`) | SharpFlare (`net12.0-wasi`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free)* | 1.60 KB | **14.15 KB** *(4.38 KB min)* | **56.34 KB** *(6.30 + 50.03)* | **52.57 KB** *(6.30 + 46.27)* | 185.80 KB *(5.67 + 180.12)* | 303.54 KB *(43.70 + 259.84)* | 728.00 KB *(8.10 + 719.90)* |
| **Cold start p50** (ms) | **107.9** | 113.0 | 114.6 | 111.3 | 113.1 | 136.8 | 115.5 |
| **Plaintext** (RPS) | **2,539** | 2,283 *(0.90×)* | 2,291 *(0.90×)* | 2,191 *(0.86×)* | 2,259 *(0.89×)* | 1,883 *(0.74×)* | 2,131 *(0.84×)* |
| **JSON POST** (RPS) | **2,474** | 2,133 *(0.86×)* | 2,334 *(0.94×)* | 2,221 *(0.90×)* | 2,399 *(0.97×)* | 2,183 *(0.88×)* | 2,428 *(0.98×)* |
| **CPU Sieve 100k** (RPS) | 1,337 | 1,297 *(0.97×)* | 1,627 *(1.22×)* | 1,511 *(1.13×)* | 1,524 *(1.14×)* | 1,704 *(1.27×)* | **1,718** *(1.28×)* |
| **KV Read** (RPS) | 1,223 | 1,367 *(1.12×)* | 1,403 *(1.15×)* | 1,505 *(1.23×)* | **1,556** *(1.27×)* | 1,361 *(1.11×)* | 1,092 *(0.89×)* |
| **Markdown 2 KB** (RPS) | 1,531 | 1,406 *(0.92×)* | 1,407 *(0.92×)* | **1,584** *(1.03×)* | 1,450 *(0.95×)* | 1,369 *(0.89×)* | 1,438 *(0.94×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | **2,868** / **2,777** / 2,255 | 2,806 / 2,721 / **2,256** | 2,717 / 2,659 / 1,975 | 2,634 / 2,489 / 1,895 | 2,739 / 2,650 / 1,951 | 2,525 / 2,339 / 1,953 | 2,861 / 2,756 / 1,915 |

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

## Examples

| Example | Shows |
| --- | --- |
| [examples/cf-vite-starter](examples/cf-vite-starter) | Minimal `moonflare/vite` + `cf` starter |
| [examples/cf-do-rpc](examples/cf-do-rpc) | Multi-package struct-based Durable Objects with Workers RPC |
| [examples/cf-do-sqlite](examples/cf-do-sqlite) | Embedded SQLite Durable Object (`ctx.storage.sql.exec`) |
| [examples/cf-streaming-sse](examples/cf-streaming-sse) | Streaming responses & Server-Sent Events |
| [examples/cf-ws-chat](examples/cf-ws-chat) | WebSocket Hibernation Durable Object chat room |
| [examples/cf-service-rpc](examples/cf-service-rpc) | `WorkerEntrypoint` Service Bindings RPC |

## Documentation

- [Getting Started](docs/getting-started.md) — prerequisites, project setup, building all three targets, local dev, and deploy.
- [Vite Plugins & `cf` CLI](docs/vite.md) — `moonflare/vite/js`, `moonflare/vite/wasm`, `.mbt?wasm` compute modules, generated types, and package exports.
- [Bindings Reference](docs/bindings.md) — complete API guide for HTTP, Streaming/SSE, WebSockets, Router, Env/context, KV, D1, R2, Durable Objects + SQLite + Hibernation, `WorkerEntrypoint` RPC, Queues, Cron, platform bindings, and outbound `fetch`.
- [Dual-Target Compilation](docs/dual-target.md) — how the CPS async transform, native JS backend, and WasmGC `wasm:js-string` builtins work across all three targets.
- [Benchmark Methodology](docs/benchmarks.md) — workloads, interleaved runs, checksum verification, bundle-size accounting, and local/live reproduction.

---

## Repository Layout

```text
moonflare/
├── src/runtime/      # Target-agnostic CPS async runtime + native JS & Wasm dispatch
├── src/host_ffi/     # WasmGC (wasm:js-string) and Wasm (bulk linear memory) host FFI
├── src/http/         # Request, Response, Headers, Url, Method, streams, cookies, form-data (native V8 on JS)
├── src/router/       # Async router with params, wildcards, middleware, errors
├── src/bindings/     # Typed Cloudflare bindings (KV, D1, R2, DO + SQLite + WS Hibernation, Service RPC, Queues, Cron, Cache, AI, Vectorize, Sockets, …)
├── src/testing/      # Pure MoonBit in-memory TestEnv mocks for moon test (all 3 targets)
├── runtime-js/       # Thin native JS adapter (moonflare/js) + Wasm shim/ops
├── vite-plugin/      # moonflare/vite/js, moonflare/vite/wasm + source/.mbti discovery + typed codegen
├── examples/         # cf-vite-starter, cf-do-rpc, cf-do-sqlite, cf-streaming-sse, cf-ws-chat, cf-service-rpc
├── benchmarks/       # Workloads, reference snapshot, benchmark runner
└── docs/             # Framework guides
```

## License

MIT
