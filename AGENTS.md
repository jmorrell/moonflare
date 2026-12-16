# MoonFlare — Architecture & MoonBit v1.0-rc2 Agent Guide

MoonFlare lets developers write Cloudflare Workers in idiomatic **MoonBit** and compile the **exact same Worker** to three backends:
- `--target js` (native ES module, zero-copy JS interop)
- `--target wasm-gc` (tiny WebAssembly GC binary, zero `wasm:js-string` dependency — runs natively on today's `workerd`)
- `--target wasm` (linear-memory WebAssembly binary)

---

## Toolchain & Shell Environment

Subshells may not source `~/.zshrc`. Always prefix commands with:
```bash
export PATH="$HOME/.moon/bin:/opt/homebrew/bin:$PATH"
```

## Verification Commands

- Check all 3 MoonBit targets:
  ```bash
  moon check --target js && moon check --target wasm-gc && moon check --target wasm
  ```
- Test all 3 MoonBit targets:
  ```bash
  moon test --target js && moon test --target wasm-gc && moon test --target wasm
  ```
- Format MoonBit code:
  ```bash
  moon fmt
  ```
- Run JS/TS/Miniflare tests:
  ```bash
  npx vitest run
  ```

---

## Repository Architecture

```text
moonflare/
├── moon.mod                      # Root MoonBit module (jmorrell/moonflare)
├── package.json                  # wrangler, miniflare, esbuild, typescript, vitest
├── src/
│   ├── runtime/                  # Pure target-agnostic CPS async runtime (passes moon test on all 3 targets!)
│   ├── host_ffi/                 # Target-specific JS & Wasm/WasmGC host transport (called by worker mf_init)
│   ├── http/                     # Target-agnostic HTTP types (Method, Headers, Url, Request, Response)
│   ├── router/                   # Async HTTP Router with params, wildcards, middleware
│   └── bindings/                 # Typed CF bindings (KV, D1, R2, Durable Objects, Queues, Cron, fetch)
├── runtime-js/                   # Thin Cloudflare Workers JS shim driving JS, WasmGC, or Wasm builds
│   ├── js-host.mjs               # Zero-copy JS host adapter
│   ├── wasm-host.mjs             # Fast Uint32Array chunked Wasm/WasmGC host adapter
│   ├── cf-dispatch.mjs           # Cloudflare binding executor (KV, D1, R2, DO, Queues, fetch, env, ctx)
│   └── shim.mjs                  # Worker default export + Durable Object class factory
├── cli/                          # SharpFlare-style CLI (moonflare new/build/dev/deploy)
├── examples/
│   ├── hello/                    # Minimal single-file MoonBit worker (compiles to all 3 targets)
│   └── full-showcase/            # Exercises Router, KV, D1, R2, DO, Queues, Cron, outbound fetch
├── benchmarks/
│   ├── workloads/                # Pure-MoonBit workloads (Markdown compiler, SHA-256/primes, JSON transform)
│   ├── moonbit-worker/           # Shared MoonBit benchmark worker (js, wasm-gc, wasm)
│   ├── ts-worker/                # Idiomatic TypeScript baseline benchmark worker
│   └── run-bench.mjs             # Bundle size + local workerd & live Cloudflare Workers bench runner
└── docs/                         # Framework documentation
```

---

## Unified Host Bridge Wire Protocol (`src/runtime/` <-> `runtime-js/`)

All three targets (`js`, `wasm-gc`, `wasm`) share the **exact same exported entrypoints** on any MoonFlare foreign-library package:
- `mf_init() -> Unit`: calls `@host_ffi.install()` and registers handlers (`on_fetch`, `on_scheduled`, `on_queue`, `on_durable_object_fetch`, `on_durable_object_alarm`).
- `mf_dispatch(task_id : Int, kind : Int) -> Unit`: starts an incoming event handler asynchronously.
- `mf_resolve(call_id : Int, ok : Int) -> Unit`: resumes a suspended `host_call` (`ok == 1` success, `ok == 0` error).

### Event Kinds (`kind : Int`)
- `0` — HTTP `fetch(request, env, ctx)`
  - Input `meta` JSON: `{"method":"GET","url":"https://...","headers":[["k","v"]],"cf":{}}`
  - Input `body`: raw request body `Bytes`
  - Output `meta` JSON: `{"status":200,"headers":[["content-type","text/plain"]]}`
  - Output `body`: raw response body `Bytes`
- `1` — Cron `scheduled(event, env, ctx)`
  - Input `meta` JSON: `{"cron":"*/5 * * * *","scheduledTime":1700000000000}`
  - Output `meta` JSON: `{"ok":true}`
- `2` — Queue consumer `queue(batch, env, ctx)`
  - Input `meta` JSON: `{"queue":"my-queue","messages":[{"id":"...","timestamp":1700000000000,"attempts":1,"body":...}]}`
  - Output `meta` JSON: `{"ackAll":false,"retryAll":false,"acks":["id1"],"retries":[{"id":"id2","delaySeconds":10}]}`
- `3` — Durable Object `fetch(request)`
  - Input `meta` JSON: `{"className":"Counter","doId":"...","doName":"...","method":"GET","url":"https://...","headers":[]}`
  - Input `body`: raw request body `Bytes`
  - Output `meta` JSON: `{"status":200,"headers":[]}`
  - Output `body`: raw response body `Bytes`
- `4` — Durable Object `alarm()`
  - Input `meta` JSON: `{"className":"Counter","doId":"...","doName":"..."}`
  - Output `meta` JSON: `{"ok":true}`

### Host Call Opcodes (`op : String` via `host_call(op, meta, body)`)
All calls return `(res_meta_json : String, res_body : Bytes)` or raise `HostError(String)`:
- **Env / Context:**
  - `"env.var"` — `meta: {"name":"KEY"}` -> `res_meta: {"value":"..."}` (or `{"value":null}`)
  - `"ctx.wait_until"` — `meta: {"taskId":...}` or internal fire-and-forget notification
- **Outbound Fetch:**
  - `"fetch"` — `meta: {"url":"...","method":"GET","headers":[["k","v"]]}`, `body: Bytes` -> `res_meta: {"status":200,"headers":[["k","v"]]}`, `res_body: Bytes`
- **KV (`env[binding]`):**
  - `"kv.get"` — `meta: {"binding":"MY_KV","key":"k","type":"text"|"bytes"|"json"}` -> `res_meta: {"found":true,"value":"..."}` (or `res_body` when `"bytes"`)
  - `"kv.put"` — `meta: {"binding":"MY_KV","key":"k","expirationTtl":60,"expiration":null,"metadata":null}`, `body: Bytes` -> `res_meta: {"ok":true}`
  - `"kv.delete"` — `meta: {"binding":"MY_KV","key":"k"}` -> `res_meta: {"ok":true}`
  - `"kv.list"` — `meta: {"binding":"MY_KV","prefix":null,"limit":null,"cursor":null}` -> `res_meta: {"keys":[{"name":"k","expiration":null,"metadata":null}],"list_complete":true,"cursor":null}`
- **D1 (`env[binding]`):**
  - `"d1.exec"` — `meta: {"binding":"DB","sql":"..."}` -> `res_meta: {"count":1,"duration":0.1}`
  - `"d1.all"` — `meta: {"binding":"DB","sql":"...","params":[...]}` -> `res_meta: {"results":[...],"success":true,"meta":{}}`
  - `"d1.first"` — `meta: {"binding":"DB","sql":"...","params":[...],"column":null}` -> `res_meta: {"found":true,"result":{...}}`
  - `"d1.run"` — `meta: {"binding":"DB","sql":"...","params":[...]}` -> `res_meta: {"success":true,"meta":{"changes":1,"last_row_id":1}}`
  - `"d1.batch"` — `meta: {"binding":"DB","statements":[{"sql":"...","params":[...]}]}` -> `res_meta: {"results":[{"results":[...],"success":true,"meta":{}}]}`
- **R2 (`env[binding]`):**
  - `"r2.get"` — `meta: {"binding":"BUCKET","key":"k"}` -> `res_meta: {"found":true,"key":"k","size":12,"etag":"...","httpMetadata":{},"customMetadata":{}}`, `res_body: Bytes`
  - `"r2.put"` — `meta: {"binding":"BUCKET","key":"k","httpMetadata":{},"customMetadata":{}}`, `body: Bytes` -> `res_meta: {"key":"k","size":12,"etag":"..."}`
  - `"r2.delete"` — `meta: {"binding":"BUCKET","keys":["k"]}` -> `res_meta: {"ok":true}`
  - `"r2.head"` — `meta: {"binding":"BUCKET","key":"k"}` -> `res_meta: {"found":true,"key":"k","size":12,"etag":"...","httpMetadata":{},"customMetadata":{}}`
  - `"r2.list"` — `meta: {"binding":"BUCKET","prefix":null,"limit":null,"cursor":null,"delimiter":null}` -> `res_meta: {"objects":[...],"truncated":false,"cursor":null,"delimitedPrefixes":[]}`
- **Durable Objects (Client & Server Storage):**
  - `"do.fetch"` — `meta: {"binding":"COUNTER","name":"room-1","id":null,"method":"GET","url":"https://do/inc","headers":[]}`, `body: Bytes` -> `res_meta: {"status":200,"headers":[]}`, `res_body: Bytes`
  - `"do.storage.get"` — `meta: {"doId":"...","key":"k"}` -> `res_meta: {"found":true,"value":...}`
  - `"do.storage.put"` — `meta: {"doId":"...","key":"k","value":...}` -> `res_meta: {"ok":true}`
  - `"do.storage.delete"` — `meta: {"doId":"...","key":"k"}` -> `res_meta: {"deleted":true}`
  - `"do.storage.list"` — `meta: {"doId":"...","prefix":null,"limit":null}` -> `res_meta: {"entries":[["k",val]]}`
  - `"do.storage.set_alarm"` — `meta: {"doId":"...","scheduledTime":1700000000000}` -> `res_meta: {"ok":true}`
  - `"do.storage.get_alarm"` — `meta: {"doId":"..."}` -> `res_meta: {"alarm":null}`
  - `"do.storage.delete_alarm"` — `meta: {"doId":"..."}` -> `res_meta: {"ok":true}`
- **Queues (Producer):**
  - `"queue.send"` — `meta: {"binding":"MY_QUEUE","body":...,"contentType":"json","delaySeconds":null}` -> `res_meta: {"ok":true}`
  - `"queue.send_batch"` — `meta: {"binding":"MY_QUEUE","messages":[{"body":...,"contentType":"json","delaySeconds":null}]}` -> `res_meta: {"ok":true}`

### Wasm Import Module `"mf"` (Used by `--target wasm-gc` and `--target wasm`)
- `in_meta_len() -> Int`, `in_meta_u32(offset : Int) -> Int`
- `in_body_len() -> Int`, `in_body_u32(offset : Int) -> Int`
- `out_meta_reset(len : Int) -> Unit`, `out_meta_u32(offset : Int, val : Int) -> Unit`
- `out_body_reset(len : Int) -> Unit`, `out_body_u32(offset : Int, val : Int) -> Unit`
- `host_call(call_id : Int) -> Unit` (reads `out_meta` formatted as `"<op>\n<meta_json>"` and `out_body`)
- `task_done(task_id : Int, ok : Int) -> Unit` (reads `out_meta` and `out_body`)

### JS Global Bridge (`globalThis.__mf_host`, Used by `--target js`)
- `globalThis.__mf_in_meta : string`, `globalThis.__mf_in_body : Uint8Array`
- `globalThis.__mf_out_meta : string`, `globalThis.__mf_out_body : Uint8Array`
- `globalThis.__mf_host.hostCall(callId : number, op : string, meta : string, body : Uint8Array)`
- `globalThis.__mf_host.taskDone(taskId : number, ok : number, meta : string, body : Uint8Array)`

---

## MoonBit v1.0.0-rc2 Syntax & Stdlib Cheatsheet

### Module & Package Files
- Root manifest is `moon.mod` (DSL, NOT JSON).
- Each package directory has `moon.pkg` (DSL, NOT `moon.pkg.json`):
  ```moonbit
  import {
    "jmorrell/moonflare/runtime",
    "moonbitlang/core/json",
    "moonbitlang/core/encoding/utf8",
  }
  ```
- Per-file conditional compilation in `moon.pkg`:
  ```moonbit
  options(
    targets: {
      "host_js.mbt": ["js"],
      "host_wasm.mbt": ["wasm", "wasm-gc"],
    },
  )
  ```
- Foreign library package (`moon.pkg`):
  ```moonbit
  pkgtype(kind: "foreign_library")
  options(
    link: { "js": { "format": "esm" } },
  )
  ```
  Export functions with `#export_name("mf_init")` directly above `pub fn`. Do NOT use deprecated `link.js.exports`.

### Language Syntax (v1.0.0-rc2 — Avoid Deprecated Pre-1.0 Syntax!)
- Separate top-level items with `///|`.
- **Derives go BEFORE the declaration with `#derive(...)`**, and use `Debug` instead of `Show`:
  ```moonbit
  ///|
  #derive(Eq, Debug)
  pub(all) struct Header {
    name : String
    value : String
  }
  ```
- **Error types:** `pub(all) suberror HostError { HostError(String) }`.
- **Error handling (`try?` was REMOVED in v1.0-rc2!):**
  Never write `try? expr`. Write:
  ```moonbit
  let parsed = try Some(@json.parse(raw)) catch { _ => None }
  // or:
  let parsed = @json.parse(raw) catch { _ => return None }
  ```
- **Maps & StringBuilders:**
  - `let m : Map[String, Json] = Map([])` (NOT `Map::new()` or `{}`).
  - `let buf = StringBuilder()` (NOT `StringBuilder::new()`).
- **Strings & StringViews:**
  - `s.trim().to_owned()` (NOT `trim_space()` or `StringView::to_string()`).
  - `s.split(",")` yields `StringView`; convert each with `seg.to_owned()`.
  - `s.to_lower()`, `s.to_upper()`, `s.contains(sub)`, `s.has_prefix(pre)`, `s.has_suffix(suf)`, `s.replace_all(old="a", new="b")`.
- **String parsing (`moonbitlang/core/string`):**
  - `@string.parse_int(s)`, `@string.parse_int64(s)`, `@string.parse_double(s)` (all `raise`).
- **JSON (`moonbitlang/core/json`):**
  - `Json::null()`, `Json::boolean(b)`, `Json::number(d)`, `Json::string(s)`, `Json::array(arr)`, `Json::object(map)`.
  - Pattern-match on `Json`: `Null`, `True`, `False`, `Number(n, ..)`, `String(s)`, `Array(arr)`, `Object(map)`.
  - `@json.parse(str)` -> `Json raise @json.ParseError`; `json.stringify()` -> `String`.
  - Do NOT use deprecated `Json::as_string` / `as_object` / etc.
- **UTF-8 (`moonbitlang/core/encoding/utf8`):**
  - `@utf8.encode(s)` -> `Bytes`
  - `@utf8.decode(bytes)` -> `String raise @utf8.Malformed`
- **Internal types:** Mark package-private structs/enums as `priv struct` / `priv enum` to avoid `missing_priv` warnings.
- **Bytes:**
  - Use `b""` for empty `Bytes`, or `Bytes::make(len, b'\x00')` (do NOT use deprecated `Bytes::new(len)`!).
  - `Bytes::from_array(fixed_arr[:])` converts `FixedArray[Byte]` slice to `Bytes`.
  - `b.length()`, `b[i]` (returns `Byte`), `byte.to_int()`, `int.to_byte()`.
- **Async:**
  - `async fn foo() -> T raise E { ... }`
  - In MoonBit v1.0-rc2, calling an `async fn` inside another `async fn` does NOT use an `await` keyword — just call `foo()` directly!
  - Tests for async code: run via `@runtime.run_async_for_test(async fn() noraise { ... })` with `@runtime.set_mock_host(...)` so `moon test --target js && moon test --target wasm-gc && moon test --target wasm` passes cleanly without external JS!
- **Cross-target safety:**
  - Never use `extern "js"` outside files explicitly gated to `["js"]` in `moon.pkg`.
  - Always eliminate compiler warnings (`moon check --target js && moon check --target wasm-gc && moon check --target wasm`).
