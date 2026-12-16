# MoonFlare

**Write Cloudflare Workers in idiomatic MoonBit and compile the exact same Worker to JS, WasmGC, or Wasm** — with full async support (`fetch`, KV, D1, R2, Durable Objects, Queues, Cron) via MoonBit's native CPS `async` transform. No JSPI, no Asyncify, and no `wasm:js-string` blocker on `workerd`.

MoonFlare is a thin, SharpFlare-inspired framework: your Worker is pure MoonBit, the async runtime is target-agnostic, and one small host shim connects the compiled module to Cloudflare's bindings on every backend.

---

## Quickstart

```moonbit
///|
async fn handle(
  req : @http.Request,
  _env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response {
  let name = match req.query("name") {
    Some(n) => n
    None => "World"
  }
  @http.Response::text("Hello, \{name}!")
}

///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  @http.on_fetch(handle)
}
```

The generated entry shim exports `mf_dispatch` and `mf_resolve`, forwarding them to `@runtime.dispatch` and `@runtime.resolve`.

```bash
moonflare new hello --template minimal
cd hello
moonflare dev                         # local workerd via Miniflare
moonflare build --target js
moonflare build --target wasm-gc
moonflare build --target wasm
moonflare deploy                      # build + wrangler deploy
```

In MoonBit v1.0-rc2, calling an `async fn` from another `async fn` needs no `await` keyword — just call it. See the [Bindings reference](docs/bindings.md) for the full API and the [Dual-target guide](docs/dual-target.md) for how the same source runs on all three backends.

---

## Features

| Feature | What you get |
| --- | --- |
| **HTTP & Router** | `@http.on_fetch`, typed `Request` / `Response` / `Headers` / `Url` / `Method`, and `@router.Router` with `:params`, `*wildcards`, middleware, 404/405 handling, and error hooks |
| **Workers KV** | `@bindings.kv` → `KvNamespace`: `get`, `get_bytes`, `get_json`, `put`, `put_bytes`, `delete`, `list` |
| **D1 SQLite** | `@bindings.d1` → `D1Database` / `D1PreparedStatement`: `prepare`, `bind`, `bind_one`, `all`, `first`, `run`, `exec`, `batch` |
| **R2 Object Storage** | `@bindings.r2` → `R2Bucket`: `get`, `get_text`, `put`, `put_text`, `head`, `delete`, `delete_many`, `list` |
| **Durable Objects + Alarms** | Client `DurableObjectNamespace` / `DurableObjectStub::fetch`, server `on_durable_object_fetch` / `on_durable_object_alarm`, persistent `DurableObjectStorage` including alarms |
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
                          │ same source compiled for js, wasm-gc, wasm
                          ▼
              src/runtime  (target-agnostic CPS async bridge)
        host_call / dispatch / resolve · %async.suspend + %async.run
                          │
                          ▼
                    src/host_ffi
       host_js.mbt (zero-copy __mf_* globals)  │  host_wasm.mbt ("mf" u32 LE chunks)
                          │
                          ▼
                    runtime-js
   shim.mjs · cf-dispatch.mjs · js-host.mjs · wasm-host.mjs
                          │
                          ▼
                   Cloudflare workerd
      fetch · scheduled · queue · Durable Objects · KV/D1/R2/Queues
```

All three targets export the same three entrypoints: `mf_init`, `mf_dispatch(task_id, kind)`, and `mf_resolve(call_id, ok)`. The host shim translates every Cloudflare event (HTTP, cron, queue, Durable Object fetch/alarm) into a uniform meta+body payload and dispatches the matching MoonBit handler.

---

## Benchmarks

Measured on `darwin-arm64` inside Cloudflare's `workerd` (Miniflare `4.20260730.0`, 2 interleaved rounds, output-checksum verified) and deployed live on Cloudflare Workers (`*.workers.dev`). Full tables, p95/p99 latencies, and raw JSON live in [benchmarks/RESULTS.md](benchmarks/RESULTS.md) and the [Benchmark guide](docs/benchmarks.md).

### Same-Machine Local `workerd` (`TypeScript` vs `MoonBit JS / WasmGC / Wasm` vs `Rust`)

Measured on `darwin-arm64` inside identical `workerd 1.20261210.1` (Wrangler `4.175.0`, 2 interleaved rounds, verified SHA-256 output parity across all 5 runtimes):

| Metric | TypeScript (V8 JS) | MoonBit (JS) | MoonBit (WasmGC) | MoonBit (Wasm) | Rust (`workers-rs`) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free limit)* | 1.60 KB | **17.43 KB** | **51.67 KB** *(3.62 KB JS + 48.05 KB Wasm)* | **47.41 KB** *(3.62 KB JS + 43.79 KB Wasm)* | 185.80 KB *(5.67 KB JS + 180.12 KB Wasm)* |
| **Cold 1st request (p50)** | 104.0 ms | 113.5 ms | 106.6 ms | **100.3 ms** | 105.4 ms |
| **Plaintext** (RPS) | 2,289 | 2,307 *(1.01×)* | 2,254 *(0.98×)* | 2,282 *(1.00×)* | **2,362** *(1.03×)* |
| **JSON POST** (RPS) | **2,416** | 1,877 *(0.78×)* | 2,158 *(0.89×)* | 2,050 *(0.85×)* | 2,255 *(0.93×)* |
| **CPU Sieve 100k** (RPS / p50) | 997 · 8.25 ms | 1,296 *(1.30×)* · 5.91 ms | **1,504** *(1.51×)* · **5.10 ms** | 1,313 *(1.32×)* · 5.94 ms | 1,467 *(1.47×)* · 5.21 ms |
| **KV Read** (RPS) | **1,880** | 1,740 *(0.93×)* | 1,730 *(0.92×)* | 1,558 *(0.83×)* | 1,733 *(0.92×)* |
| **Markdown 2 KB** (RPS) | 1,588 | 1,544 *(0.97×)* | 1,522 *(0.96×)* | 1,543 *(0.97×)* | **1,604** *(1.01×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | 2,599 / 2,459 / 1,281 | 2,432 / 2,401 / 1,555 | 2,508 / 2,341 / **1,716** *(1.34×)* | 2,447 / 2,331 / 1,588 | 2,528 / 2,282 / 1,426 |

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

- [Getting Started](docs/getting-started.md) — prerequisites, scaffolding, building all three targets, local dev, and deploy.
- [Bindings Reference](docs/bindings.md) — complete API guide for HTTP, Router, Env/context, KV, D1, R2, Durable Objects, Queues, Cron, and outbound `fetch`.
- [Dual-Target Compilation](docs/dual-target.md) — how the CPS async transform and JS/Wasm host transports work, why `workerd` blocks `wasm:js-string` today, and which target to pick.
- [CLI Reference](docs/cli.md) — `moonflare new`, `build`, `dev`, `deploy`, templates, flags, and bundle-size output.
- [Benchmark Methodology](docs/benchmarks.md) — workloads, interleaved runs, checksum verification, bundle-size accounting, and local/live reproduction.

---

## Repository Layout

```text
moonflare/
├── src/runtime/      # Target-agnostic CPS async runtime and event dispatch
├── src/host_ffi/     # JS (zero-copy) and Wasm/WasmGC (u32 chunk) host transports
├── src/http/         # Request, Response, Headers, Url, Method, on_fetch
├── src/router/       # Async router with params, wildcards, middleware, errors
├── src/bindings/     # Typed Cloudflare bindings (KV, D1, R2, DO, Queues, Cron, fetch)
├── runtime-js/       # Cloudflare Workers JS shim + binding executor
├── cli/              # moonflare new / build / dev / deploy
├── examples/         # minimal hello worker and full showcase
├── benchmarks/       # Workloads, reference snapshot, benchmark runner
└── docs/             # Framework guides
```

## License

MIT
