# Moonflare

**Write Cloudflare Workers in idiomatic MoonBit targeting JavaScript on V8 (`--target js`)** — with full async support (`fetch`, KV, D1, R2, Durable Objects + SQLite + WebSocket Hibernation, Cloudflare Workflows, Queues, Cron, Streaming/SSE, Service Bindings RPC, Pipelines, Tail, Email) via MoonBit's native CPS `async` transform, zero-config direct V8 JS bindings (`cf_sys` v2), and a single 317-line JS entrypoint adapter (`runtime-js/native-js-worker.mjs`).

Moonflare ships as a thin MoonBit library plus a single Vite plugin (`import { moonflare } from "moonflare/vite"`): your Worker is pure MoonBit (`pub async fn fetch(...)`), compiling straight to V8's native `Request`/`Response`/`Promise`/`ReadableStream`/`FormData`/Cloudflare bindings with zero host dispatcher or JSON envelope overhead.

> **Need CPU-heavy WebAssembly?** Moonflare intentionally compiles Workers to JS only (`supported_targets = "js"`). For pure-compute Wasm kernels (e.g., `moon-js`, `moonsurf`, parsers, or media codecs), compile the kernel as a standalone Wasm module imported into your JS Worker or isolate it in a dedicated Worker behind a Cloudflare Service Binding.

---

## Quickstart

Scaffold and run a MoonBit Worker in three commands:

```bash
npm create moonflare my-worker
cd my-worker
npm run dev
```

Pick a template with `--template starter` (default), `--template router`, or `--template durable-object`.

Each scaffold includes `cloudflare.config.ts`, `vite.config.ts` (with `moonflare()` from `moonflare/vite`), `moon.mod`, `src/worker.mbt`, `src/moonflare.generated.mbt`, and `AGENTS.md` pointing agents to `node_modules/moonflare/skills/moonflare/SKILL.md`.

Or wire an existing repo manually — write `src/worker.mbt`:

```moonbit
///|
pub async fn fetch(
  req : @http.Request,
  _env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  let name = req.query("name").unwrap_or("World")
  @http.Response::text("Hello, \{name}!")
}
```

Point `cloudflare.config.ts` directly at `./src/worker.mbt` and register **`moonflare()`** from `moonflare/vite` alongside `@cloudflare/vite-plugin` v2:

```ts
// cloudflare.config.ts
import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-worker",
    entrypoint: "./src/worker.mbt",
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
  plugins: [moonflare(), cloudflare()],
});
```

Then use Cloudflare's standard `cf` CLI directly:

```bash
cf dev      # local workerd + Local Explorer + .mbt hot reload
cf build    # native JS -> .cloudflare/output/v1/ (4.38 KiB gz minimal)
cf deploy   # build & deploy directly to Cloudflare Workers
```

See the [runnable examples](#examples), the compile-checked [Cookbook](examples/cookbook), and the [Vite & Configuration guide](https://jmorrell.github.io/moonflare/start/vite/) for plugin options (default `.mbt` → `.js` → Worker `sourcemap: true`, built-in static `lint` checks) and `AppEnv` codegen. (`cf` uploads emitted source maps automatically; Wrangler users without `observability` should set `upload_source_maps: true`.)

### Agent Skill

Install the Moonflare coding-agent skill with:

```bash
npx skills add jmorrell/moonflare
```

Moonflare also ships the skill in the npm package at `node_modules/moonflare/skills/moonflare/SKILL.md` (exported as `moonflare/skill`) and automatically points agents to it from `moonflare.generated.mbt` headers and build-time lint diagnostics.

---

## Highlights: `SqlQuery <+` and Auto-Escaping `Html <+`

Moonflare uses MoonBit 1.0's `<+` string-builder templates for injection-safe SQL and XSS-safe HTML:

```moonbit
// Parameterized SQLite across both D1 and Durable Object SqlStorage
let q = @cf.SqlQuery::new()
q <+
  $|SELECT id, title, excerpt
  $|FROM articles
  $|WHERE status = \{"library"} AND id IN (\{q => q.write_in(ids)})
let articles : Array[Article] = db.query_as(q) // SQL NULL -> Option[T]
```

```moonbit
// Auto-escaping HTML with explicit URL sanitization and opt-in raw HTML
let doc = @http.Html::new()
doc <+
  $|<!doctype html>
  $|<h1>\{article.title}</h1>
  $|<a href="\{@http.Html::safe_url(article.source_url)}">Source</a>
  $|<section>\{@http.Html::raw(sanitized_body_html)}</section>
@http.Response::html(doc, headers=[("cache-control", "private, max-age=60")])
```

---

## Features

| Feature | What you get |
| --- | --- |
| **Unified HTTP, `&FetchInput`, `&ToHeaders`, `Html <+`, WebSockets & Router** | `@http.Request` & `@http.Response` everywhere (Worker `fetch`, Durable Object `fetch`, outbound `@http.fetch`, `ServiceFetcher::fetch`, `DurableObjectStub::fetch`), unified `&@http.FetchInput` (`String`, `@http.Url`, `@http.Request`) with typed `@http.Method` and `@http.FetchRedirect` (`Follow | Error | Manual`), WebSockets (`WebSocket`, `WebSocketPair`, `WebSocketMessage`, `websocket_upgrade_response`), safe-by-default `Response::html(Html)` + explicit `Response::html_raw(String)`, async response body consumers (`read_text`, `read_bytes`, `read_json`, `read_json_as`), `&@http.ToHeaders` (`@http.Headers`, `@cf.Headers`, `Array[(String, String)]`, `Map[String, String]`), `Request::query_int`, typed `@http.SameSite`, auto-escaping `@http.Html <+`, native V8 `FormData` (16 MiB + 1,000-part caps), native V8 `URL`, `@http.Cors`, and optional `@router.Router` with `:params`, `*wildcards`, `mount`, `@http.TypedKey` locals, and automatic OTel span route tracing |
| **Streaming & SSE** | Unified native V8 `ReadableStream` (`@http.ReadableStream` = `@cf.ReadableStream`, with `from_bytes`, `read_all`, `default_reader().read_bytes()`), `StreamWriter`, `create_stream_pair`, `Response::stream`, and `Response::sse` — pipe R2/Images streams directly with zero conversion |
| **Parameterized SQL (`SqlQuery <+`)** | Shared across D1 (`db.query`, `db.query_as`, `db.first_as`, `db.run_query`, `stmt.bind_params`) and Durable Object `SqlStorage` (`sql.exec_query`, `sql.exec_query_raw`, `sql.exec_params`), with `write_in` (safe empty-array handling), `SqlQuery::append`, unified SQL `NULL` → `Option[T]` decoding, and IEEE-754 safe integer enforcement on `Int64` |
| **Durable Objects + SQLite + WebSocket Hibernation** | Struct-based DOs (`pub using @notes { type Notes }`) implementing `@workers.DurableObject` with `fetch(Self, @http.Request) -> @http.Response`, synchronous SQLite, `SyncKvStorage`, `new_unique_id`, and WebSocket hibernation methods (`accept_websocket`, `get_websockets`, `get_tags`, `set_websocket_auto_response`), atomic `transaction_sync`, `block_concurrency_while`, `alarm`, compiler-checked `configure(cfg)` / `cfg.retryable(...)` (`cloudflare:durable-objects`), and lossless `StructuredValue` / `JsValue` attachments |
| **`WorkerEntrypoint`, Service RPC & Pipelines** | `@workers.WorkerEntrypoint` trait with `AppEnv`-native `::init`, typed RPC methods and `fetch()`, `@workers.PipelineTransformationEntrypoint`, `ctx.props()` / `ctx.props_as()`, loopback `ctx.exports`, `@cf.RpcStub` / `@cf.RpcTarget`, and `ServiceFetcher::{fetch(&@http.FetchInput), rpc, rpc_structured, rpc_js}` |
| **Cloudflare Workflows** | `@workers.WorkflowEntrypoint` trait (`AppEnv`-native `::init(ctx, env)` + `run(self, event, step)`), `WorkflowStep` (`do_step`, `do_step_as`, `do_step_structured`, `sleep`, `sleep_until`, `wait_for_event`), typed `RetryBackoff`, `@workers.NonRetryableError`, and instance management via `@cf.Workflow` / `WorkflowInstance` |
| **Zero-Config `cf_sys` v2 (`@cf`)** | Workers import `"jmorrell/moonflare/cf"` (`@cf`) with a single `"jmorrell/moonflare@0.1.0"` dependency; standalone third-party MoonBit libraries can depend directly on `jmorrell/cf_sys` (zero Moonflare dep). Generated directly from `@cloudflare/workers-types` + `@cloudflare/config`: **98 interfaces (532 methods/getters)**, **43 enums** with `Unknown(String)` / `Other(String)` fallbacks, **81 data structs** (including partial `IncomingRequestCfProperties`), **63 option structs**, native JS callbacks (`Headers::for_each`, `Tracing::start_active_span_async`), plus `StructuredValue` and ergonomic helpers in `extensions.mbt` and `sql.mbt` |
| **Ergonomic Storage & Platform Helpers** | `R2Bucket::{get_object, get_conditional -> R2GetResult, get_text, get_bytes, get_json, get_as, put_text, put_bytes, put_json, put_value, put_stream, delete_key, delete_keys}`, `KVNamespace::{get_text, put_text, get_json, get_as, put_value, get_bytes, put_bytes, get_with_metadata_{text,json,as}}`, `Ai::{run_json, run_as, run_bytes}`, `Vectorize::{query_vector, upsert_vectors, insert_vectors}`, `Queue::{send_text, send_json, send_value, send_bytes, send_batch_values}`, `Cache::{match_url, put_url, delete_url}`, `RateLimit::is_allowed`, `EmailMessage::new` |
| **Queues, Cron, Tail, Email & TCP** | Immediate native `MessageBatch::{ack, retry, ack_all, retry_all}` ordering, `@workers.on_scheduled`, typed `TailEvent` (`logs: Array[@cf.TraceLog]`, `exceptions: Array[@cf.TraceException]`), lazy inbound `on_email` (`raw_stream`, `raw_bytes`, multi-recipient `forward`, immediate `set_reject`, `reply`), unified rich `CfError` (`is_retryable`, `is_overloaded`, `name`, `stack`, `cause`, `raw`), `@workers.{tracing, cache, wait_until, env, exports}`, outbound `RequestInitCfProperties` on `@http.fetch`, and `@workers.connect_tcp` |
| **Typed `AppEnv` & RPC Codegen** | Generates `src/moonflare.generated.mbt` from `cloudflare.config.ts` for all 41 `cf@1.2` bindings, `AppExports`, `<DO>Namespace`, `<DO>Stub`, and `<Svc>Client` |
| **Testing (`moon test` + `cloudflare:test`)** | Pure-MoonBit `TestEnv` doubles in `jmorrell/moonflare/testing` plus real `workerd` tests via `@cloudflare/vitest-plugin` (`exports.default.fetch`, `runInDurableObject`, `runDurableObjectAlarm`, `evictDurableObject`, `introspectWorkflowInstance`) |

---

## Architecture

```text
                    Your Worker (pure MoonBit)
            @http / @router / @workers / @cf
                                │
                    moonflare() (moonflare/vite)
                                │
                                ▼
              Native JS Backend (--target js)
        Direct V8 Request / Response / Promise / FormData / URL
        Direct %async.suspend ↔ JS Promise & env[binding]
        runtime-js/native-js-worker.mjs (317-line JS adapter)
                                │
                                ▼
                       Cloudflare workerd
      fetch · scheduled · queue · tail · email · Durable Objects
      Workflows · Pipelines · WorkerEntrypoint · KV/D1/R2/AI/Vectorize
```

On `--target js`, Moonflare compiles directly to V8's native Web and Cloudflare Workers APIs with zero host shim, zero linear-memory serialization, and a `4.38 KiB` gzipped minimal Worker bundle (`14.15 KiB` gz for the full 8-workload benchmark Worker).

---

## Benchmarks

Measured on `darwin-arm64` inside Cloudflare's `workerd` (Miniflare `5.20261210.1` / `workerd 1.20261210.1`, 64-req warmup, 3 interleaved rounds, SHA-256 output parity verified before timing) and deployed live on Cloudflare Workers (`*.workers.dev`). Full tables, p95/p99 latencies, and raw JSON live in [benchmarks/RESULTS.md](benchmarks/RESULTS.md) and the [Benchmarks page](https://jmorrell.github.io/moonflare/benchmarks/).

### Local `workerd` Snapshot (MoonBit JS vs. TypeScript, Rust, and SharpFlare)

| Metric | TypeScript (V8 JS) | MoonBit JS (Native) | Rust (`workers-rs`) | SharpFlare (`net10.0-netwasm`) |
| :--- | ---: | ---: | ---: | ---: |
| **Total bundle (gzip)** *(3 MB Free)* | 1.60 KiB | **14.15 KiB** *(4.38 KiB min)* | 185.80 KiB | 303.54 KiB |
| **Local boot + 1st req p50** (ms) | **102.9** | 108.7 | 109.2 | 133.6 |
| **Plaintext** (RPS) | 2,497 | **2,572** *(1.03×)* | 2,558 *(1.02×)* | 2,501 *(1.00×)* |
| **JSON POST** (RPS) | **2,413** | 2,381 *(0.99×)* | 2,391 *(0.99×)* | 2,108 *(0.87×)* |
| **KV Read** (RPS) | **1,908** | 1,875 *(0.98×)* | 1,835 *(0.96×)* | 1,699 *(0.89×)* |
| **Markdown 2 KB** (RPS) | **1,841** | 1,789 *(0.97×)* | 1,752 *(0.95×)* | 1,645 *(0.89×)* |
| **Echo 0 B / 1 KB / 64 KB** (RPS) | 2,942 / 2,747 / **2,000** | **2,960** / **2,755** / 1,546 | 2,709 / 2,684 / 1,993 | 2,481 / 2,416 / 1,940 |

See the [Benchmarks page](https://jmorrell.github.io/moonflare/benchmarks/) for live `*.workers.dev` results (**1 ms** MoonBit JS startup vs. **3 ms** Rust) and historical Wasm target comparisons.

---

## Examples

| Example | Shows |
| --- | --- |
| [examples/cookbook](examples/cookbook) | Compile-checked real-world cookbook (Router + `TypedKey` + `FormData`, zero-dep `FromJson` validation, `Html <+`, `SqlQuery <+`, `UserVault` SQLite + WebSocket Hibernation DO, D1/R2/KV/Cache/Hyperdrive, Queues, OTel `..` cascades, Workflows + AI + Vectorize + `ImageResizer`/`SessionCache` + Email/Tail) |
| [examples/cf-vite-starter](examples/cf-vite-starter) | Minimal `moonflare()` + `cf` starter |
| [examples/cf-do-rpc](examples/cf-do-rpc) | Multi-package struct-based Durable Objects with Workers RPC and `DurableObject::configure` (`cfg.retryable`) |
| [examples/cf-do-sqlite](examples/cf-do-sqlite) | Embedded SQLite Durable Object with `SqlQuery <+`, `transaction_sync`, and `SyncKvStorage` |
| [examples/cf-streaming-sse](examples/cf-streaming-sse) | Streaming responses, Server-Sent Events, native V8 `FormData`, cookies, and `request.cf` |
| [examples/cf-ws-chat](examples/cf-ws-chat) | WebSocket Hibernation Durable Object chat room using unified `@http.Request`/`@http.Response` |
| [examples/cf-service-rpc](examples/cf-service-rpc) | `WorkerEntrypoint` Service Bindings RPC |
| [examples/cf-sys-demo](examples/cf-sys-demo) | Real `workerd` E2E tests across `jmorrell/cf_sys` platform bindings (KV, D1, R2, Queue, AI, Vectorize, Hyperdrive, Analytics, Rate Limit, Cache, Images, Workflows, Tracing, Secrets Store, Pipeline, Stream, Container, DispatchNamespace, SendEmail, WorkerLoader, Browser Run, and more) |
| [examples/cf-exports-props](examples/cf-exports-props) | Loopback `ctx.exports` (`AppExports`), `WorkerEntrypoint` `fetch()` + `ctx.props()`, and `bindings.json(...)` via `Env::var_json` |
| [examples/cf-workflows](examples/cf-workflows) | Cloudflare Workflows (`WorkflowEntrypoint`, `WorkflowStep`, `NonRetryableError`, `introspectWorkflowInstance`) |

## Documentation

Full documentation lives at **[jmorrell.github.io/moonflare](https://jmorrell.github.io/moonflare/)** (source in [website/src/content/docs/](website/src/content/docs/)):

- [Quickstart](https://jmorrell.github.io/moonflare/start/quickstart/) — project setup, `cf dev`, KV bindings, Vitest, and `cf deploy`.
- [Cookbook](https://jmorrell.github.io/moonflare/cookbook/) — compile-checked, real-world recipes for every Moonflare API.
- [From TypeScript to MoonBit](https://jmorrell.github.io/moonflare/start/from-typescript/) — side-by-side translation table for Workers developers.
- [Workers for MoonBit Developers](https://jmorrell.github.io/moonflare/start/workers-for-moonbit/) — isolates, bindings, storage choices, and `workerd` mental model.
- [Vite & Configuration](https://jmorrell.github.io/moonflare/start/vite/) — `moonflare()` plugin options and `AppEnv` / `AppExports` codegen.
- [How Moonflare Works](https://jmorrell.github.io/moonflare/reference/architecture/) — 3-layer JS-only architecture, `.mbti` codegen, and build-time lints.
- [Package & Namespace Reference](https://jmorrell.github.io/moonflare/reference/packages/) — public API surface across `@cf`, `@http`, `@workers`, `@router`, `@testing`, Vite plugin options, and `create-moonflare`.
- [Writing Workers](https://jmorrell.github.io/moonflare/workers/http-and-routing/) — HTTP & Routing, Entrypoints & RPC, Durable Objects, and Workflows.
- [Bindings (`@cf`)](https://jmorrell.github.io/moonflare/bindings/overview/) — Storage & Data (KV, D1, R2, Cache, Hyperdrive), Platform & AI, and Observability.
- [Testing](https://jmorrell.github.io/moonflare/testing/) — `@cloudflare/vitest-plugin` integration tests and `TestEnv` unit tests.
- [Benchmarks](https://jmorrell.github.io/moonflare/benchmarks/) — local `workerd` and live edge bundle sizes, throughput, and latency.

---

## Repository Layout

```text
moonflare/                          # moon.work workspace root
├── moon.work                       # Workspace manifest (./packages/cf_sys, ./packages/moonflare, ./examples, ./benchmarks)
├── packages/
│   ├── cf_sys/                     # Standalone jmorrell/cf_sys (js-only): direct V8 bindings (98 interfaces, 43 enums, 81 data structs, 63 option structs) + sql.mbt + extensions.mbt + structured.mbt + primitives.mbt
│   └── moonflare/                  # jmorrell/moonflare module (supported_targets = "js")
│       ├── cf/                     # Pure auto-re-export of jmorrell/cf_sys as @cf for Workers
│       ├── http/                   # Request, Response, Headers, &ToHeaders, &FetchInput + fetch, WebSockets, Html <+, Url, Method, Streams, Cookies, V8 FormData, Cors, TypedKey (zero dep on workers)
│       ├── workers/                # Everything in cloudflare:workers + runtime: Env, ExecutionContext, on_fetch/scheduled/queue/tail/email, DurableObject + SQLite/SyncKv/WS Hibernation/DurableObjectConfig::retryable, WorkerEntrypoint, WorkflowEntrypoint (+ NonRetryableError), PipelineTransformationEntrypoint, TCP Sockets, logging, timers, & cf_sys re-exports (tracing, cache, wait_until, env, exports, StructuredValue, SqlQuery)
│       ├── router/                 # Optional pure-MoonBit HTTP router (params, wildcards, mount, middleware, TypedKey, OTel tracing)
│       └── testing/                # Pure-MoonBit in-memory TestEnv doubles for `moon test`
├── tools/cf-sys-gen/               # Zero-config .d.ts -> IR -> MoonBit generator (extract.ts, emit-mbt.ts, generate.ts, manifest.json)
├── runtime-js/                     # Single 317-line native JS adapter (native-js-worker.mjs)
├── vite-plugin/                    # Single `moonflare()` plugin (moonflare/vite) + .mbti discovery + typed AppEnv/AppExports/RPC codegen
├── examples/                       # Runnable examples + compile-checked cookbook
├── benchmarks/                     # Benchmark workloads, results, and runner
└── website/                        # Astro Starlight documentation site (website/src/content/docs/)
```

## License

MIT
