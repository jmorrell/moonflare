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

Benchmark methodology, workload definitions, and reproduction commands live in the [Benchmark guide](docs/benchmarks.md).

Fresh MoonFlare results are generated into `benchmarks/RESULTS.md`:

```bash
node benchmarks/run-bench.mjs
```

`benchmarks/RESULTS.md` is a generated artifact — run the command above to populate numbers for your machine (or `node benchmarks/run-bench.mjs --mode live` for deployed Workers). The external SharpFlare and Rust reference numbers in `benchmarks/sharpflare-reference.json` are an older snapshot from a different machine and are kept strictly separate from same-machine MoonFlare runs.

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
