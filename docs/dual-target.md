# Dual-Target Compilation: JS, WasmGC & Wasm

MoonFlare compiles the **exact same MoonBit Worker source** to three backends with zero target `#if` blocks in user code. In practice, most Workers should default to **JS** and reach for Wasm only when it earns its keep — this guide frames that decision.

| Target | Plugin | Build Command *(env-selectable `vite.config.ts`)* | Output | Transport |
| --- | --- | --- | --- | --- |
| **JS (Native)** | `moonflare/vite/js` | `cf build` | Native ES module (`moonflare/js`) | Direct V8 `Request`/`Response`/`URL`/`Promise` & native Cloudflare bindings — zero host shim |
| **WasmGC** | `moonflare/vite/wasm` | `MOONFLARE_TARGET=wasm-gc cf build` | Compact WasmGC binary + `wasm-opt -Oz` | **Zero-copy `wasm:js-string` builtins** (`wasm_esm_integration_builtins`) + 1-call bulk linear-memory binary bodies |
| **Wasm** | `moonflare/vite/wasm` | `MOONFLARE_TARGET=wasm cf build` | Linear-memory Wasm binary + `wasm-opt -Oz` | 1-call bulk `Uint8Array.set()` over reserved pre-heap window `[4096..131072)` (`heap-start-address: 131072`) |

---

## JS first, Wasm when it pays

- **Default to `--target js`** (`moonflare/vite/js`) for I/O-heavy APIs, JSON, KV, D1, streaming/SSE, WebSockets, and the smallest overall bundle sizes (`4.38 KB` gz minimal, `13.47 KB` gz full 8-workload worker) — it matches TypeScript within 2–4% on plaintext/JSON and matches or beats TypeScript on KV, compute, markdown, and 1 KB echo, with the fastest builds and zero Wasm toolchain.
- **Pick `--target wasm-gc`** for CPU-intensive Workers (sieve, parsing, crypto, image/AST transforms) — at `51.08 KB` gz full (`3.6× smaller` than Rust's `185.80 KB`), it beats both TypeScript and Rust `workers-rs` on CPU Sieve 100k (`1,511` vs `1,328` / `1,469` RPS locally; `478.6` vs `375.9` / `450.7` RPS live) with **1 ms** Wrangler-reported edge startup vs **3 ms** for Rust.
- **Pick `--target wasm`** if you need pure linear-memory Wasm without `wasm_esm_integration_builtins` — at `48.00 KB` gz full, it is the **smallest Wasm target** (`3.9× smaller` than Rust).
- **Mix them**: import a pure MoonBit compute package as a standalone `.mbt?wasm` module from inside a JS/TS worker (`import { fib } from "./compute/compute.mbt?wasm"`) — Wasm compute where it matters, native JS for everything else. See the [Vite guide](vite.md#standalone-mbtwasm-compute-modules).

---

## What works identically on both

The MoonBit API surface is identical across `js`, `wasm-gc`, and `wasm`, including:

- `fetch`, `scheduled`, `queue`, `tail`, `email` handlers.
- HTTP, Router, Headers, Cookies, FormData, `Request::cf()`.
- Streaming & SSE (`ReadableStream`, `StreamWriter`, `create_stream_pair`, `Response::stream`, `Response::sse`).
- WebSockets (`WebSocketPair`, `WebSocket`, `WebSocketMessage`) and Durable Object Hibernation hooks.
- KV, D1, R2 (byte ranges + `onlyIf.etagMatches`), Queues, Cache, Assets, Workers AI, Vectorize, Hyperdrive, TCP Sockets, Analytics Engine, Rate Limiter, Tail & Email.
- Durable Objects (trait-based + Workers RPC), embedded SQLite (`ctx.storage.sql`), alarms, `block_concurrency_while`, and `incarnation`-safe caching.
- `WorkerEntrypoint` Service Bindings RPC.
- The pure-MoonBit `TestEnv` mocks in `src/testing` (your `moon test` suite runs on all three targets unchanged).

## JS-only features

- **`DurableObjectStorage::transaction`** is fully supported on the **JS** target (backed by Cloudflare's `storage.transaction`). On **Wasm / WasmGC** it raises an explicit `HostError` — use the JS target, or a single atomic SQL statement via `ctx.storage.sql.exec(...)`.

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
