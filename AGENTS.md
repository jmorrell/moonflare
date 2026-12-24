# MoonFlare — Architecture & MoonBit v1.0-rc2 Agent Guide

MoonFlare lets developers write Cloudflare Workers in idiomatic **MoonBit**, with two dedicated Vite plugins for Cloudflare's **`cf` CLI + `@cloudflare/vite-plugin` v2**:
- **`moonflare/vite/js`** (`--target js`): zero-overhead native V8 interop (direct `Request`/`Response`/`Promise`/`ReadableStream`/`WebSocket`/Cloudflare bindings, zero host shim).
- **`moonflare/vite/wasm`** (`--target wasm-gc` with `wasm_esm_integration_builtins` / `wasm:js-string`, or linear `--target wasm`): compiled Wasm module + isolate-local JS handle table (`runtime-js/ops/handles.mjs`) + tree-shaken host ops (`runtime-js/ops/*.mjs`).

The repo is a **`moon.work` workspace** with two MoonBit modules: standalone **`jmorrell/cf_sys`** (`packages/cf_sys/`, 69 Cloudflare & Web interfaces, 34 enums, 53 option structs, 47 data structs; depends only on `moonbitlang/core/json` — zero MoonFlare dependency) and **`jmorrell/moonflare`** (`packages/moonflare/`, which imports `jmorrell/cf_sys@0.1.0`).

---

## Toolchain & Shell Environment

Subshells may not source `~/.zshrc`. Always prefix commands with:
```bash
export PATH="$HOME/.moon/bin:/opt/homebrew/bin:$HOME/.local/share/mise/shims:$PATH"
```

## Verification Commands

- Check all 3 MoonBit targets (MUST have 0 errors and 0 warnings):
  ```bash
  moon check --target js && moon check --target wasm-gc && moon check --target wasm
  ```
- Test all 3 MoonBit targets:
  ```bash
  moon test --target js && moon test --target wasm-gc && moon test --target wasm
  ```
- Run JS/TS/Miniflare 5 tests:
  ```bash
  npx vitest run
  ```

---

## Repository Architecture

```text
moonflare/                        # moon.work workspace root
├── moon.work                     # Workspace members: ./packages/cf_sys, ./packages/moonflare, ./examples, ./benchmarks
├── package.json                  # exports: ./js, ./wasm, ./shim, ./vite, ./vite/js, ./vite/wasm
├── packages/
│   ├── cf_sys/                   # Standalone jmorrell/cf_sys (depends only on moonbitlang/core/json, 0 MoonFlare dep)
│   │   ├── moon.mod              # jmorrell/cf_sys module
│   │   ├── core.mbt              # CfError, EnvLike, Singleton/global helpers, Web constructors
│   │   └── types.generated.mbt   # 69 interfaces, 34 literal-union enums, 53 typed option structs, 47 data structs
│   └── moonflare/                # jmorrell/moonflare module (imports jmorrell/cf_sys@0.1.0)
│       ├── moon.mod
│       ├── runtime/              # CPS async runtime + JS native dispatch (worker_js.mbt) & WasmGC dispatch (worker_wasm_gc.mbt)
│       ├── internal/             # Package-private transport & JS FFI glue
│       ├── host_ffi/             # WasmGC (wasm:js-string externref) host FFI & trampoline registration
│       ├── http/                 # Request, Response, Headers, Url, Method, Streams, FormData, Cookies, CfProperties
│       ├── router/               # Async HTTP Router with :params, *wildcards, middleware, 404/405, error hooks
│       ├── bindings/             # Typed CF bindings (KV, D1, R2, DO + SQLite + WebSocket Hibernation, Queues, Cron, fetch, Cache, AI, Vectorize, Hyperdrive, Sockets, Service/WorkerEntrypoint, Tail, Email)
│       └── testing/              # Pure MoonBit in-memory test doubles for `moon test`
├── runtime-js/                   # Thin Cloudflare Workers JS adapters
│   ├── native-js-worker.mjs      # Zero-overhead native JS Worker, DO, and WorkerEntrypoint factories
│   ├── wasm-engine.mjs           # Wasm / WasmGC engine (wasm:js-string + bulk memory)
│   ├── shim.mjs                  # Wasm Worker, DO (+ Hibernation), and WorkerEntrypoint factories
│   └── ops/                      # Tree-shaken Wasm host dispatchers + handles.mjs handle table
├── vite-plugin/                  # moonflare/vite/js, moonflare/vite/wasm, .mbti parser, typed Env/RPC codegen
├── examples/                     # cf-vite-starter, cf-do-rpc, cf-do-sqlite, cf-streaming-sse, cf-ws-chat, cf-service-rpc, cf-sys-demo, cf-exports-props
├── benchmarks/                   # 7-runtime (TS, MoonBit JS/WasmGC/Wasm, Rust, SharpFlare NetWasm/WASI) suite
└── docs/ + website/              # Documentation & GitHub Pages static site generator
```

---

## Event Kinds (`packages/moonflare/runtime/worker_common.mbt`)

- `0` — `KIND_FETCH`: HTTP `fetch(request, env, ctx)`
- `1` — `KIND_SCHEDULED`: Cron `scheduled(event, env, ctx)`
- `2` — `KIND_QUEUE`: Queue consumer `queue(batch, env, ctx)`
- `3` — `KIND_DO_FETCH`: Durable Object `fetch(request)`
- `4` — `KIND_DO_ALARM`: Durable Object `alarm()`
- `5` — `KIND_DO_RPC`: Durable Object RPC method call
- `6` — `KIND_DO_WS_MESSAGE`: Durable Object WebSocket Hibernation `webSocketMessage(ws, message)`
- `7` — `KIND_DO_WS_CLOSE`: Durable Object WebSocket Hibernation `webSocketClose(ws, code, reason, wasClean)`
- `8` — `KIND_DO_WS_ERROR`: Durable Object WebSocket Hibernation `webSocketError(ws, error)`
- `9` — `KIND_TAIL`: Tail Worker `tail(events, env, ctx)`
- `10` — `KIND_EMAIL`: Email Routing `email(message, env, ctx)`
- `11` — `KIND_SERVICE_RPC`: `WorkerEntrypoint` Service Binding RPC call
- `12` — `KIND_SERVICE_FETCH`: `WorkerEntrypoint` Service Binding HTTP `fetch(request)`
- `13` — `KIND_WORKFLOW_RUN`: `WorkflowEntrypoint` `run(event, step)`
- `14` — `KIND_WORKFLOW_STEP_CALLBACK`: `WorkflowStep` `do_step` callback invocation
- `15` — `KIND_PIPELINE_TRANSFORM`: `PipelineTransformationEntrypoint` `run(records, metadata)`

---

## MoonBit v1.0-rc2 Syntax & Stdlib Cheatsheet

- Separate top-level items with `///|`.
- **Derives go BEFORE the declaration with `#derive(...)`**, and use `Debug` instead of `Show`:
  ```moonbit
  ///|
  #derive(ToJson, FromJson, Eq, Debug)
  pub(all) struct Note {
    id : Int
    title : String
  }
  ```
- **Generic `ToJson` / `FromJson` (CRITICAL v1.0-rc2 rule!):**
  Trait `impl` methods cannot be invoked via dot syntax (`n.to_json()` fails with E4015!). Always use qualified calls:
  ```moonbit
  let j : Json = ToJson::to_json(val)
  let out : T = @json.from_json(j)
  ```
- **Error types:** `pub(all) suberror HostError { HostError(String) }`.
- **Error handling (`try?` was REMOVED in v1.0-rc2!):**
  Never write `try? expr`. Write `Some(expr) catch { _ => None }` or `expr catch { err => ... }`.
- **Maps, Options & StringBuilders:**
  - `let m : Map[String, Json] = Map([])` (empty `{}` triggers warning `E0082` in v1.0-rc2; use `Map([])` for empty maps and `Json::empty_object()` for empty JSON objects)
  - Prefer `.unwrap_or(fallback)` over verbose `match opt { Some(v) => v; None => fallback }`
  - `let buf = StringBuilder()`
- **Strings & StringViews:**
  - `s.trim().to_owned()` (NOT `trim_space()`).
  - `s.split(",")` yields `StringView`; convert with `seg.to_owned()`.
  - Multiline strings: bind `#|` lines to a `let` (`let sql = \n  #| SELECT ...`) to avoid warning 0027.
- **JSON (`moonbitlang/core/json`):**
  - Prefer inline `Json` literals where the expected type is `Json`: `{ "key": val, "ok": true, "n": 1.0 }`
  - Add `"moonbitlang/core/json"` to `moon.pkg` when calling `@json.from_json` (otherwise unresolved package alias `@json`)
  - Constructors when needed: `Json::null()`, `Json::boolean(b)`, `Json::number(d)`, `Json::string(s)`, `Json::array(arr)`, `Json::object(map)`
  - Pattern-match on `Json`: `Null`, `True`, `False`, `Number(n, ..)`, `String(s)`, `Array(arr)`, `Object(map)`.
- **UTF-8 (`moonbitlang/core/encoding/utf8`):**
  - `@utf8.encode(s)` -> `Bytes`
  - `@utf8.decode(bytes)` -> `String raise @utf8.Malformed`
- **Internal types:** Mark package-private structs/enums as `priv struct` / `priv enum` to avoid `missing_priv` warnings.
- **Bytes:** Use `b""` or `Bytes::make(len, b'\x00')` (NOT deprecated `Bytes::new`).
- **Async & Errors in Workers:**
  - Calling an `async fn` inside another `async fn` does NOT use `await` — just call it directly!
  - Mark `ctx.wait_until` closures `noraise` and catch errors inside them: `ctx.wait_until(async fn() noraise { do_work() catch { _ => () } })`.
  - Omit `async` on synchronous `@router.Router` route handlers (avoids warning `E0067`).
  - Omit `raise Error` on `fetch` when delegating directly to `router.handle(...)` (avoids warning `E0024`, because `Router::handle` is `noraise`).
- **Conditional compilation in `moon.pkg`:**
  ```moonbit
  options(
    targets: {
      "foo_js.mbt": ["js"],
      "foo_wasm_gc.mbt": ["wasm-gc"],
    },
  )
  ```
- **Cross-target safety:** Never use `extern "js"` outside files explicitly gated to `["js"]` in `moon.pkg`. Always keep `moon check` across both targets (`js` and `wasm-gc`) at **0 warnings, 0 errors**.
