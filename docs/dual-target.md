# Dual-Target Compilation: JS, WasmGC & Wasm

MoonFlare compiles the **exact same MoonBit Worker source** to three backends with zero target `#if` blocks in user code. In practice, most Workers should default to **JS** and reach for Wasm only when it earns its keep — this guide frames that decision.

| Target | Plugin | Build Command *(env-selectable `vite.config.ts`)* | Output | Transport |
| --- | --- | --- | --- | --- |
| **JS (Native)** | `moonflare/vite/js` | `cf build` | Native ES module (`moonflare/js`) | Direct V8 `Request`/`Response`/`URL`/`Promise` & native Cloudflare bindings — zero host shim |
| **WasmGC** | `moonflare/vite/wasm` | `MOONFLARE_TARGET=wasm-gc cf build` | Compact WasmGC binary + `wasm-opt -Oz` | **Zero-copy `wasm:js-string` builtins** (`wasm_esm_integration_builtins`) + 1-call bulk linear-memory binary bodies |
| **Wasm** | `moonflare/vite/wasm` | `MOONFLARE_TARGET=wasm cf build` | Linear-memory Wasm binary + `wasm-opt -Oz` | 1-call bulk `Uint8Array.set()` over reserved pre-heap window `[4096..131072)` (`heap-start-address: 131072`) |

---

## JS first, Wasm when it pays

- **Default to `--target js`** (`moonflare/vite/js`) for I/O-heavy APIs, JSON, KV, D1, streaming/SSE, WebSockets, and the smallest overall bundle sizes (`4.38 KB` gz minimal, `14.15 KB` gz full 8-workload worker) — it matches TypeScript on plaintext/echo/KV with the fastest builds and zero Wasm toolchain.
- **Pick `--target wasm-gc`** (`moonflare/vite/wasm`) for CPU-intensive Workers (sieve, parsing, crypto, image/AST transforms) — at `56.34 KB` gz full (`3.3× smaller` than Rust's `185.80 KB`), it uses Cloudflare's `wasm_esm_integration_builtins` (`wasm:js-string` + `wasm:js/string-constants`) for zero-copy JS strings and **1 ms** Wrangler-reported edge startup vs **3 ms** for Rust.
- **Mix them**: import a pure MoonBit compute package as a standalone `.mbt?wasm` module from inside a JS/TS worker (`import { fib } from "./compute/compute.mbt?wasm"`) — WasmGC compute where it matters, native JS for everything else. See the [Vite guide](vite.md#standalone-mbtwasm-compute-modules).

---

## What works identically on both

The MoonBit API surface is identical across `js` and `wasm-gc`, including:

- `fetch`, `scheduled`, `queue`, `tail`, `email` handlers.
- HTTP, Router, Headers, Cookies, FormData, `Request::cf()`.
- Streaming & SSE (`ReadableStream`, `StreamWriter`, `create_stream_pair`, `Response::stream`, `Response::sse`).
- WebSockets (`WebSocketPair`, `WebSocket`, `WebSocketMessage`) and Durable Object Hibernation hooks.
- KV, D1, R2 buffered and **streaming** (`get_stream` / `put_stream` with `R2StreamObject` / `R2ObjectMeta`), Queues, Cache, Assets, Workers AI, Vectorize, Hyperdrive, TCP Sockets, Analytics Engine, Rate Limiter, Tail & Email.
- Outbound `fetch` (with `timeout_ms` / `redirect`) and streaming `fetch_stream` (`StreamingFetchResponse` with `url`, `redirected`, `headers`, `ReadableStream` body, and `.cancel()`).
- Structured logging via `@runtime.log_info` / `log_warn` / `log_error` (native `console.*` on JS; host `core.log` on Wasm).
- Durable Objects (trait-based + Workers RPC), **synchronous** embedded SQLite (`ctx.storage.sql`), **synchronous** `ctx.storage.kv`, atomic **`ctx.storage.transaction_sync`**, alarms, `block_concurrency_while`, and `incarnation`-safe caching.
- `WorkerEntrypoint` Service Bindings RPC **and** `fetch()` handlers, `ctx.props()`, loopback `ctx.exports` (`DurableObjectNamespace::from_exports` / `ServiceFetcher::from_exports` + generated `AppExports`), and `Env::var_json` (`bindings.json(...)`).
- Cloudflare Workflows (`WorkflowEntrypoint` + `WorkflowStep` `do_step` / `do_step_as` / `sleep` / `sleep_until` / `wait_for_event`, `WorkflowEvent`, `WorkflowStepContext`, `WorkflowStepConfig`, and `WorkflowStepEvent`) exported as an `extends WorkflowEntrypoint` class on both `js` and `wasm-gc`.
- Standalone auto-generated `jmorrell/cf_sys` bindings (`packages/cf_sys/`, **zero dependency on `jmorrell/moonflare`** — depends only on `moonbitlang/core/json`) covering **39 Cloudflare & Web interfaces** (Web/Fetch/Streams/WebSocket/Crypto `Headers`, `Request`, `Response`, `WebSocket`, `ReadableStream`, `WritableStream`, `Crypto`, `SubtleCrypto`, `Cache`, `CacheStorage`, plus Cloudflare bindings `Tracing`, `ImagesBinding`, `KVNamespace`, `R2Bucket`, `R2Object`, `R2ObjectBody`, `D1Database`, `D1PreparedStatement`, `Workflow`, `StreamBinding`, `Fetcher`, `Ai`, `Vectorize`, `Queue`, `Hyperdrive`, `RateLimit`, `DispatchNamespace`, `SendEmail`, `Container`, `WorkerLoader`, …), **12 literal-union enums**, **15 typed option structs**, singletons/globals (`@cf_sys.tracing()`, `@cf_sys.cache()`, `@cf_sys.crypto()`, `@cf_sys.caches()`, `@cf_sys.fetch(...)`, `@cf_sys.fetch_request(...)`), Web constructors (`Headers::new`, `Request::new`, `Response::new`, `Response::from_json`, `Response::redirect`), `CfError`, the `EnvLike` trait (raw `JsValue` and `@runtime.Env`), and the `SpanAttrValue` union trait — using direct `externref` + `wasm:js-string` + a single shared Promise→CPS trampoline.
- The pure-MoonBit `TestEnv` mocks in `jmorrell/moonflare/testing` (`packages/moonflare/testing`) (your `moon test` suite runs on both `js` and `wasm-gc` unchanged).

## JS-only features

- **Legacy async `DurableObjectStorage::transaction`** is JS-only (for non-SQLite KV DOs). For SQLite-backed Durable Objects, **`ctx.storage.transaction_sync`** works identically on both **JS** and **WasmGC** with full automatic rollback.

---

## How async works without JSPI or Asyncify

MoonBit provides a **native CPS `async` transform** via two compiler primitives:

```moonbit
async fn[T, E : Error] suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

fn run_async_raw(f : async () -> Unit noraise) -> Unit = "%async.run"
```

- On **`--target js`**, `await_js(promise)` hooks `%async.suspend` directly into `Promise.resolve(p).then(on_ok, on_err)`. There is no `PendingCall` table, no JSON envelope, and no host dispatcher shim — every KV, D1, R2, Durable Object, Queue, and `fetch` call awaits Cloudflare's native V8 Promise directly.
- On **`--target wasm-gc`** and **`--target wasm`**, `host_call` suspends in MoonBit, hands the operation to `runtime-js/wasm-engine.mjs`, and resumes via `mf_resolve(call_id, ok)` when the Cloudflare binding Promise settles. Concurrent requests interleave safely by `call_id` / `task_id` with **no JSPI** and **no Asyncify**.

---

## WasmGC + `wasm:js-string` Builtins on `workerd`

Cloudflare's `workerd` (PR #7685) and production edge runtime natively support WebAssembly JS String Builtins behind the non-experimental compatibility flag `wasm_esm_integration_builtins`, which configures V8 with:

- `builtins: ["js-string"]`
- `importedStringConstants: "wasm:js/string-constants"`

MoonBit's default string-constant namespace is `"_"`, so `moonflare/vite` (and the example `moon.pkg` manifests) explicitly override it to match `workerd`'s ESM Integration standard:

```text
options(
  link: {
    "wasm-gc": {
      "export-memory-name": "memory",
      "use-js-builtin-string": true,
      "imported-string-constants": "wasm:js/string-constants",
    },
  },
)
```

Paired with `compatibilityFlags: ["wasm_esm_integration_builtins"]` in `cloudflare.config.ts`:

- Request metadata, host opcodes, and response metadata cross the JS ↔ WasmGC boundary as **zero-copy `externref` JS strings** (`mf.in_meta_str`, `mf.host_call_str`, `mf.task_done_str`).
- Binary `Bytes` payloads transfer in a single `Uint8Array.set()` bulk copy via WasmGC's isolated linear memory (`memory.grow`, separate from V8's GC heap).
- Binaryen `wasm-opt -Oz` preserves `wasm:js-string` / `wasm:js/string-constants` imports cleanly using V8-safe flags.

---

## Choosing a Target

- **I/O, JSON, KV, D1, streaming, WebSockets, smallest bundle** → `--target js` (`moonflare/vite/js`).
- **CPU-bound compute, WasmGC portability** → `--target wasm-gc` (`moonflare/vite/wasm`).
- **Pure linear-memory Wasm, no JS-string flag** → `--target wasm` (`moonflare/vite/wasm`).
- **A kernel inside a JS/TS worker** → a standalone `.mbt?wasm` compute module.
