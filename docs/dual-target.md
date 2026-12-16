# Dual-Target Compilation: JS, WasmGC & Wasm

MoonFlare compiles the **exact same MoonBit Worker source** to three backends with zero target `#if` blocks in user code:

| Target | Build Command | Output | Transport |
| --- | --- | --- | --- |
| **JS (Native)** | `cf build` (`target: "js"`) | Native ES module (`moonflare/js`) | Direct V8 `Request`/`Response`/`URL`/`Promise` & native Cloudflare bindings — zero host shim |
| **WasmGC** | `MOONFLARE_TARGET=wasm-gc cf build` | Compact WasmGC binary + `wasm-opt -Oz` | **Zero-copy `wasm:js-string` builtins** (`wasm_esm_integration_builtins`) + 1-call bulk linear-memory binary bodies |
| **Wasm** | `MOONFLARE_TARGET=wasm cf build` | Linear-memory Wasm binary + `wasm-opt -Oz` | 1-call bulk `Uint8Array.set()` over reserved pre-heap window `[4096..131072)` (`heap-start-address: 131072`) |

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

- **Default to `--target js`** for I/O-heavy APIs, JSON, KV, D1, and smallest bundle sizes (`4.4 KB` gz minimal, `13.5 KB` gz full 8-workload worker) — matches or beats TypeScript across plaintext, JSON, KV, and echo.
- **Pick `--target wasm-gc`** for CPU-intensive Workers (sieve, parsing, crypto, image/AST transforms) — beats both TypeScript (**1.29×–2.90×**) and Rust `workers-rs` at **1 ms** edge startup and **3.6× smaller** gzip size than Rust.
- **Pick `--target wasm`** if you need pure linear-memory Wasm without `wasm_esm_integration_builtins` (`47.9 KB` gz full).
