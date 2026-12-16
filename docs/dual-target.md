# Dual-Target Compilation: JS, WasmGC & Wasm

MoonFlare compiles the **same MoonBit Worker source** to three backends:

| Target | Command | Output | Bridge |
| --- | --- | --- | --- |
| **JS** | `moonflare build --target js` | Native ES module with zero-copy JS interop | `src/host_ffi/host_js.mbt` (`globalThis.__mf_*`) |
| **WasmGC** | `moonflare build --target wasm-gc` | Compact WebAssembly GC binary | `src/host_ffi/host_wasm.mbt` (import module `"mf"`) |
| **Wasm** | `moonflare build --target wasm` | Linear-memory WebAssembly binary | `src/host_ffi/host_wasm.mbt` (import module `"mf"`) |

There are no target-specific `#if` blocks in user code and no separate async runtimes. The only conditional compilation is in `src/host_ffi/moon.pkg`, which selects `host_js.mbt` for `js` and `host_wasm.mbt` for `wasm` / `wasm-gc`.

---

## How async works without JSPI or Asyncify

MoonBit has a **native CPS `async` transform**. In `src/runtime/async_bridge.mbt`, the runtime uses two compiler primitives:

```moonbit
async fn suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

fn run_async_raw(f : async () -> Unit noraise) -> Unit = "%async.run"
```

Every async Cloudflare binding — `fetch`, KV, D1, R2, Durable Objects, Queues, `ctx.waitUntil`, `env` reads — goes through one function:

```moonbit
pub async fn host_call_raw(
  op : String,
  meta : String,
  body : Bytes,
) -> HostResponse raise HostError
```

When the Worker calls a binding:

1. `host_call_raw` allocates a `call_id`, stores the continuation (`on_ok`, `on_err`, owning `task_id`) in `pending_calls`, and suspends via `%async.suspend`.
2. The target-specific transport serializes `op`, metadata JSON, and body bytes to the JS host.
3. The JS host executes the corresponding Cloudflare binding asynchronously (a real JS `Promise`).
4. When it settles, `runtime-js` calls the exported `mf_resolve(call_id, ok)`.
5. `resolve()` looks up the suspended continuation, installs the result/error, and resumes it. Pending calls are keyed by ID, so overlapping requests and out-of-order completions interleave correctly.

That means:

- **No JSPI** (JavaScript Promise Integration) required.
- **No Asyncify** binary instrumentation required.
- **No event-loop blocking** or busy waiting.
- **Identical semantics** on JS, WasmGC, and Wasm — the runtime core is pure, target-agnostic MoonBit and is tested with `moon test` on all three targets.

The same three exports exist on every compiled Worker:

- `mf_init() -> Unit` — installs the host transport and registers handlers (`on_fetch`, `on_scheduled`, `on_queue`, `on_durable_object_fetch`, `on_durable_object_alarm`).
- `mf_dispatch(task_id, kind) -> Unit` — starts an incoming event. Kinds: `0` HTTP, `1` cron, `2` queue, `3` Durable Object fetch, `4` Durable Object alarm.
- `mf_resolve(call_id, ok) -> Unit` — resumes a suspended host call.

---

## Host transports

### JS target: zero-copy globals

Compiled with `--target js`, the MoonBit module exports `mf_init`, `mf_dispatch`, and `mf_resolve` directly as an ES module. `host_js.mbt` talks to `runtime-js/js-host.mjs` through globals:

```text
globalThis.__mf_in_meta : string
globalThis.__mf_in_body : Uint8Array
globalThis.__mf_host.hostCall(callId, op, meta, body)
globalThis.__mf_host.taskDone(taskId, ok, meta, body)
```

`js-host.mjs` sets `__mf_in_meta` / `__mf_in_body` before calling `mf_dispatch` or `mf_resolve`, and passes the compiled module's strings and `Uint8Array` bodies through without JSON framing or chunking. Event payloads and responses are handed to `shim.mjs`, which converts them to/from Cloudflare `Request` / `Response` objects. This is the lowest-overhead path for I/O-heavy Workers.

### Wasm / WasmGC target: little-endian u32 chunks

Both Wasm backends import a tiny module named `"mf"` instead of using JS string builtins:

```text
in_meta_len() -> Int            in_meta_u32(offset) -> Int
in_body_len() -> Int            in_body_u32(offset) -> Int
out_meta_reset(len) -> Unit     out_meta_u32(offset, val) -> Unit
out_body_reset(len) -> Unit     out_body_u32(offset, val) -> Unit
host_call(call_id) -> Unit      task_done(task_id, ok) -> Unit
```

`host_wasm.mbt` encodes outgoing metadata/body into `"<op>\n<meta_json>"` plus raw bytes, writing 4 bytes at a time as little-endian `u32` values. `runtime-js/wasm-host.mjs` decodes those chunks with `readU32LE` / `writeU32LE` and copies payload buffers before resolving back into the module, so a suspended Worker can safely overlap with other requests. `host_call` reads the next call ID; `task_done` delivers final event metadata and body.

This explicit transport is why MoonFlare Wasm builds run on today's `workerd` without depending on WasmGC JS string imports. The Wasm host also recovers from traps by re-instantiating the module and rejecting in-flight tasks cleanly.

---

## Why `wasm:js-string` matters on `workerd`

V8's WasmGC builtin string imports (`wasm:js-string`) let a WasmGC module call JS string operations directly as builtin imports, enabled via `use-js-builtin-string: true` and V8 `CompileTimeImports`. Toolchains that emit those imports can get faster string interop, but `workerd` does **not** currently enable that flag (see `cloudflare/workerd` Discussion #6811). A WasmGC binary emitted with `wasm:js-string` imports fails to instantiate on today's `workerd`.

MoonFlare sidesteps the blocker:

- MoonBit `--target wasm-gc` and `--target wasm` builds use the custom `"mf"` import module for all host communication, with **zero `wasm:js-string` imports**.
- Strings cross the boundary as UTF-8 bytes through the `in_*_u32` / `out_*_u32` chunk functions.
- The exact same compiled Wasm binary runs natively on `workerd` today, locally in Miniflare and on Cloudflare's edge.

When `workerd` eventually supports `use-js-builtin-string: true`, MoonBit WasmGC builds can adopt builtin string imports for direct JS string operations — smaller glue, fewer copies, and even faster WasmGC string interop — without changing the Worker's application code or async model.

---

## Choosing a target

| Target | Best for | Trade-offs |
| --- | --- | --- |
| **`--target js`** (default) | I/O-bound APIs, JSON/REST Workers, KV/D1/R2/Queues pipelines, largest payload throughput | Runs as JS through V8; CPU-heavy numeric loops compete with JS workloads |
| **`--target wasm-gc`** | CPU-bound edge compute, parsing/rendering, hashing/sieving, compact self-contained binaries | Payloads cross the `"mf"` u32 chunk bridge; GC Wasm binary plus a small JS shim |
| **`--target wasm`** | Same CPU-bound use cases when a linear-memory Wasm module is preferred | Linear-memory Wasm binary; same chunked host transport |

Practical guidance:

- Start with **`--target js`**. It minimizes bridge cost and gives the best throughput for typical Workers that spend most of their time awaiting bindings or parsing JSON.
- Reach for **`--target wasm-gc`** (or **`--target wasm`**) when your Worker spends meaningful CPU time in MoonBit code, or when you want a small self-contained Wasm artifact with predictable compute performance.
- All three targets share the same source, tests, bindings, and async behavior — switching is a build flag, not a rewrite.

`moon.mod` sets `preferred_target = "js"`, so `moonflare` commands default to JS unless you pass `--target`. See the [CLI reference](cli.md) and [Benchmark methodology](benchmarks.md) for bundle-size and workload comparisons.
