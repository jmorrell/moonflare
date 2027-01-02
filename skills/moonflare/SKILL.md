---
name: moonflare
description: Write, build, lint, and test Cloudflare Workers in MoonBit with Moonflare (`--target js`, Vite plugin, typed `AppEnv`/`AppExports` codegen, `@workers`/`@http`/`@router`/`@cf`, `SqlQuery <+`, `Html <+`, and Miniflare 5).
---

# Moonflare

Moonflare compiles Cloudflare Workers in **idiomatic MoonBit 1.0 targeting JavaScript on V8 (`--target js`)** directly against native Web and Workers APIs (`Request`, `Response`, `Promise`, `ReadableStream`, `FormData`, `URL`, bindings). There is no Wasm Worker target and no JSON host-shim envelope.

For pure-compute Wasm kernels, compile the kernel separately as a standalone Wasm module imported into your JS Worker or behind a Service Binding.

## Package Map (5 Core Packages)

| Alias | Import path | Purpose |
| --- | --- | --- |
| `@workers` | `jmorrell/moonflare/workers` | `cloudflare:workers`: `Env`, `ExecutionContext`, `fetch`/`scheduled`/`queue`/`tail`/`email` handlers, `DurableObject` (+ SQLite, `SyncKvStorage`, WS hibernation, `DurableObjectConfig::retryable`), `WorkerEntrypoint`, `WorkflowEntrypoint` (+ `NonRetryableError`), `PipelineTransformationEntrypoint`, `connect_tcp` (+ `start_tls`), `tracing`, `cache`, `wait_until`, `exports` |
| `@http` | `jmorrell/moonflare/http` | `Request`, `Response`, `HttpError`, `Headers`, `&ToHeaders`, `&FetchInput`, `fetch(&FetchInput)`, `Html <+`, `Url`, `Method`, `Cors`, `FormData`, `TypedKey`, `ReadableStream`, `WebSocket`/`WebSocketPair` (zero dep on `@workers`) |
| `@router` | `jmorrell/moonflare/router` | Optional HTTP router (`:params`, `*wildcards`, `mount`, `use_middleware`, `use_at`, `head` + auto `HEAD` fallback on `GET`, `HttpError` conversion, `TypedKey` locals, OTel route tracing) |
| `@pg` | `jmorrell/moonflare/pg` | Pure-MoonBit PostgreSQL v3 wire-protocol client (`connect_hyperdrive`, `connect`, `connect_url`, `SCRAM-SHA-256`/`MD5`/`Cleartext`, `SqlQuery <+` `?`→`$1`, `rows_as`/`first_as`, `transaction`, auto OTel DB spans: stable semconv `db.system.name`, `db.query.summary`, `db.collection.name`, `db.operation.name`, `db.query.text`, `db.namespace`, `db.response.status_code`, `error.type`, `server.address`, `server.port`; `SpanKind` omitted until `workerd` exposes it on `Tracing`) |
| `@cf` | `jmorrell/moonflare/cf` | Direct V8 bindings re-exported from `jmorrell/cf_sys`: KV, D1, R2, Queue, AI, Vectorize, Hyperdrive, Workflow, Images, RateLimit, option structs, `SqlQuery`, `CfError`, `StructuredValue` |

Unit tests can also import `jmorrell/moonflare/testing` (`TestEnv`). Add `"moonbitlang/core/json"` to `src/moon.pkg` whenever you call `@json.from_json`.

## Signature Lookup (Do Not Guess APIs)

Read the generated `.mbti` interface files before using an unfamiliar method or option struct:

- `node_modules/moonflare/packages/http/pkg.generated.mbti`
- `node_modules/moonflare/packages/workers/pkg.generated.mbti`
- `node_modules/moonflare/packages/router/pkg.generated.mbti`
- `node_modules/moonflare/packages/pg/pkg.generated.mbti`
- `node_modules/moonflare/packages/cf/pkg.generated.mbti`
- `node_modules/moonflare/packages/cf_sys/pkg.generated.mbti` (or `node_modules/@cf_sys` / repo `packages/cf_sys/pkg.generated.mbti`)

Note: raw `fetch_request` exists only on low-level `cf_sys` — always use `@http.fetch(&FetchInput)` and `stub.fetch(&FetchInput)` in Worker code.

## `cloudflare.config.ts`, `AppEnv`, and `AppExports`

1. Always inspect `src/moonflare.generated.mbt` first — it is auto-generated from `cloudflare.config.ts` and discovered DOs / `WorkerEntrypoint` structs.
2. Prefer typed `AppEnv` accessors (`env.kv()`, `env.db()`, `env.greeting()`, `env.my_do()`) and typed RPC stubs (`stub.method(...)`, `client.method(...)`) over untyped `::from_env(env, "NAME")` or `stub.rpc("...", args=[...])`.
3. Prefer `AppExports::from(ctx)` (wrapping `ctx.exports`) for loopback calls to local Durable Objects and `WorkerEntrypoint` classes (`exports.durableObject`, `exports.worker`).
4. Point `cloudflare.config.ts` `entrypoint` directly at `./src/worker.mbt` for normal Workers. Use a thin `entry.mjs` re-exporting named classes only when static export analysis is required (`ctx.exports`, `WorkflowEntrypoint`, or silencing Vitest's `guessWorkerExports` warning).
5. In `src/moon.pkg`, import every package referenced in `src/moonflare.generated.mbt` (`workers`, `http`, `cf`, plus `core/json` when RPC marshaling uses `@json.from_json`).

## Idiomatic MoonBit 1.0 + Moonflare Patterns

### Parameterized SQL (`SqlQuery <+`)

Shared across D1 (`db.query`, `db.query_as`, `db.first_as`, `db.run_query`), DO `SqlStorage` (`sql.exec_query`, `sql.exec_query_raw`), and PostgreSQL `@pg` (`client.query`, `client.exec`, `client.query_as`, `client.first_as` via `@pg.Client::connect_hyperdrive(env.db())`):

```moonbit
let q = @cf.SqlQuery::new()
let pattern = "%\{term}%" // build wildcards OUTSIDE SQL quotes
q <+
  $|SELECT id, title, excerpt
  $|FROM articles
  $|WHERE status = \{"library"} AND id IN (\{q => q.write_in(ids)})
if author is Some(a) {
  q <+ " AND author = \{a}"
}
q <+ " AND title LIKE \{pattern}"
let rows : Array[Article] = db.query_as(q) // SQL NULL -> Option[T]
```

- Never put `\{expr}` inside SQL single quotes (e.g. `LIKE '%\{term}%'`); that emits a literal string instead of a bound parameter (caught by lint `sql-quote-interpolation`).
- `q.write_in(ids)` safely handles empty arrays.
- `Int64` outside IEEE-754 safe range (`±(2^53 - 1)` = `±9007199254740991L`) raises at runtime; bind large 64-bit IDs as `SqlValue::Text` / `String`.
- `query_as` / `rows_as` / `one_as` automatically decode SQL `NULL` into `Option[T]`.

### Auto-Escaping HTML (`Html <+`)

```moonbit
let doc = @http.Html::new()
doc <+
  $|<!doctype html>
  $|<h1>\{article.title}</h1>
  $|<a href="\{@http.Html::safe_url(article.url)}">Source</a>
  $|<section>\{@http.Html::raw(trusted_html)}</section>
@http.Response::html(doc, headers={ "cache-control": "private, max-age=60" })
```

- HTML escaping does **not** block `javascript:` or `data:` URLs — always wrap dynamic `href` / `src` values with `@http.Html::safe_url(...)` (inline or via a local `let safe = @http.Html::safe_url(url)`).
- Prefer `@http.Response::html(doc)` (safe by default); reserve `@http.Response::html_raw(str)` and `@http.Html::raw(str)` for already-sanitized HTML.

### HTTP, Traits, Shorthands, and JSON Decoding

- **`&ToHeaders`**: pass map literals directly — `headers={ "content-type": "text/plain" }` — or `@http.Headers`, `@cf.Headers`, or `Array[(String, String)]` (supported on every `Response::*` constructor including `Response::error` and `Response::not_found`).
- **`&FetchInput`**: `@http.fetch(url_or_req, http_method?, headers?, body?, cf?, timeout_ms?, redirect?)` and `stub.fetch(url_or_req, http_method?, headers?, body?)` accept `String`, `@http.Url`, or `@http.Request`. `http_method` uses `@http.Method` (`Get`, `Post`, `Put`, `Patch`, `Delete`, `Head`, `Options`, `Other(String)`); `redirect` uses `@http.FetchRedirect` (`Follow`, `Error`, `Manual`).
- **Typed enums & bare enum shorthand**: omit the enum type prefix in labelled option args — `polish=Lossy`, `fit=ScaleDown`, `format=Webp`, `same_site=Lax` (`@http.SameSite`), `redirect=Error` (`@http.FetchRedirect`), `http_method=Post` (`@http.Method`), `retries_backoff=Exponential` (`@workers.RetryBackoff`), `secure_transport=On` (`@workers.SecureTransport`), `return_metadata=All` (`@cf.VectorizeReturnMetadata`).
- **Ergonomic `@cf` inputs & integer fields**: `SubtleCrypto` algorithm params accept `&@cf.CryptoAlgorithm` (`String`, `Json`, `Map[String, V]`, `JsValue`); `Span::{set_attributes,record_exception}`, `BrowserRun::quick_action`, `ArtifactsRepo::read_file`, and `Pipeline::send` accept `&@cf.JsInput`; integral counts/TTLs/dimensions (`limit`, `top_k`, `delay_seconds`, `cache_ttl`, `expiration_ttl`, `width`, `height`, `quality`, `Hyperdrive::port()`) use `Int` (`KVNamespacePutOptions.expiration` uses `Int64`); single-arg `write_data_point(...)`, `MediaTransformer::{transform,output}(...)` are positional.
- **Request & Context helpers**: use `req.query_int("page", 1)` for integer query parameters and `self.ctx.props_as()` inside `WorkerEntrypoint` for typed `ctx.props()` decoding.
- **`TypedKey`**: define middleware locals at module scope with `let user_key : @http.TypedKey[SessionUser] = @http.TypedKey::new("session_user")`.
- **Validated JSON decoding**: use `req.json_as()` and match `@json.JsonDecodeError((path, msg))` when returning `400` errors. Implement `FromJson` on validated newtypes to enforce invariants at decode time:

```moonbit
struct Slug(String)
impl @json.FromJson for Slug with from_json(json, path) {
  let s : String = @json.from_json(json, path~)
  guard s.length() > 0 else {
    raise @json.JsonDecodeError((path, "slug must be non-empty"))
  }
  Slug(s)
}
```

### Router Hoisting & Handler Signatures

Hoist the router to module scope so route patterns are parsed once per isolate (never inside `fetch`):

```moonbit
let app : @router.Router[AppEnv] = @router.Router::new()
  .get("/health", fn(_req, _env : AppEnv, _ctx) { @http.Response::text("ok") })
  .post("/items", async fn(req, env : AppEnv, _ctx) {
    let item : NewItem = req.json_as()
    let _ = env
    @http.Response::json({ "ok": true, "name": item.name })
  })

pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
```

- Omit `async` on synchronous route handlers (`E0067`).
- Omit `raise Error` on `fetch` when delegating directly to `app.handle(...)` (`E0024`).

### Entrypoints & Durable Objects (`FromEnv` + `::init`)

- All four entrypoint classes (`DurableObject`, `WorkerEntrypoint`, `WorkflowEntrypoint`, `PipelineTransformationEntrypoint`) define an inherent constructor `pub [async] fn MyType::init(ctx, env)` accepting `AppEnv`, `@workers.Env`, or any `@workers.FromEnv` type directly — no manual `AppEnv::from(env)` conversion needed. If a struct implements no optional trait hooks, mark it with `pub impl @workers.DurableObject for MyDo` (or `WorkerEntrypoint` / `WorkflowEntrypoint`).
- `DurableObject` `init(ctx, env)` already executes inside `block_concurrency_while` — do not wrap `init` in another `block_concurrency_while`.
- Use synchronous `ctx.storage.kv` + `ctx.storage.sql` inside `ctx.storage.transaction_sync(fn() { ... })` for atomic init and schema migrations.
- Declare idempotent read RPC methods in `configure(cfg)`:
  - Direct method reference: `cfg.retryable(MyDo::get_item)` (or tuple `cfg.retryable((MyDo::a, MyDo::b))`)
  - Methods with optional labelled args: `cfg.retryable((s : MyDo) => s.search_items())`
- Re-export subpackage DO/entrypoint structs in `src/worker.mbt` with `pub using @my_do { type MyDo }`.

### Error Handling

- `async fn` implicitly raises `Error`. `let _ = expr` discards only the success value — raised errors still propagate.
- To catch `CfError` inside a `raise Error` function, match `@cf.CfError::_ as err => ...` (or `@workers.CfError::_ as err => ...`) — MoonBit `pub using` re-exports types, not suberror constructors directly without `::`.
- Raise `@http.HttpError::new(status, message?, headers?)` or `@http.HttpError::from_response(resp)` to return intentional HTTP error responses from handlers, `not_found`, middleware (including `use_at`), or mounted sub-routers — `@router.Router` converts them inside the middleware boundary (so `use_cors` still applies) without calling `on_error`.
- Avoid `.unwrap()` and `panic()` in handlers; they bypass MoonBit `catch` and `@router.on_error` into an unhandled `500`. Use `match`, `.unwrap_or(...)`, or `raise`.
- `ctx.wait_until` closures must be `noraise`; catch errors inside them.

## Build-Time Lints & Source Maps (`moonflare/vite`)

`moonflare()` enables full `.mbt` → `.js` → bundled Worker source maps by default (`sourcemap: true`, passing `--no-strip` on release builds and chaining MoonBit's `.js.map` into the final Worker `.js.map`). Pass `sourcemap: false` or set `build.sourcemap: false` to opt out. `cf` uploads emitted source maps from the Build Output manifest automatically (`upload_source_maps: true` is a Wrangler-only field and is rejected by `cf/config`).

`moonflare()` runs 17 static checks on non-test, non-generated Worker `.mbt` files (set `lint: "default" | "warn" | "error" | "off"`):

| Rule | Default | Fix |
| --- | --- | --- |
| `sql-quote-interpolation` | `error` | Build `let pattern = "%\{term}%"` outside quotes and bind `LIKE \{pattern}`; warns on raw interpolation in `query_sql`/`prepare`/`exec` |
| `unknown-binding` | `error` | Declare in `cloudflare.config.ts` and use `AppEnv` |
| `no-alarm-in-init` | `error` | Schedule/delete alarms from an RPC or `fetch` handler, not DO `::init()` |
| `no-delete-all-in-tx` | `error` | Call `ctx.storage.delete_all()` outside `transaction_sync(...)` |
| `no-ws-accept-in-do` | `error` | Use `ctx.accept_websocket(ws, ...)` instead of `ws.accept()` inside a DO |
| `router-mount-param-prefix` | `error` | Mount sub-routers on static prefixes without `:` params or `*` wildcards |
| `no-unwrap-panic` | `warn` | Replace `.unwrap()` / `panic()` with `.unwrap_or(...)`, `match`, or `raise` |
| `router-in-fetch` | `warn` | Hoist `@router.Router::new()` to module scope |
| `unsafe-html-href` | `warn` | Wrap dynamic `href` / `src` / `action` with `@http.Html::safe_url(...)` |
| `no-wait-until-in-do` | `warn` | Persist DO background work in SQLite/KV and drive it with `set_alarm(...)` |
| `no-side-effects-outside-workflow-step` | `warn` | Wrap side effects / fetches / `println()` / non-determinism in `step.do_step("step-name", async fn(_ctx) { ... })` |
| `no-set-ws-auto-response-in-fetch` | `warn` | Call `ctx.set_websocket_auto_response(...)` in DO `::init()` instead of `fetch()` |
| `do-ws-close-missing-reply` | `warn` | Call `ws.close(code~, reason~)` or `ws.acknowledge_close(...)` in `web_socket_close` |
| `do-block-concurrency-in-hot-path` | `warn` | Keep `block_concurrency_while(...)` out of DO hot paths and external fetch/R2/D1 I/O |
| `do-global-singleton` | `warn` | Shard `.get_by_name(...)` by tenant/user/room/resource ID instead of `"global"`/`"default"`/`"singleton"`/`"main"` |
| `do-alarm-ack-before-work` | `warn` | Run alarm work before calling `delete_alarm()`, or only delete inside an early `return` guard |
| `missing-config-trigger` | `warn` | Add matching `triggers.<handler>(...)` entry to `worker.triggers` in `cloudflare.config.ts` |

Suppress intentional exceptions with `// moonflare-lint-ignore <rule-id> -- reason` (same line or preceding line).

## Verification, Testing & Formatting

Run these checks before finishing edits:

```bash
moon check --deny-warn --target js
moon test --target js --deny-warn
npx vitest run   # runs real workerd via Miniflare 5 + @cloudflare/vitest-plugin
```

Format only files you edited with `moonfmt -w <file>` — **never** run workspace-wide `moon fmt`.
