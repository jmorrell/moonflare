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

### Same-Machine Local `workerd` (`TypeScript` vs `MoonBit JS / WasmGC / Wasm`)

| Metric | TypeScript (V8 JS) | MoonBit (JS) | MoonBit (WasmGC) | MoonBit (Wasm) |
| :--- | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free limit)* | 1.60 KB | **17.43 KB** *(13.9 KB MoonBit + 3.5 KB shim)* | **51.09 KB** *(3.53 KB JS + 47.56 KB Wasm)* | **46.93 KB** *(3.53 KB JS + 43.40 KB Wasm)* |
| **Cold 1st request (p50)** | 21.7 ms | 33.3 ms | **25.4 ms** | **24.0 ms** |
| **Plaintext** (RPS) | 9,368 | 8,621 *(0.92×)* | 8,397 *(0.90×)* | 8,470 *(0.90×)* |
| **JSON POST** (RPS) | 8,083 | **8,282** *(1.02×)* | 7,934 *(0.98×)* | 7,546 *(0.93×)* |
| **CPU Sieve 100k** (RPS / p50) | 2,378 · 4.33 ms | 2,873 *(1.21×)* · 2.96 ms | **3,928** *(1.65×)* · **1.79 ms** | **3,535** *(1.49×)* · 2.14 ms |
| **KV Read** (RPS) | 6,883 | **7,447** *(1.08×)* | 7,007 *(1.02×)* | 7,227 *(1.05×)* |
| **Markdown 2 KB** (RPS) | 3,997 | 4,024 *(1.01×)* | **4,183** *(1.05×)* | 3,927 *(0.98×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | 8,162 / 8,842 / 7,922 | **8,593** / 8,001 / **7,658** | 8,273 / 7,582 / 3,070 | 7,212 / 7,298 / 2,362 |

### Live Cloudflare Workers (`*.workers.dev`, 2 ms Worker Startup Time)

| Workload (Live RPS / p50) | TypeScript (V8 JS) | MoonBit (JS) | MoonBit (WasmGC) | MoonBit (Wasm) |
| :--- | ---: | ---: | ---: | ---: |
| **Upload size (gzip)** | 2.02 KiB | 61.35 KiB | 65.72 KiB | 73.95 KiB |
| **Plaintext** | 461.9 · 19.2 ms | 439.3 · 18.4 ms | **501.4 · 16.4 ms** | **505.7 · 17.8 ms** |
| **JSON POST** | 599.6 · 19.3 ms | 708.0 · 19.0 ms | **751.6 · 18.0 ms** | 622.9 · 19.5 ms |
| **CPU Sieve 100k** | 423.6 · 15.5 ms | 409.9 · 17.3 ms | **479.4 · 14.3 ms** | 335.8 · 19.2 ms |
| **KV Read** | 577.8 · 24.0 ms | **593.6 · 20.9 ms** | 547.3 · 23.5 ms | 538.3 · 23.9 ms |
| **Markdown 2 KB** | 412.9 · 16.9 ms | 411.0 · 17.5 ms | **433.9 · 16.0 ms** | 344.7 · 19.9 ms |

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
