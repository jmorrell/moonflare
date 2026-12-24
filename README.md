# MoonFlare

**Write Cloudflare Workers in idiomatic MoonBit and compile the exact same Worker to JS, WasmGC, or Wasm** — with full async support (`fetch`, KV, D1, R2, Durable Objects + SQLite + WebSocket Hibernation, Cloudflare Workflows, Queues, Cron, Streaming/SSE, Service Bindings RPC) via MoonBit's native CPS `async` transform, native V8 JS interop on `--target js`, and zero-copy `wasm:js-string` builtins (`wasm_esm_integration_builtins`) on `--target wasm-gc`.

MoonFlare is a thin, SharpFlare-inspired library & two dedicated Vite plugins: your Worker is pure MoonBit (`pub async fn fetch(...)`), `moonflare/vite/js` compiles straight to V8's native `Request`/`Response`/`Promise`/Cloudflare bindings with zero host shim, and `moonflare/vite/wasm` shares the exact same MoonBit API over a 1-call bulk linear-memory ABI (`wasm-gc` with `wasm:js-string` or linear `wasm`).

---

## Quickstart (`cf` CLI + Vite — Zero Custom CLI)

Write a single MoonBit file (`src/worker.mbt`):

```moonbit
///|
pub async fn fetch(
  req : @http.Request,
  _env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response {
  let name = req.query("name").unwrap_or("World")
  @http.Response::text("Hello, \{name}!")
}
```

Point `cloudflare.config.ts` directly at `./src/worker.mbt` and register **`moonflare/vite/js`** alongside `@cloudflare/vite-plugin` v2:

```ts
// cloudflare.config.ts
import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-worker",
    entrypoint: "./src/worker.mbt",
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
    moonflareJs(),
    cloudflare(),
  ],
});
```

`moonflareJs()` is fixed to `--target js` (it ignores `MOONFLARE_TARGET`). To switch between `js` and `wasm-gc` from the CLI, branch on `MOONFLARE_TARGET` in `vite.config.ts`:

```ts
// vite.config.ts (env-selectable JS / WasmGC)
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";
import { moonflareWasm } from "moonflare/vite/wasm";

const target = process.env.MOONFLARE_TARGET || "js";
const moonflarePlugin =
  target === "wasm-gc"
    ? moonflareWasm()
    : moonflareJs();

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
cf deploy                             # build & deploy directly to Cloudflare Workers
```

See the [runnable examples](#examples) below and the [Vite & Configuration guide](https://jmorrell.github.io/moonflare/start/vite/) for all plugin options and `AppEnv` codegen.

In MoonBit v1.0-rc2, calling an `async fn` from another `async fn` needs no `await` keyword. A few quick gotchas:

- Add `"moonbitlang/core/json"` to `src/moon.pkg` when calling `@json.from_json`.
- Mark `ctx.wait_until` closures `noraise` and catch errors inside them (`ctx.wait_until(async fn() noraise { ... catch { _ => () } })`).
- Omit `async` on sync `@router.Router` route handlers (otherwise `E0067`), and omit `raise Error` on `fetch` when delegating to `router.handle(...)` (otherwise `E0024`, since `handle` is `noraise`).

See the [Bindings guide](https://jmorrell.github.io/moonflare/bindings/overview/) for Cloudflare APIs and [JS vs. WasmGC](https://jmorrell.github.io/moonflare/start/targets/) for choosing a target.

---

## Features

| Feature | What you get |
| --- | --- |
| **HTTP, CORS & Optional Router** | `@http.on_fetch`, typed `Request` / `Response` / `Headers` / `Url` / `Method`, `@http.Cors` (`with_cors`, `preflight`, `Router::use_cors`), plus MoonFlare's optional `@router.Router` helper (not a Cloudflare runtime binding) with `:params`, `*wildcards`, middleware, 404/405 handling, error hooks, and automatic OTel root-span `http.route` / `"{METHOD} {ROUTE}"` / error tracing via `cloudflare:workers` `tracing` |
| **Streaming & SSE** | `ReadableStream`, `StreamWriter`, `create_stream_pair`, `Response::stream`, and `Response::sse` with backpressure & cancellation on both JS and WasmGC |
| **WebSockets & DO Hibernation** | `WebSocketPair`, `WebSocket`, `WebSocketMessage`, `DurableObjectResponse::websocket_upgrade`, `ctx.accept_websocket` / `get_websockets` / `get_tags` / `set_websocket_auto_response`, and `web_socket_message` / `close` / `error` hooks |
| **Durable Objects + SQLite + RPC** | Struct-based DOs (`pub using @notes { type Notes }`) auto-exported as Cloudflare `extends DurableObject` classes with embedded SQLite (`ctx.storage.sql.exec` / `database_size`), typed helpers (`get_as`, `put_value`, `rows_as`, `one_as`), `block_concurrency_while`, `incarnation`-safe caching, real Workers RPC methods, `retryable_methods` (`cloudflare:durable-objects`), and `alarm()` |
| **`WorkerEntrypoint`, Service RPC & Pipelines** | `@bindings.WorkerEntrypoint` trait with RPC methods and `fetch()` handlers, `@bindings.PipelineTransformationEntrypoint` (`cloudflare:pipelines`), `ctx.props()`, loopback `ctx.exports`, `@cf.RpcStub` / `@cf.RpcTarget`, `ServiceFetcher`, and typed RPC stubs via `#derive(ToJson, FromJson)` |
| **Cloudflare Workflows** | `@bindings.WorkflowEntrypoint` trait (`init(ctx, env)` + `pub async fn <Name>::run(self, event, step)`), `WorkflowStep` durable steps (`do_step`, `do_step_as`, `sleep`, `sleep_until`, `wait_for_event`), `@bindings.NonRetryableError` (`cloudflare:workflows`), `WorkflowEvent` / `WorkflowStepEvent` (`payload_as`), `WorkflowStepContext`, `WorkflowStepConfig` retries & timeout, and triggering/status/events via `@cf.Workflow` |
| **Typed `AppEnv` & RPC Codegen** | Generates `src/moonflare.generated.mbt` from `cloudflare.config.ts` with type-safe `AppEnv` (all 41 `cf@1.2` bindings, warning clearly on unrecognized future types), `AppExports`, `<DO>Namespace`, `<DO>Stub`, and `<Svc>Client`: zero stringly-typed binding names, manual JSON, or `env` self-binding duplication; `bindings.json(...)` maps to `Env::var_json` |
| **Platform Bindings (`@cf` / `jmorrell/cf_sys`)** | Workers import `"jmorrell/moonflare/cf"` (`@cf`) with a single `"jmorrell/moonflare@0.1.0"` dependency in `moon.mod`. `jmorrell/moonflare/cf` auto-re-exports `jmorrell/cf_sys`, while standalone third-party MoonBit libraries can depend directly on `jmorrell/cf_sys` with zero MoonFlare dependency and identical types. Auto-generated from `@cloudflare/workers-types` + `@cloudflare/config` plus pure-MoonBit ergonomic extensions (`packages/cf_sys/extensions.mbt`): **69 Cloudflare & Web interfaces**, **34 literal-union enums**, **53 typed option structs**, **47 data/result structs**, singletons/globals (`@cf.tracing()`, `cache()`, `crypto()`, `caches()`, `env()`, `exports()`, `wait_until`, `with_env*`, `with_exports*`, `fetch(...)`), Web & runtime constructors (`EmailMessage::new`, `RpcStub::new`, `Headers::new`, `Request::new`, `Response::new`), `CfError`, `EnvLike`, and `SpanAttrValue` |
| **Workers KV** | `@cf.KVNamespace::from_env(env, "KV")`: `get_text`, `get_json`, `get_as`, `get_bytes`, `put_text`, `put_value`, `put_bytes`, `delete`, typed `list() -> KVNamespaceListResult` (`KVNamespaceListKey`) |
| **D1 SQLite** | `@cf.D1Database` / `D1PreparedStatement`: `prepare`, `bind_values`, `bind_one`, `first`, `first_col`, `first_as`, `all() -> D1Result` (with `rows_as` + typed `D1Meta`), `run() -> D1Result`, `batch() -> Array[D1Result]`, `exec() -> D1ExecResult` |
| **R2 Object Storage & Streaming** | `@cf.R2Bucket` / `R2Object` / `R2ObjectBody`: `put_text`, `put_bytes`, `put` (streams/`JsValue`), `get`, `get_text`, `get_bytes`, `head`, `delete`, `delete_many`, `list(options? : R2ListOptions)`, `http_metadata()`, `custom_metadata()`, `read_bytes()`, `body() -> @cf.ReadableStream` (zero-copy bridge via `@http.ReadableStream::from_cf_sys` / `to_cf_sys`) |
| **Full Platform Bindings** | `@cf`: Cache, Workers AI, AI Search (`AiSearchInstance`, `AiSearchNamespace`), Agent Memory, Analytics SQL, Artifacts, Browser Run (`BrowserRun` + `quick_action`), Flagship, Media Transformations, OIDC Token, RealtimeKit, Version Metadata, K2 Streams, OTLP Ingester, Federated Credentials (`AwsCredentialBinding`, `FederatedCredentialBinding`), mTLS & Workers VPC (`Fetcher`), Vectorize, Hyperdrive, Analytics Engine, Rate Limiter, Images, Workflows client, Tracing, Pipeline, Secrets Store, Stream, Container, DispatchNamespace, SendEmail + `EmailMessage::new` (`cloudflare:email`), WorkerLoader, Crypto/SubtleCrypto, `fetch`/`Request`/`Response`/`Headers`; `@bindings`: Assets, TCP Sockets (`connect_tcp`), Tail & Email handlers, `FormData`, Cookies (`parse_cookies` / `SetCookie`), `Request::cf()`, `ctx.pass_through_on_exception()` |
| **Queues** | Producer `@cf.Queue` (`send`, `send_value`, `send_batch`) and consumer `@bindings.on_queue` with `MessageBatch` (`ack`, `retry`, `ack_all`, `retry_all`) and `QueueMessage` (`body_as`) |
| **Cron Triggers** | `@bindings.on_scheduled` with `ScheduledEvent` (`cron`, `scheduled_time_ms`) |
| **Outbound `fetch` & Streaming** | `@bindings.fetch` → typed `FetchResponse` (`text`, `json`, `header`, `ok`) with `timeout_ms` / `redirect`; `@bindings.fetch_stream` → `StreamingFetchResponse` with `url`, `redirected`, `headers`, streamed body, and `.cancel()` |
| **Structured Logging & Time** | `@runtime.log_info` / `log_warn` / `log_error` emit structured event + optional `Json` data, plus cross-target `@runtime.now_ms()` (`Date.now()`) and `@runtime.sleep_ms(ms)` (`setTimeout`) on both JS and WasmGC |
| **Testing (`moon test` + `cloudflare:test`)** | Slim pure-MoonBit `TestEnv` doubles in `packages/moonflare/testing` for HTTP handlers, routers, `Env` vars, `fetch` mocks, and Durable Object storage / SQLite / alarms (`with_var`, `with_fetch_mock`, `with_do_storage`, `do_context`, `with_sql_handler`, `with_sql_rows`) **plus** real `workerd` tests for Cloudflare bindings (KV, D1, R2, Queues, Cache, Workflows, Tracing, …) and Durable Objects via `@cloudflare/vitest-plugin` (`SELF.fetch`, direct DO RPC, `runInDurableObject`, `runDurableObjectAlarm`, `evictDurableObject`) |
| **Env & background work** | `Env::var_opt` / `Env::var_required` / `Env::var_json` for secrets, vars, and JSON bindings, `ExecutionContext::props` / `wait_until`, top-level `@runtime.wait_until` / `@cf.wait_until`, scoped `@cf.with_env*` / `@cf.with_exports*`, and `ctx.pass_through_on_exception()` |
| **Dual-target JS / WasmGC** | One codebase, one async runtime: `--target js` (`moonflare/vite/js`) and `--target wasm-gc` (`moonflare/vite/wasm`) |

### Worker Imports (`@cf`) and Standalone `jmorrell/cf_sys`

Workers import `"jmorrell/moonflare/cf"` (`@cf`), requiring only a single `"jmorrell/moonflare@0.1.0"` dependency in `moon.mod`. `jmorrell/moonflare/cf` auto-re-exports `jmorrell/cf_sys`, while standalone third-party MoonBit libraries can still depend directly on `jmorrell/cf_sys` (`packages/cf_sys/`, which depends only on `moonbitlang/core/json`) with zero `jmorrell/moonflare` dependency and identical types.

`jmorrell/cf_sys` is the single source of truth for all 41 `cf@1.2` Cloudflare platform bindings and Web/Workers runtime APIs. Its pure-MoonBit ergonomic extensions (`packages/cf_sys/extensions.mbt`) add typed helpers such as `KVNamespace::get_as` / `put_value`, `D1PreparedStatement::bind_values` / `first_as`, `D1Result::rows_as`, `R2Bucket::put_text` / `get_text` / `put_bytes` / `get_bytes`, `R2ObjectBody::read_bytes`, `Queue::send_value`, `RateLimit::is_allowed`, `Cache::match_url` / `put_url` / `delete_url`, `AiSearchInstance::search_query`, `AnalyticsSQLBinding::query_sql`, and `AwsCredentialBinding::handle_response`. It ships **69 Cloudflare & Web interfaces**, **34 literal-union enums**, **53 typed option structs**, **47 data/result structs**, singletons/globals (`@cf.tracing()`, `cache()`, `crypto()`, `caches()`, `env()`, `exports()`, `wait_until`, `with_env*`, `with_exports*`, `fetch(...)`), Web & runtime constructors (`EmailMessage::new`, `RpcStub::new`, `Headers::new`, `Request::new`, `Response::new`), `CfError`, and the `EnvLike` trait (raw `JsValue` and `@runtime.Env`). A third-party library (for example a JSON-RPC package) can depend on `jmorrell/cf_sys` or `jmorrell/moonflare/http` with no npm or Vite required. `jmorrell/moonflare/bindings` handles entrypoint wiring, traits, and runtime bridges (Durable Objects + SQLite/WebSocket Hibernation/`retryable_methods`, `WorkerEntrypoint`, `WorkflowEntrypoint` + `NonRetryableError`, `PipelineTransformationEntrypoint`, `on_scheduled` / `on_queue` / `on_tail` / `on_email`, WebSockets, TCP Sockets, and outbound `fetch` / `fetch_stream`). The repository is a `moon.work` workspace with members `./packages/cf_sys`, `./packages/moonflare`, `./examples`, and `./benchmarks`.

---

## Architecture

```text
                 Your Worker (pure MoonBit)
       @http / @router / @bindings / @cf / @runtime
                          │
           ┌──────────────┴──────────────┐
           ▼ (moonflare/vite/js)         ▼ (moonflare/vite/wasm)
   Native JS Backend             WasmGC (wasm:js-string)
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

Measured on `darwin-arm64` inside Cloudflare's `workerd` (Miniflare `5.20261210.1` / `workerd 1.20261210.1`, 64-req JIT warmup, 3 interleaved rounds, SHA-256 output parity verified before timing) and deployed live on Cloudflare Workers (`*.workers.dev`). Full tables, p95/p99 latencies, and raw JSON live in [benchmarks/RESULTS.md](benchmarks/RESULTS.md) and the [Benchmarks page](https://jmorrell.github.io/moonflare/benchmarks/).

### Same-Machine Local `workerd` (6 Runtimes: `TypeScript` vs `MoonBit` vs `Rust` vs `SharpFlare`)

One isolated `workerd` instance per runtime (all on identical `workerd 1.20261210.1` via Miniflare `5.20261210.1`), 64 discarded warmup requests, 3 interleaved rounds, verified SHA-256 output parity across all 6 runtimes × 8 workloads:

| Metric | TypeScript (V8 JS) | MoonBit (JS · Native) | MoonBit (WasmGC · `js-string`) | Rust (`workers-rs`) | SharpFlare (`net10.0-netwasm`) | SharpFlare (`net12.0-wasi`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free)* | 1.60 KB | **14.15 KB** *(4.38 KB min)* | **56.34 KB** *(6.30 + 50.03)* | 185.80 KB *(5.67 + 180.12)* | 303.54 KB *(43.70 + 259.84)* | 728.00 KB *(8.10 + 719.90)* |
| **Cold start p50** (ms) | **102.9** | 108.7 | 110.8 | 109.2 | 133.6 | 115.8 |
| **Plaintext** (RPS) | 2,497 | **2,572** *(1.03×)* | 2,435 *(0.98×)* | 2,558 *(1.02×)* | 2,501 *(1.00×)* | 2,551 *(1.02×)* |
| **JSON POST** (RPS) | 2,413 | 2,381 *(0.99×)* | 2,283 *(0.95×)* | 2,391 *(0.99×)* | 2,108 *(0.87×)* | **2,427** *(1.01×)* |
| **CPU Sieve 100k** (RPS) | 1,688 | 1,311 *(0.78×)* | 1,574 *(0.93×)* | 1,557 *(0.92×)* | **1,746** *(1.03×)* | 1,702 *(1.01×)* |
| **KV Read** (RPS) | **1,908** | 1,875 *(0.98×)* | 1,771 *(0.93×)* | 1,835 *(0.96×)* | 1,699 *(0.89×)* | 1,872 *(0.98×)* |
| **Markdown 2 KB** (RPS) | **1,841** | 1,789 *(0.97×)* | 1,686 *(0.92×)* | 1,752 *(0.95×)* | 1,645 *(0.89×)* | 1,807 *(0.98×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | 2,942 / 2,747 / **2,000** | **2,960** / **2,755** / 1,546 | 2,633 / 2,581 / 1,874 | 2,709 / 2,684 / 1,993 | 2,481 / 2,416 / 1,940 | 2,933 / 1,849 / 1,885 |

### Live Cloudflare Workers (`*.workers.dev`, **1 ms** MoonBit Startup vs **3 ms** Rust)

| Workload (Live RPS / p50) | TypeScript (`2.02 KiB` gz) | MoonBit JS (`23.51 KiB` gz) | MoonBit WasmGC (`52.72 KiB` gz) | Rust (`188.08 KiB` gz) |
| :--- | ---: | ---: | ---: | ---: |
| **Worker Startup Time** | — | **1 ms** | **1 ms** | 3 ms |
| **Plaintext** | 412.7 · 18.7 ms | 491.3 · 19.5 ms | **540.0 · 16.2 ms** | 497.1 · 17.6 ms |
| **JSON POST** | 683.6 · 17.9 ms | 622.5 · 20.0 ms | **760.5 · 16.5 ms** | 702.0 · 18.2 ms |
| **CPU Sieve 100k** | 375.9 · 17.7 ms | 394.7 · 18.5 ms | **478.6 · 14.4 ms** | 450.7 · 14.3 ms |
| **KV Read** | 600.9 · 19.4 ms | 550.5 · 23.4 ms | **607.3 · 21.1 ms** | 560.7 · 23.6 ms |
| **Markdown 2 KB** | 373.0 · 18.9 ms | 393.1 · 19.6 ms | **457.4 · 15.1 ms** | 435.7 · 15.8 ms |
| **Echo 64 KB** | 342.4 · 29.9 ms | 432.8 · 28.4 ms | **493.2 · 23.6 ms** | 432.5 · 29.8 ms |

Reproduce locally or against live Workers:

```bash
node benchmarks/run-bench.mjs
node benchmarks/run-bench.mjs --mode live --urls '{"typescript":"...","moonbit-js":"...","moonbit-wasm-gc":"..."}'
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
| [examples/cf-sys-demo](examples/cf-sys-demo) | Real `workerd` tests for `jmorrell/cf_sys` platform bindings (KV, D1, R2, Queue producer, AI, Vectorize, Hyperdrive, Analytics, Rate Limit, Cache, Images, Workflows, Tracing, Secrets Store, Pipeline, Stream, Container, DispatchNamespace, SendEmail, WorkerLoader) |
| [examples/cf-exports-props](examples/cf-exports-props) | Loopback `ctx.exports` (`AppExports`), `WorkerEntrypoint` `fetch()` + `ctx.props()`, generated `greeter(props=...)`, and `bindings.json(...)` via `Env::var_json` |
| [examples/cf-workflows](examples/cf-workflows) | Cloudflare Workflows (`WorkflowEntrypoint`, `WorkflowStep` `do_step`/`sleep`/`wait_for_event`, `introspectWorkflowInstance`) |

## Documentation

Full documentation lives at **[jmorrell.github.io/moonflare](https://jmorrell.github.io/moonflare/)** (source in [website/src/content/docs/](website/src/content/docs/)):

- [Quickstart](https://jmorrell.github.io/moonflare/start/quickstart/) — project setup, `cf dev`, KV bindings, Vitest, and `cf deploy`.
- [From TypeScript to MoonBit](https://jmorrell.github.io/moonflare/start/from-typescript/) — side-by-side translation table for Workers developers.
- [Workers for MoonBit Developers](https://jmorrell.github.io/moonflare/start/workers-for-moonbit/) — isolates, bindings, storage choices, and `workerd` mental model.
- [Vite & Configuration](https://jmorrell.github.io/moonflare/start/vite/) — `moonflare/vite/js`, `moonflare/vite/wasm`, and `AppEnv` / `AppExports` codegen.
- [Writing Workers](https://jmorrell.github.io/moonflare/workers/http-and-routing/) — HTTP & Routing, Entrypoints & RPC, Durable Objects (SQLite + WebSocket hibernation), and Workflows.
- [Bindings (`@cf`)](https://jmorrell.github.io/moonflare/bindings/overview/) — Storage & Data (KV, D1, R2, Cache, Hyperdrive), Platform & AI, and Observability (Tracing, Logging, Timers).
- [Testing](https://jmorrell.github.io/moonflare/testing/) — `@cloudflare/vitest-plugin` integration tests and `TestEnv` unit tests.
- [Benchmarks](https://jmorrell.github.io/moonflare/benchmarks/) — local `workerd` and live edge bundle sizes, throughput, and latency.

---

## Repository Layout

```text
moonflare/                          # moon.work workspace root
├── moon.work                       # Workspace manifest (./packages/cf_sys, ./packages/moonflare, ./examples, ./benchmarks)
├── packages/
│   ├── cf_sys/                     # Standalone jmorrell/cf_sys: single source of truth for Cloudflare platform bindings (69 interfaces, 34 enums, 53 option structs, 47 data structs, extensions.mbt; 0 MoonFlare dep)
│   └── moonflare/                  # jmorrell/moonflare module
│       ├── cf/                     # Auto-re-exports jmorrell/cf_sys as @cf for Workers
│       ├── runtime/                # Target-agnostic CPS async runtime + native JS & WasmGC dispatch
│       ├── host_ffi/               # WasmGC (wasm:js-string + bulk linear memory) host FFI
│       ├── http/                   # Request, Response, Headers, Url, Method, streams, cookies, form-data (native V8 on JS)
│       ├── router/                 # Optional pure-MoonBit HTTP router helper (params, wildcards, middleware, errors)
│       ├── bindings/               # Entrypoint wiring & runtime bridges: DO + sync SQLite/KV/transaction_sync + WS Hibernation + retryable_methods, WorkerEntrypoint / WorkflowEntrypoint (+ NonRetryableError) / PipelineTransformationEntrypoint, on_scheduled/queue/tail/email, WebSockets, TCP Sockets, outbound fetch
│       └── testing/                # Pure MoonBit in-memory TestEnv doubles for handlers, routers, Env vars, fetch mocks, and DO storage/SQLite/alarms (js + wasm-gc)
├── tools/cf-sys-gen/               # .d.ts -> IR -> MoonBit (js + wasm-gc) + ESM bridge generator
├── runtime-js/                     # Thin native JS adapter (moonflare/js) + Wasm shim/ops
├── vite-plugin/                    # moonflare/vite/js, moonflare/vite/wasm + source/.mbti discovery + typed codegen
├── examples/                       # cf-vite-starter, cf-do-rpc, cf-do-sqlite, cf-streaming-sse, cf-ws-chat, cf-service-rpc, cf-sys-demo, cf-exports-props, cf-workflows
├── benchmarks/                     # Workloads, reference snapshot, benchmark runner
└── website/                        # Astro Starlight documentation site (website/src/content/docs/)
```

## License

MIT
