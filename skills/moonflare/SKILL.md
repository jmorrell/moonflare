---
name: moonflare
description: Write, build, lint, and test Cloudflare Workers in MoonBit with Moonflare (`--target js`, Vite plugin, typed `AppEnv`/`AppExports` codegen, `@workers`/`@http`/`@router`/`@pg`/`@cf`, `SqlQuery <+`, `Html <+`, and Miniflare 5).
---

# Moonflare

Moonflare compiles Cloudflare Workers in **idiomatic MoonBit 1.0 targeting JavaScript on V8 (`--target js`)** directly against native Web and Workers APIs (`Request`, `Response`, `Promise`, `ReadableStream`, `FormData`, `URL`, bindings).

## Package Map (5 Core Packages)

| Alias | Import path | Purpose |
| --- | --- | --- |
| `@workers` | `jmorrell/moonflare/workers` | `cloudflare:workers`: `Env`, `ExecutionContext`, `fetch`/`scheduled`/`queue`/`tail`/`email` handlers, `DurableObject` (+ SQLite, `SyncKvStorage`, `AlarmQueue`, `AlarmInfo`, WS hibernation, `broadcast_value`, `retry_do_rpc`, `migrate_sql`, `configure(cfg)`), `WorkerEntrypoint`, `WorkflowEntrypoint` (+ `NonRetryableError`), `PipelineTransformationEntrypoint`, `connect_tcp` (+ `start_tls`), `tracing`, `cache`, `wait_until`, `exports`, codecs (`encode_hex`, `decode_hex`, `encode_base64url`, `decode_base64url`, `parse_int64`, `Utf8StreamDecoder`, `SafeInt64`) |
| `@http` | `jmorrell/moonflare/http` | `Request` (`json_or_400`, `bearer_token`, `param_required`, `require_local`, `query_int(min?, max?)`, `query_int64`), `Response` (`clone`, `sse(on_error?=)`), `HttpError` (`json`, `json_value`), `Headers`, `&ToHeaders`, `&FetchInput`, `fetch(&FetchInput)`, `fetch_via`, `cache_match`/`cache_put`, `serve_r2`, `decode_json_bytes`, `SetCookie::clear`, `percent_encode`/`percent_decode`, `Html <+` (`append`, `attr_if`), `SseWriter` (`send_json`, `send_value`), `Url`, `Method`, `Cors`, `FormData`, `TypedKey`, `ReadableStream`, `WebSocket` (`Eq`, `acknowledge_close`)/`WebSocketPair` |
| `@router` | `jmorrell/moonflare/router` | Optional HTTP router (`:params`, `*wildcards`, `mount`, `use_middleware`, `use_at`, `head` + auto `HEAD` fallback on `GET`, `HttpError` conversion, `TypedKey` locals, OTel route tracing) |
| `@pg` | `jmorrell/moonflare/pg` | Pure-MoonBit PostgreSQL v3 wire-protocol client (`with_hyperdrive`, `with_url`, `connect_hyperdrive`, `connect`, `connect_url`, `SCRAM-SHA-256`/`MD5`/`Cleartext`, `SqlQuery <+` `?`→`$1` & empty `write_in([])`→`= ANY('{}')`, `query_as`/`first_as`/`one_as`/`execute`, `Bytea`, `PgError::kind()`, `transaction`, `close noraise`, auto OTel DB spans) |
| `@cf` | `jmorrell/moonflare/cf` | Direct V8 bindings re-exported from `jmorrell/cf_sys`: KV, D1 (+ `D1DatabaseSession` `SqlQuery`), R2 (`R2Range`, `R2Include`, `R2Conditional::from_if_none_match`, `size_i64`), Queue, AI (`run_stream`), Vectorize (`metadata_as`), Hyperdrive, Workflow, Images, RateLimit, WebCrypto (`&BufferSource`, `Crypto::random_bytes`, `Pbkdf2Params`, `AesGcmParams`, `HkdfParams`), `SqlQuery`, `CfError`, `StructuredValue` (typed getters), `SafeInt64`, `Utf8StreamDecoder` |

Unit tests can also import `jmorrell/moonflare/testing` (`TestEnv`, `test_request`, `test_json_request`, `test_email`). Add `"moonbitlang/core/json"` to `src/moon.pkg` whenever you call `@json.from_json`.

## Signature Lookup (Do Not Guess APIs)

Read the generated `.mbti` interface files before using an unfamiliar method or option struct.

**Inside a Worker project (npm install):**
- `node_modules/moonflare/packages/moonflare/http/pkg.generated.mbti`
- `node_modules/moonflare/packages/moonflare/workers/pkg.generated.mbti`
- `node_modules/moonflare/packages/moonflare/router/pkg.generated.mbti`
- `node_modules/moonflare/packages/moonflare/pg/pkg.generated.mbti`
- `node_modules/moonflare/packages/moonflare/cf/pkg.generated.mbti`
- `node_modules/moonflare/packages/cf_sys/pkg.generated.mbti` (or `.mooncakes/jmorrell/cf_sys/pkg.generated.mbti`)

**Inside a local Moonflare checkout / workspace:**
- `packages/moonflare/http/pkg.generated.mbti`
- `packages/moonflare/workers/pkg.generated.mbti`
- `packages/moonflare/router/pkg.generated.mbti`
- `packages/moonflare/pg/pkg.generated.mbti`
- `packages/moonflare/cf/pkg.generated.mbti`
- `packages/cf_sys/pkg.generated.mbti`

Note: raw `fetch_request` exists only on low-level `cf_sys` — always use `@http.fetch(&FetchInput)` and `stub.fetch(&FetchInput)` in Worker code.

## `cloudflare.config.ts`, `AppEnv`, and `AppExports`

1. Always inspect `src/moonflare.generated.mbt` first — it is auto-generated from `cloudflare.config.ts` and discovered DOs / `WorkerEntrypoint` structs.
2. Prefer typed `AppEnv` accessors (`env.kv()`, `env.db()`, `env.greeting()`, `env.my_do()`) and typed RPC stubs (`stub.method(...)`, `client.method(...)`) over untyped `::from_env(env, "NAME")` or `stub.rpc("...", args=[...])`. Static `bindings.text("...")` accessors are infallible (`-> String`), and `bindings.json(...)` emits both `foo()` and `foo_as()`.
3. Prefer `AppExports::from(ctx)` (or `AppExports::from(self.ctx)` inside a DO — `DurableObjectContext` implements `ExportsContext`) for loopback calls to local Durable Objects and `WorkerEntrypoint` classes (`exports.durableObject`, `exports.worker`). `AppExports::ambient()` reads ambient `ctx.exports` when no context argument is in scope.
4. Enable logs and traces in `cloudflare.config.ts`:

```ts
worker: {
  name: "my-worker",
  entrypoint: "./src/worker.mbt",
  compatibilityDate: "2026-04-07",
  observability: {
    enabled: true,
    logs: { enabled: true },
    traces: { enabled: true },
  },
  // ...
}
```

5. Point `cloudflare.config.ts` `entrypoint` directly at `./src/worker.mbt` for normal Workers. Use a thin `entry.mjs` re-exporting named classes only when static export analysis is required (`ctx.exports`, `WorkflowEntrypoint`, or silencing Vitest's `guessWorkerExports` warning).
6. In `src/moon.pkg`, import every package referenced in `src/moonflare.generated.mbt` (`workers`, `http`, `cf`, plus `core/json` when RPC marshaling uses `@json.from_json`).

## Idiomatic MoonBit 1.0 + Moonflare Patterns

### Modern Syntax Reminders

- Use arrow closures `(...) => { ... }` for synchronous raising closures (`transaction_sync(() => { ... })`, `get_or_init_sync(() => { ... })`, `with_env(raw, () => { ... })`) to satisfy MoonBit 1.0 warning `W0027`.
- Use `StringBuilder::new()` instead of deprecated constructors.
- Use `compatibilityDate: "2026-04-07"` in new `cloudflare.config.ts` files.
- Prefer `@pg.Client::with_hyperdrive(env.db(), async (client) => { ... })` / `with_url(url, async (client) => { ... })` so connections always close cleanly on success or error (never `defer { client.close() }`).

### Parameterized SQL (`SqlQuery <+`)

Shared across D1 (`db.query`, `db.query_as`, `db.first_as`, `db.run_query`, and `D1DatabaseSession`), DO `SqlStorage` (`sql.exec_query`, `sql.exec_query_raw`, `sql.query_as`, `sql.first_as`, `sql.scalar_int`, `sql.scalar_int64`, `sql.scalar_text`), and PostgreSQL `@pg` (`client.query`, `client.exec`, `client.execute`, `client.query_as`, `client.first_as`, `client.one_as`):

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
- `q.write_in(ids)` safely handles empty arrays (in `@pg`, `IN (SELECT NULL WHERE 0)` rewrites to `= ANY('{}')` and `NOT IN (...)` to `<> ALL('{}')`).
- `Int64` outside IEEE-754 safe range (`±(2^53 - 1)` = `±9007199254740991L`) raises at runtime; use `@cf.SafeInt64` or bind large 64-bit IDs as `SqlValue::Text` / `String`.
- `query_as` / `rows_as` / `one_as` / `first_as` automatically decode SQL `NULL` into `Option[T]`.

### Auto-Escaping HTML (`Html <+`)

```moonbit
let doc = @http.Html::new()
doc <+
  $|<!doctype html>
  $|<h1>\{article.title}</h1>
  $|<a href="\{@http.Html::safe_url(article.url)}">Source</a>
  $|<input type="checkbox" \{@http.Html::attr_if("checked", article.starred)} />
  $|<section>\{@http.Html::raw(trusted_html)}</section>
@http.Response::html(doc, headers={ "cache-control": "private, max-age=60" })
```

- HTML escaping does **not** block `javascript:` or `data:` URLs — always wrap dynamic `href` / `src` / `action` values with `@http.Html::safe_url(...)`.
- Compose HTML fragments with `doc.append(other)`.
- Prefer `@http.Response::html(doc)` (safe by default); reserve `@http.Response::html_raw(str)` and `@http.Html::raw(str)` for already-sanitized HTML.

### HTTP, Crypto, Codecs, and JSON Decoding

- **`&ToHeaders`**: pass map literals directly — `headers={ "content-type": "text/plain" }` — or `@http.Headers`, `@cf.Headers`, or `Array[(String, String)]` (supported on every `Response::*` constructor including `Response::error` and `Response::not_found`).
- **`&FetchInput`**: `@http.fetch(url_or_req, http_method?, headers?, body?, cf?, timeout_ms?, redirect?)`, `@http.fetch_via(fetcher, url_or_req, ...)`, and `stub.fetch(url_or_req, ...)` accept `String`, `@http.Url`, or `@http.Request`. `FetchRedirect::Error` requires `compatibilityFlags: ["fetch_redirect_error"]`.
- **Edge caching & R2 serving**: `@http.cache_match(cache, input, options?=)` / `cache_put(cache, input, resp)`, `resp.clone()`, `@http.serve_r2(req, bucket, key, cache_control?=, fallback_content_type?=, headers?=)` (handles `Range`, `If-None-Match` → `304`, and R2 metadata).
- **WebCrypto & codecs**: `SubtleCrypto` methods accept `&@cf.BufferSource` (`Bytes`, `BytesView`, `JsValue`) and `&@cf.CryptoAlgorithm` (`String`, `Json`, `Map[String, V]`, `JsValue`). Typed params: `Pbkdf2Params::new(salt~, iterations~, hash~)`, `AesGcmParams::new(iv~, additional_data?=, tag_length?=)`, `HkdfParams::new(hash~, salt~, info~)`. Use `@cf.crypto().random_bytes(n)` and `@workers.{encode_hex, decode_hex, encode_base64url, decode_base64url, parse_int64, Utf8StreamDecoder, SafeInt64}`.
- **Typed enums & bare enum shorthand**: omit the enum type prefix in labelled option args — `polish=Lossy`, `fit=ScaleDown`, `format=Webp`, `same_site=Lax`, `redirect=Error`, `http_method=Post`, `retries_backoff=Exponential`, `secure_transport=On`, `return_metadata=All`.
- **Request & Response helpers**: `req.json_or_400(strip_nulls=true)`, `@http.decode_json_bytes(bytes, strip_nulls?=)`, `req.bearer_token()`, `req.param_required("id")`, `req.require_local(key, status?=)`, `req.query_int("page", 1, min=1, max=100)`, `req.query_int64("cursor", 0L)`, `@http.SetCookie::clear("session")`, `@http.percent_encode(s)`, `SseWriter::{send_json, send_value}`, `Response::sse(producer, on_error?=)`, `raise @http.HttpError::json(400, { "error": "..." })`.
- **Caution with `Option` in `Json` literals**: MoonBit serializes `Some(v)` as a 1-element array `[v]` inside `Json` object literals (`{ "opt": opt }`)! Unwrap explicitly (`match opt { Some(v) => Json::string(v); None => Json::null() }`) or use `#derive(ToJson)` on a struct.
- **`TypedKey`**: define middleware locals at module scope with `let user_key : @http.TypedKey[SessionUser] = @http.TypedKey::new("session_user")`.

### Router Hoisting & Handler Signatures

Hoist the router to module scope so route patterns are parsed once per isolate (never inside `fetch`):

```moonbit
let app : @router.Router[AppEnv] = @router.Router::new()
  .get("/health", (_req, _env : AppEnv, _ctx) => @http.Response::text("ok"))
  .post("/items", async fn(req, env : AppEnv, _ctx) {
    let item : NewItem = req.json_or_400(strip_nulls=true)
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

- All four entrypoint classes (`DurableObject`, `WorkerEntrypoint`, `WorkflowEntrypoint`, `PipelineTransformationEntrypoint`) define an inherent constructor `pub [async] fn MyType::init(ctx, env)` accepting `AppEnv`, `@workers.Env`, or any `@workers.FromEnv` type directly. If a struct implements no optional trait hooks, mark it with `pub impl @workers.DurableObject for MyDo` (or `WorkerEntrypoint` / `WorkflowEntrypoint`).
- `DurableObject` `init(ctx, env)` already executes inside `block_concurrency_while` — do not wrap `init` in another `block_concurrency_while`.
- **DO concurrency pattern**: Reserve/CAS in `transaction_sync(() => { ... })` → external `await` (DO RPC, R2, D1, AI, `fetch`) → re-validate/confirm/outbox in `transaction_sync(() => { ... })`. Never wrap external `await`s in `block_concurrency_while` on hot paths.
- **DO-to-DO RPC**: use `AppExports::from(self.ctx)` (or `AppExports::ambient()`) inside DO methods — no duplicate `env` DO binding needed.
- **Alarms & migrations**: use `ctx.storage.migrate_sql([(1, ddl), ...])`, `ctx.alarm_info()` (`AlarmInfo { retry_count, is_retry }`), `set_alarm_if_earlier(ts)`, `@workers.AlarmQueue::new(ctx)`, `ctx.storage.delete_all()` (outside `transaction_sync`), `SyncKvStorage::{list_as, delete_many}`, and `@workers.retry_do_rpc(() => stub.get())` (retries only `is_retryable() && !is_overloaded()`).
- **WebSockets**: call `ctx.set_websocket_auto_response("ping", "pong")` in `init()`, call `ws.acknowledge_close(code~, reason~)` in `web_socket_close`, use `ctx.broadcast_value(val, tag?=..., exclude?=...)`, and compare sockets with `==` (`WebSocket: Eq`).
- Declare idempotent read RPC methods in `configure(cfg)`:
  - Direct method reference: `cfg.retryable(MyDo::get_item)` (or tuple `cfg.retryable((MyDo::a, MyDo::b))`)
  - Methods with optional labelled args: `cfg.retryable((s : MyDo) => s.search_items())`
- Re-export subpackage DO/entrypoint structs in `src/worker.mbt` with `pub using @my_do { type MyDo }`.

### Error Handling

- `async fn` implicitly raises `Error`. `let _ = expr` discards only the success value — raised errors still propagate.
- To catch `CfError` inside a `raise Error` function, match `@cf.CfError::_ as err => ...` (or `@workers.CfError::_ as err => ...`).
- Raise `@http.HttpError::new(status, message?, headers?)`, `@http.HttpError::json(status, json, headers?)`, or `@http.HttpError::from_response(resp)` to return intentional HTTP error responses from handlers, `not_found`, middleware, or mounted sub-routers.
- Avoid `.unwrap()` and `panic()` in handlers; they bypass MoonBit `catch` and `@router.on_error` into an unhandled `500`. Use `match`, `.unwrap_or(...)`, or `raise`.
- `ctx.wait_until` closures must be `noraise`; catch errors inside them.

## CLI & Build-Time Lints (`moonflare/vite`)

Run standalone commands without starting Vite:

```bash
npx moonflare codegen [--env-package <path>] [--force]
npx moonflare lint [--mode default|warn|error|off]
```

`moonflare(options)` accepts `{ release, minify, sourcemap, lint, denyWarn, codegen: { envPackage } }`. Full `.mbt` → `.js` → Worker source maps are enabled by default (`sourcemap: true`).

`moonflare()` runs **17 static checks** on non-test, non-generated Worker `.mbt` files (set `lint: "default" | "warn" | "error" | "off"`):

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
