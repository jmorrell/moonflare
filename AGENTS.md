# Moonflare — Architecture & MoonBit v1.0-rc2 Agent Guide

Moonflare lets developers write Cloudflare Workers in idiomatic **MoonBit** compiled exclusively to **JavaScript on V8 (`supported_targets = "js"`)**, with a single Vite plugin for Cloudflare's **`cf` CLI + `@cloudflare/vite-plugin` v2**:
- **`moonflare()` (`moonflare/vite`)**: compiles `.mbt` packages with `--target js`, generates typed `AppEnv` / `AppExports` / RPC stubs (`moonflare.generated.mbt`), and emits a thin ESM entrypoint backed by the 317-line `runtime-js/native-js-worker.mjs` adapter.
- **Zero-config `cf_sys` v2 (`packages/cf_sys/`, re-exported via `jmorrell/moonflare/cf`)**: direct V8 JS interop auto-generated from `@cloudflare/workers-types` + `@cloudflare/config` (**98 interfaces / 532 methods & getters, 43 enums with `Unknown(String)`/`Other(String)` fallbacks, 81 data structs, 63 option structs, 2 module singletons**), plus pure-MoonBit `SqlQuery <+` (`sql.mbt`) and ergonomic helpers (`extensions.mbt`). Depends only on `moonbitlang/core/{json,string}` — zero Moonflare dependency.
- **No Wasm Worker targets:** Both `wasm-gc` and linear `wasm` Worker targets were removed. For CPU-heavy Wasm kernels (e.g., `moon-js`, `moonsurf`, codecs), compile a standalone Wasm module imported into a JS Worker or isolate it behind a separate Worker via a Service Binding.

The repository is a **`moon.work` workspace** with members `./packages/cf_sys`, `./packages/moonflare`, `./examples`, and `./benchmarks`.

---

## Toolchain & Shell Environment

Subshells may not source `~/.zshrc`. Always prefix commands with:
```bash
export PATH="$HOME/.moon/bin:/opt/homebrew/bin:$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
```

## Verification Commands

All gates MUST pass with **0 errors and 0 warnings**:

```bash
# 1. Type-check the cf_sys generator
npx tsc --noEmit -p tools/cf-sys-gen/tsconfig.json

# 2. Verify generated cf_sys bindings match disk
npm run check:cf-sys-gen

# 3. Type-check every MoonBit workspace member (--target js, warnings denied)
moon check --deny-warn --target js

# 4. Run all MoonBit unit tests (--target js, warnings denied)
moon test --target js --deny-warn

# 5. Run Vitest suites (Vite plugin, workerd/Miniflare E2E, and Astro Starlight docs build)
npx vitest run
```

### Formatting Rule (CRITICAL)

**NEVER run workspace-wide `moon fmt`!** Format ONLY newly created or modified `.mbt` files individually with:
```bash
moonfmt -w <path/to/file.mbt>
```

---

## `cf_sys` v2 Generator Workflow (`tools/cf-sys-gen/`)

`packages/cf_sys/{types,bindings}.generated.mbt` and `packages/moonflare/cf/cf.generated.mbt` are generated directly from TypeScript declarations (`node_modules/@cloudflare/workers-types/index.d.ts` + selected types from `@cloudflare/config/dist/public.d.mts`) using a minimal allowlist manifest (`tools/cf-sys-gen/manifest.json`):

- `tools/cf-sys-gen/extract.ts` — TypeScript AST extractor producing the in-memory IR (interfaces, methods, getters, callbacks, literal-union enums with `Unknown(String)` / `Other(String)`, option structs, full & partial data structs such as `IncomingRequestCfProperties`).
- `tools/cf-sys-gen/emit-mbt.ts` — emits direct JS `extern "js"` bindings (`bindings.generated.mbt`), structs/enums (`types.generated.mbt`), and `@cf` re-exports (`packages/moonflare/cf/cf.generated.mbt`). No `_raw` suffixes, no generated `ToJson`/`FromJson` on opaque handles/results.
- `tools/cf-sys-gen/generate.ts` — CLI entrypoint:
  ```bash
  npm run gen:cf-sys                                    # regenerate generated .mbt files
  npm run check:cf-sys-gen                              # tsc --noEmit + verify disk matches generator
  node tools/cf-sys-gen/generate.ts --dump-ir           # print extracted IR JSON to stdout
  node tools/cf-sys-gen/generate.ts --dump-ir=/tmp/ir.json # write IR JSON to file for debugging
  ```
- Hand-written ergonomic layers live in:
  - `packages/cf_sys/core.mbt` — `JsValue`, `JsPromise`, unified rich `CfError` (preserving JS `name`, `stack`, `retryable`, `overloaded`, `cause`, `raw` across sync and async FFI), `EnvLike`, `SpanAttrValue`, `SendEmailInput`, `EmailMessageBody`, `CryptoAlgorithm`, `R2HttpMetadataInput`, `R2ConditionalInput`, reject-scope async safety, singletons (`tracing`, `cache`, `crypto`, `caches`, `env`, `exports`, `wait_until`, `with_env*`, `with_exports*`), Web & runtime constructors (`EmailMessage::new`, `RpcStub::new`, `Headers::new`, `Request::new`, `Response::new`).
  - `packages/cf_sys/structured.mbt` & `primitives.mbt` — lossless `StructuredValue` (`from_json`, `to_js_value`, `from_js_value`) and tiny JS primitives (`encode_utf8`, `decode_utf8_lossy`, `parse_json`, `stringify_json`, `parse_int`, `run_async`, `run_js_promise`, `spawn_background`) so `http/` depends only on `cf_sys`.
  - `packages/cf_sys/sql.mbt` — `SqlQuery <+`, `ToSqlValue`, `write_in`, `append`, `write_raw`, `decode_sql_row` (unified SQL `NULL` → `Option[T]`), `sql_value_to_js` (enforcing IEEE-754 safe integer range `±(2^53 - 1)` on `Int64`), and D1 `SqlQuery` / `bind_params` helpers.
  - `packages/cf_sys/extensions.mbt` — `SqlValue` and ergonomic typed helpers for `ReadableStream` (`read_all`, `default_reader`) & `ReadableStreamDefaultReader::read_bytes`, KV, D1, R2 (`get_object`, `get_conditional -> R2GetResult`, `put_stream`, `get_as`, `put_value`, `delete_key`/`delete_keys`), Queue (`send_text`, `send_json`, `send_value`, `send_bytes`, `send_batch_values`), Vectorize (`query_vector`, `upsert_vectors`, `insert_vectors`), AI (`run_json`, `run_as`, `run_bytes`), Cache (`match_url`, `put_url`, `delete_url`), `RateLimit::is_allowed`, `Span::set_attr`, `WorkflowInstance::send_event_value`, `SendEmail::send_email`, etc.

---

## Repository Architecture

```text
moonflare/                        # moon.work workspace root
├── moon.work                     # Workspace members: ./packages/cf_sys, ./packages/moonflare, ./examples, ./benchmarks
├── package.json                  # exports: ./js -> runtime-js/native-js-worker.mjs, ./vite -> vite-plugin/index.mjs
├── packages/
│   ├── cf_sys/                   # Standalone jmorrell/cf_sys (supported_targets = "js"; only core/{json,string})
│   │   ├── moon.mod              # jmorrell/cf_sys module
│   │   ├── core.mbt              # JsValue, CfError, EnvLike, singletons, scoped env/exports, constructors
│   │   ├── structured.mbt        # Lossless StructuredValue (BigInt, Bytes, Date, Map, Set, Array, Object, NaN/Inf)
│   │   ├── primitives.mbt        # UTF-8, JSON, parse_int, CPS async/promise helpers (zero dep on workers)
│   │   ├── sql.mbt               # SqlQuery <+, ToSqlValue, write_in, append, decode_sql_row, safe Int64
│   │   ├── extensions.mbt        # SqlValue + ergonomic KV/D1/R2/Queue/AI/Vectorize/Cache/RateLimit/Email helpers
│   │   ├── types.generated.mbt   # Generated structs, enums, option structs
│   │   └── bindings.generated.mbt# Generated direct JS extern bindings
│   └── moonflare/                # jmorrell/moonflare module (supported_targets = "js")
│       ├── moon.mod
│       ├── cf/                   # Pure auto-re-export of jmorrell/cf_sys as @cf (zero dep on http)
│       ├── http/                 # Depends ONLY on cf_sys: Request (direct IncomingRequestCfProperties), Response, Headers, &ToHeaders, &FetchInput + unified fetch, WebSockets (WebSocket/WebSocketPair/WebSocketMessage/websocket_upgrade_response), Html <+, Url, Method, unified ReadableStream, SSE, Cookies, V8 FormData, Cors, TypedKey
│       ├── workers/              # Everything in cloudflare:workers + runtime: Env, ExecutionContext, on_fetch/scheduled/queue/tail/email, DurableObject + SQLite/SyncKv/transaction_sync/WS Hibernation/DurableObjectConfig::retryable, WorkerEntrypoint, WorkflowEntrypoint + NonRetryableError, PipelineTransformationEntrypoint, unified &@http.FetchInput on DurableObjectStub::fetch & ServiceFetcher::fetch, TCP Sockets, logging, timers, & cf_sys re-exports (tracing, cache, wait_until, env, exports, StructuredValue, SqlQuery, SqlValue)
│       ├── router/               # Optional async HTTP Router (:params, *wildcards, mount, middleware, 404/405, error hooks, OTel tracing)
│       └── testing/              # Pure-MoonBit in-memory TestEnv doubles for `moon test`
├── runtime-js/
│   └── native-js-worker.mjs      # Single 317-line JS adapter registering & invoking handlers via globalThis.__mf_js_sink
├── vite-plugin/
│   ├── index.mjs                 # Single `moonflare()` Vite plugin (`moonflare/vite`)
│   ├── lint.mjs                  # Build-time static lint checks (`lint?: "default" | "warn" | "error" | "off"`)
│   ├── codegen.mjs               # Typed AppEnv, AppExports, <DO>Namespace/<DO>Stub, <Svc>Client codegen
│   ├── config-loader.mjs         # Loads cloudflare.config.ts via @cloudflare/config
│   ├── durable-objects.mjs       # Export validation & RPC signature marshalling
│   ├── mbti.mjs                  # Source/.mbti discovery for handlers and entrypoint classes
│   └── shared.mjs                # moon build invocation, watch tracking, identifier validation
├── tools/cf-sys-gen/             # Zero-config .d.ts -> MoonBit generator
├── examples/                     # Runnable examples + compile-checked `cookbook/`
├── benchmarks/                   # Benchmark workloads, snapshots, and runner
├── tests/                        # Vitest suites (plugin, codegen, workerd E2E, Astro docs verification)
└── website/                      # Astro Starlight docs site (website/src/content/docs/)
```

---

## Native JS Dispatch (`runtime-js/native-js-worker.mjs`)

Instead of an integer event-kind table or host bridge, `moonflare()` emits an ESM module that calls `mf_init()` once with a scoped `globalThis.__mf_js_sink` object. MoonBit registration functions populate buckets on that sink directly with native JS functions:
- Worker handlers: `fetch`, `scheduled`, `queue`, `tail`, `email`
- Durable Object classes (`extends DurableObject`): `doFetch`, `doAlarm`, `doRpc`, `doWsMessage`, `doWsClose`, `doWsError`, plus optional `retryable(...)` from `cloudflare:durable-objects`
- `WorkerEntrypoint` classes (`extends WorkerEntrypoint`): `serviceRpc`, `serviceFetch`
- `WorkflowEntrypoint` classes (`extends WorkflowEntrypoint`): `workflowRun` (plus `NonRetryableError` from `cloudflare:workflows`)
- `PipelineTransformationEntrypoint` classes (`extends PipelineTransformationEntrypoint`): `pipelineTransform`

All HTTP boundaries (`fetch`, `DurableObject::fetch`, `WorkerEntrypoint::fetch`, `@http.fetch`, `ServiceFetcher::fetch`, `DurableObjectStub::fetch`, and generated typed stubs/clients) share the single unified `@http.Request`, `@http.Response`, and `&@http.FetchInput` (`String`, `@http.Url`, `@http.Request`) types. Omitting `http_method`/`headers`/`body` when passing a `Request` preserves its method, headers, streaming body, and WebSocket upgrade headers untouched; passing them overrides cleanly.

---

## MoonBit v1.0-rc2 Syntax & Idioms Cheatsheet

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
- **Error types:** Unified `@cf_sys.CfError` (re-exported as `@cf.CfError` and `@workers.CfError`) across the entire workspace — `HostError` has been removed. Construct with `CfError::from_message("...")`, `CfError::new(...)`, or `CfError::from_js(js_err)`; inspect metadata with `err.message()`, `err.name()`, `err.stack()`, `err.is_retryable()`, `err.is_overloaded()`, `err.cause()`, and `err.raw()`. Inside a `raise Error` function, match `@cf.CfError::_ as err => ...` (or `@cf.CfError::CfError(msg, ..)` / `@workers.CfError::_ as err`); MoonBit v1.0-rc2 `pub using` re-exports types, not suberror constructors without `::`. Inside a `raise CfError` function, `CfError(msg, ..)` or `err => ...` works directly.
- **Error handling (`try?` was REMOVED in v1.0-rc2!):**
  Never write `try? expr`. Write `Some(expr) catch { _ => None }` or `expr catch { err => ... }`.
- **Maps, Options & StringBuilders:**
  - `let m : Map[String, Json] = Map([])` (empty `{}` triggers warning `E0082`; use `Map([])` for empty maps and `Json::empty_object()` for empty JSON objects).
  - Prefer `.unwrap_or(fallback)` over verbose `match opt { Some(v) => v; None => fallback }`.
  - `let buf = StringBuilder()`.
- **`<+` Builders (`@http.Html` and `@cf.SqlQuery`):**
  - Use `$|` multiline strings with `<+` and closure interpolation (`\{q => q.write_in(ids)}`, `\{h => for item in items { h <+ "<li>\{item}</li>" }}`).
  - Never put `\{expr}` inside SQL string quotes (`'%\{x}%'`); bind `LIKE \{"%\{x}%"}` instead.
  - Wrap untrusted HTML `href`/`src` URLs with `@http.Html::safe_url(url)`; opt in to trusted markup explicitly with `@http.Html::raw(...)`. Return auto-escaped responses via `@http.Response::html(doc)` (or `doc.to_response()`); use `@http.Response::html_raw(str)` only for trusted, pre-rendered HTML strings.
- **Headers (`&@http.ToHeaders`):**
  - Pass `@http.Headers`, `@cf.Headers`, `Array[(String, String)]` (`[("x-a", "1")]`), or `Map[String, String]` (`{ "x-a": "1" }`) anywhere `headers? : &@http.ToHeaders` is accepted (including `Response::error` and `Response::not_found`).
- **Entrypoint `::init` & `FromEnv`:**
  - `DurableObject`, `WorkerEntrypoint`, `WorkflowEntrypoint`, and `PipelineTransformationEntrypoint` structs define an inherent `pub [async] fn MyType::init(ctx, env)` accepting `AppEnv`, `@workers.Env`, or any `@workers.FromEnv` type directly (codegen calls `@workers.FromEnv::from_env(env)`). Use `pub impl @workers.<Trait> for MyType` when no optional trait hooks are needed.
- **Strings & StringViews:**
  - `s.trim().to_owned()` (NOT `trim_space()`).
  - `s.split(",")` yields `StringView`; convert with `seg.to_owned()`.
  - Plain multiline strings: bind `#|` lines to a `let` (`let sql =\n  #| SELECT ...`) to avoid warning 0027.
- **JSON (`moonbitlang/core/json`):**
  - Prefer inline `Json` literals where the expected type is `Json`: `{ "key": val, "ok": true, "n": 1.0 }`.
  - Add `"moonbitlang/core/json"` to `moon.pkg` when calling `@json.from_json`.
  - Pattern-match on `Json`: `Null`, `True`, `False`, `Number(n, ..)`, `String(s)`, `Array(arr)`, `Object(map)`.
- **Internal types:** Mark package-private structs/enums as `priv struct` / `priv enum` to avoid `missing_priv` warnings.
- **Bytes:** Use `b""` or `Bytes::make(len, b'\x00')` (NOT deprecated `Bytes::new`).
- **Async & Errors in Workers:**
  - Calling an `async fn` inside another `async fn` does NOT use `await` — just call it directly.
  - Mark `ctx.wait_until` closures `noraise` and catch errors inside them: `ctx.wait_until(async fn() noraise { do_work() catch { _ => () } })`.
  - Omit `async` on synchronous `@router.Router` route handlers (avoids warning `E0067`).
  - Omit `raise Error` on `fetch` when delegating directly to `router.handle(...)` (avoids warning `E0024`, because `Router::handle` is `noraise`).
- **Never guess API signatures:** Always verify against `packages/cf_sys/pkg.generated.mbti` and `packages/moonflare/*/pkg.generated.mbti`.
