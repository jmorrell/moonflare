# Bindings Reference

Complete API reference for MoonFlare's HTTP layer, Router, and Cloudflare bindings. All signatures below match the generated `.mbti` files for `src/http`, `src/router`, `src/bindings`, and `src/runtime`.

MoonBit v1.0-rc2 reminders used throughout these examples:

- Calling an `async fn` from another `async fn` needs **no `await`** — call it directly.
- Optional/named arguments use `name=value` (for example `status=201`, `prefix="user:"`).
- There is no `try?`; use `expr catch { ... }` or a `match` on the result.
- `Map` literals are `Map([("k", v)])`, and JSON values use `@json.Json::...`.

Typical `moon.pkg` imports:

```moonbit
import {
  "jmorrell/moonflare/src/http",
  "jmorrell/moonflare/src/router",
  "jmorrell/moonflare/src/bindings",
  "jmorrell/moonflare/src/runtime",
  "jmorrell/moonflare/src/host_ffi",
  "moonbitlang/core/json",
  "moonbitlang/core/encoding/utf8",
}
```

---

## HTTP

### `on_fetch`

```moonbit
pub fn on_fetch(
  async (Request, @runtime.Env, @runtime.ExecutionContext) -> Response,
) -> Unit
```

Registers the Worker's HTTP handler. Errors raised from the handler (for example `HostError` from a binding) are caught by the runtime and returned to the host as a failure.

```moonbit
///|
@http.on_fetch(async fn(req, _env, _ctx) {
  match req.url.pathname {
    "/" => @http.Response::text("Hello, MoonBit!")
    "/echo" =>
      @http.Response::json(
        @json.Json::object(
          Map([
            ("method", @json.Json::string(req.http_method.to_string())),
            ("body", @json.Json::string(req.text())),
          ]),
        ),
        status=201,
      )
    _ => @http.Response::not_found()
  }
})
```

### `Request`

Fields:

| Field | Type |
| --- | --- |
| `http_method` | `Method` |
| `url` | `Url` |
| `headers` | `Headers` |
| `body` | `Bytes` |
| `params` | `Map[String, String]` (mutable; populated by the Router) |

Methods:

| Method | Signature | Notes |
| --- | --- | --- |
| `Request::from_event` | `(@runtime.EventPayload) -> Request raise HostError` | Builds a Request from the runtime's wire payload |
| `Request::text` | `() -> String` | Decodes the body as UTF-8 (empty string on malformed bytes) |
| `Request::json` | `() -> @json.Json raise HostError` | Parses the body as JSON |
| `Request::bytes` | `() -> Bytes` | Raw request body |
| `Request::header` | `(String) -> String?` | Case-insensitive header lookup |
| `Request::param` | `(String) -> String?` | Route parameter captured by the Router |
| `Request::query` | `(String) -> String?` | Decoded URL query parameter |

```moonbit
let token = req.header("authorization")
let id = req.param("id")
let page = req.url.query_int("page", 1)
let body = req.text()
```

### `Response`

Fields: `status : Int32`, `headers : Headers`, `body : Bytes`.

Constructors and helpers:

| Function | Signature | Defaults |
| --- | --- | --- |
| `Response::new` | `(Bytes, status? : Int32, headers? : Headers) -> Response` | `status=200` |
| `Response::text` | `(String, status? : Int32) -> Response` | `status=200`, `text/plain; charset=utf-8` |
| `Response::html` | `(String, status? : Int32) -> Response` | `status=200`, `text/html; charset=utf-8` |
| `Response::json` | `(@json.Json, status? : Int32) -> Response` | `status=200`, `application/json; charset=utf-8` |
| `Response::json_str` | `(String, status? : Int32) -> Response` | `status=200`, `application/json; charset=utf-8` |
| `Response::bytes` | `(Bytes, status? : Int32, content_type? : String) -> Response` | `status=200`, `application/octet-stream` |
| `Response::redirect` | `(String, status? : Int32) -> Response` | `status=302`, sets `location` |
| `Response::not_found` | `(msg? : String) -> Response` | `msg="Not Found"`, `status=404` |
| `Response::error` | `(String, status? : Int32) -> Response` | `status=500` |
| `Response::with_header` | `(Self, String, String) -> Self` | Returns a copy with the header set |
| `Response::to_event_result` | `(Self) -> @runtime.EventResult` | Wire serialization used by the runtime |

```moonbit
@http.Response::text("created", status=201)
  .with_header("x-request-id", "abc123")

@http.Response::redirect("/login")
@http.Response::error("bad gateway", status=502)
@http.Response::not_found(msg="No such route")
```

### `Headers`

`Headers` is a case-insensitive collection preserving insertion order. Field: `items : Array[(String, String)]`.

| Method | Signature |
| --- | --- |
| `Headers::new` | `() -> Headers` |
| `Headers::get` | `(Self, String) -> String?` (first value) |
| `Headers::get_all` | `(Self, String) -> Array[String]` |
| `Headers::set` | `(Self, String, String) -> Unit` (replaces all existing values) |
| `Headers::append` | `(Self, String, String) -> Unit` |
| `Headers::delete` | `(Self, String) -> Unit` |
| `Headers::has` | `(Self, String) -> Bool` |
| `Headers::entries` | `(Self) -> Array[(String, String)]` |
| `Headers::to_json` | `(Self) -> @json.Json` |
| `Headers::from_json` | `(@json.Json) -> Self` |

### `Url` and `Method`

`Url` fields: `raw`, `scheme`, `host`, `pathname`, `search`, `query : Map[String, String]`.

| Function | Signature |
| --- | --- |
| `Url::parse` | `(String) -> Url` |
| `Url::query_get` | `(Self, String) -> String?` |
| `Url::query_int` | `(Self, String, Int32) -> Int32` (returns default on missing/invalid) |
| `percent_decode` | `(String) -> String` |

`Method` enum: `Get`, `Post`, `Put`, `Patch`, `Delete`, `Head`, `Options`, `Other(String)`.

| Function | Signature |
| --- | --- |
| `Method::parse` | `(String) -> Method` (case-insensitive standard methods) |
| `Method::to_string` | `(Self) -> String` |

---

## Router

`@router.Router` is an async HTTP router with typed handlers, `:param` captures, `*wildcard` tails, middleware, 404/405 handling, and error hooks.

```moonbit
pub struct Router
pub fn Router::new() -> Self
pub fn Router::register(Self) -> Unit          // registers Router::handle as the fetch handler
pub async fn Router::handle(
  Self,
  @http.Request,
  @runtime.Env,
  @runtime.ExecutionContext,
) -> @http.Response noraise
```

### Route registration

All registration methods return `Self`, so they chain:

| Method | Signature |
| --- | --- |
| `Router::route` | `(Self, @http.Method, String, handler) -> Self` |
| `Router::get` | `(Self, String, handler) -> Self` |
| `Router::post` | `(Self, String, handler) -> Self` |
| `Router::put` | `(Self, String, handler) -> Self` |
| `Router::patch` | `(Self, String, handler) -> Self` |
| `Router::delete` | `(Self, String, handler) -> Self` |
| `Router::options` | `(Self, String, handler) -> Self` |
| `Router::all` | `(Self, String, handler) -> Self` (any method) |
| `Router::use_middleware` | `(Self, middleware) -> Self` |
| `Router::not_found` | `(Self, handler) -> Self` |
| `Router::on_error` | `(Self, handler) -> Self` |

Handler type: `async (@http.Request, @runtime.Env, @runtime.ExecutionContext) -> @http.Response`.

Middleware type: `async (@http.Request, @runtime.Env, @runtime.ExecutionContext, next) -> @http.Response`, where `next(req, env, ctx)` runs the rest of the chain.

### Example

```moonbit
let router = @router.Router::new()
  .use_middleware(async fn(req, env, ctx, next) {
    let resp = next(req, env, ctx)
    resp.with_header("x-powered-by", "moonflare")
  })
  .get("/users/:id", async fn(req, _env, _ctx) {
    let id = match req.param("id") {
      Some(v) => v
      None => ""
    }
    @http.Response::json(
      @json.Json::object(Map([("id", @json.Json::string(id))])),
    )
  })
  .get("/files/*path", async fn(req, _env, _ctx) {
    let path = match req.param("path") {
      Some(v) => v
      None => ""
    }
    @http.Response::text("path: " + path)
  })
  .post("/items", async fn(req, _env, _ctx) {
    let body = req.text()
    @http.Response::text("stored", status=201)
  })
  .not_found(async fn(_req, _env, _ctx) {
    @http.Response::text("custom 404", status=404)
  })
  .on_error(async fn(_req, _env, _ctx) {
    @http.Response::text("custom error", status=500)
  })

router.register()
```

Behavior details:

- **Precedence**: static segments beat `:params`, which beat `*wildcards` (scored by specificity).
- **Named cast**: `*path` captures the remaining path as `req.param("path")`; a bare `*` uses the param name `"wildcard"`.
- **405 Method Not Allowed**: if the path matches a route but no route matches the method, the router returns 405 with an `allow` header listing allowed methods.
- **Middleware**: runs outside-in before the handler and can mutate the response or short-circuit by not calling `next`.
- **Errors**: raised errors invoke the `on_error` handler (or a default 500 response). `Router::handle` itself never raises (`noraise`).

---

## Env, Secrets & `ExecutionContext`

`@runtime.Env` reads Cloudflare `env` bindings and secrets: the host executor looks up `env[name]`.

| Function | Signature | Notes |
| --- | --- | --- |
| `Env::new` | `() -> Env` | Usually injected into handlers |
| `Env::var_opt` | `(Self, String) -> String? raise HostError` | `None` when missing |
| `Env::var_required` | `(Self, String) -> String raise HostError` | Raises `HostError` when missing |

`ExecutionContext` exposes `task_id : Int32` and background work:

```moonbit
pub fn ExecutionContext::wait_until(
  Self,
  async () -> Unit noraise,
) -> Unit
```

`wait_until` maps to Cloudflare's `ctx.waitUntil(...)`. Because the closure is `noraise`, catch binding errors inside it.

```moonbit
@http.on_fetch(async fn(_req, env, ctx) {
  let api_key = env.var_required("API_KEY")
  let debug = env.var_opt("DEBUG")

  ctx.wait_until(async fn() noraise {
    let _ = @bindings.kv(env, "CACHE").put("last-seen", "now") catch {
      _ => ()
    }
  })

  @http.Response::text(
    if debug is Some(_) { "debug enabled" } else { "ok" },
  )
})
```

`wrangler.toml` bindings and secrets are configured in the usual Cloudflare way (`[vars]`, `wrangler secret put API_KEY`, `[[kv_namespaces]]`, `[[d1_databases]]`, `[[r2_buckets]]`, etc.).

---

## Workers KV

```moonbit
pub fn kv(env : @runtime.Env, binding : String) -> KvNamespace
pub fn KvNamespace::new(binding : String) -> KvNamespace
```

`KvNamespace` field: `binding : String`.

| Method | Signature |
| --- | --- |
| `KvNamespace::get` | `(Self, String) -> String? raise HostError` |
| `KvNamespace::get_bytes` | `(Self, String) -> Bytes? raise HostError` |
| `KvNamespace::get_json` | `(Self, String) -> @json.Json? raise HostError` |
| `KvNamespace::put` | `(Self, String, String, expiration_ttl? : Int32, expiration? : Int64, metadata? : @json.Json) -> Unit raise HostError` |
| `KvNamespace::put_bytes` | `(Self, String, Bytes, expiration_ttl? : Int32, expiration? : Int64, metadata? : @json.Json) -> Unit raise HostError` |
| `KvNamespace::delete` | `(Self, String) -> Unit raise HostError` |
| `KvNamespace::list` | `(Self, prefix? : String, limit? : Int32, cursor? : String) -> KvListResult raise HostError` |

Result types:

```moonbit
pub(all) struct KvKeyInfo {
  name : String
  expiration : Int64?
  metadata : @json.Json?
}

pub(all) struct KvListResult {
  keys : Array[KvKeyInfo]
  list_complete : Bool
  cursor : String?
}
```

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let ns = @bindings.kv(env, "MY_KV")

  ns.put(
    "user:1",
    "{\"name\":\"Ada\"}",
    expiration_ttl=3600,
    metadata=@json.Json::string("profile"),
  )

  match ns.get("user:1") {
    Some(value) => @http.Response::text(value)
    None => @http.Response::not_found()
  }
})
```

For paginated listings, pass `cursor=result.cursor` when `result.list_complete` is `false`.

```moonbit
let page = ns.list(prefix="user:", limit=50)
let next_cursor = page.cursor
```

---

## D1 SQLite

```moonbit
pub fn d1(env : @runtime.Env, binding : String) -> D1Database
```

`D1Database` field: `binding : String`.

| Method | Signature |
| --- | --- |
| `D1Database::prepare` | `(Self, String) -> D1PreparedStatement` |
| `D1Database::exec` | `(Self, String) -> D1ExecResult raise HostError` |
| `D1Database::batch` | `(Self, Array[D1PreparedStatement]) -> Array[D1Result] raise HostError` |

`D1PreparedStatement` fields: `binding`, `sql`, `params : Array[@json.Json]`.

| Method | Signature |
| --- | --- |
| `D1PreparedStatement::bind` | `(Self, Array[@json.Json]) -> Self` |
| `D1PreparedStatement::bind_one` | `(Self, @json.Json) -> Self` |
| `D1PreparedStatement::all` | `(Self) -> D1Result raise HostError` |
| `D1PreparedStatement::first` | `(Self, column? : String) -> @json.Json? raise HostError` |
| `D1PreparedStatement::run` | `(Self) -> D1Result raise HostError` |

Result types:

```moonbit
pub(all) struct D1Result {
  results : Array[@json.Json]
  success : Bool
  meta : D1Meta
}

pub(all) struct D1Meta {
  changes : Int32
  last_row_id : Int64
  duration : Double
}

pub(all) struct D1ExecResult {
  count : Int32
  duration : Double
}
```

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let db = @bindings.d1(env, "DB")

  let _ = db.exec(
    "CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT)",
  )

  let inserted = db
    .prepare("INSERT INTO users (name) VALUES (?)")
    .bind([@json.Json::string("Ada")])
    .run()

  let rows = db
    .prepare("SELECT id, name FROM users WHERE id > ?")
    .bind_one(@json.Json::number(0.0))
    .all()

  let first_row = db
    .prepare("SELECT name FROM users WHERE id = ?")
    .bind_one(@json.Json::number(1.0))
    .first(column="name")

  let first_value = match first_row {
    Some(v) => v
    None => @json.Json::null()
  }

  let batched = db.batch([
    db.prepare("INSERT INTO users (name) VALUES (?)")
      .bind([@json.Json::string("Grace")]),
    db.prepare("SELECT COUNT(*) AS n FROM users"),
  ])
  let batch_insert = batched[0]

  @http.Response::json(
    @json.Json::object(
      Map([
        ("changes", @json.Json::number(inserted.meta.changes.to_double())),
        ("batchChanges", @json.Json::number(batch_insert.meta.changes.to_double())),
        ("rows", @json.Json::array(rows.results)),
        ("first", first_value),
      ]),
    ),
  )
})
```

`D1PreparedStatement::first` returns `None` when no row matches. `bind` replaces the statement's parameter array; `bind_one` appends one parameter to the existing array.

---

## R2 Object Storage

```moonbit
pub fn r2(env : @runtime.Env, binding : String) -> R2Bucket
```

`R2Bucket` field: `binding : String`.

| Method | Signature |
| --- | --- |
| `R2Bucket::get` | `(Self, String) -> R2Object? raise HostError` |
| `R2Bucket::get_text` | `(Self, String) -> String? raise HostError` |
| `R2Bucket::put` | `(Self, String, Bytes, content_type? : String, custom_metadata? : Map[String, String]) -> R2ObjectHead raise HostError` |
| `R2Bucket::put_text` | `(Self, String, String, content_type? : String, custom_metadata? : Map[String, String]) -> R2ObjectHead raise HostError` |
| `R2Bucket::head` | `(Self, String) -> R2ObjectHead? raise HostError` |
| `R2Bucket::delete` | `(Self, String) -> Unit raise HostError` |
| `R2Bucket::delete_many` | `(Self, Array[String]) -> Unit raise HostError` |
| `R2Bucket::list` | `(Self, prefix? : String, limit? : Int32, cursor? : String, delimiter? : String) -> R2ListResult raise HostError` |

Result types:

```moonbit
pub(all) struct R2ObjectHead {
  key : String
  size : Int32
  etag : String
  http_metadata : Map[String, String]
  custom_metadata : Map[String, String]
}

pub(all) struct R2Object {
  head : R2ObjectHead
  body : Bytes
}

pub(all) struct R2ListResult {
  objects : Array[R2ObjectHead]
  truncated : Bool
  cursor : String?
  delimited_prefixes : Array[String]
}
```

Methods: `R2Object::text(Self) -> String` decodes `body` as UTF-8.

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let bucket = @bindings.r2(env, "BUCKET")

  let custom : Map[String, String] = Map([("author", "moonflare")])
  let head = bucket.put_text(
    "hello.txt",
    "hello from R2",
    content_type="text/plain",
    custom_metadata=custom,
  )

  let listed = bucket.list(prefix="hello", limit=10)

  match bucket.get("hello.txt") {
    Some(obj) => @http.Response::text(obj.text())
    None => @http.Response::not_found()
  }
})
```

---

## Durable Objects

### Client side

```moonbit
pub fn durable_object(
  env : @runtime.Env,
  binding : String,
) -> DurableObjectNamespace
```

`DurableObjectNamespace` methods:

| Method | Signature |
| --- | --- |
| `DurableObjectNamespace::get_by_name` | `(Self, String) -> DurableObjectStub` |
| `DurableObjectNamespace::get_by_id` | `(Self, String) -> DurableObjectStub` |

`DurableObjectStub` fields: `binding : String`, `name : String?`, `id : String?`.

| Method | Signature |
| --- | --- |
| `DurableObjectStub::fetch` | `(Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> FetchResponse raise HostError` |
| `DurableObjectStub::rpc` | `(Self, String, args~ : Array[Json] = []) -> Json raise HostError` |

Defaults for `fetch`: `http_method="GET"`, `headers=[]`, `body=b""`. `rpc` invokes a Workers RPC method on the Durable Object stub directly (for example `stub.rpc("increment", args=[Json::number(1.0)])`) across `js`, `wasm-gc`, and `wasm`.

`FetchResponse` fields: `status : Int32`, `headers : Array[(String, String)]`, `body : Bytes`.

| Method | Signature |
| --- | --- |
| `FetchResponse::text` | `(Self) -> String` |
| `FetchResponse::json` | `(Self) -> @json.Json raise HostError` |
| `FetchResponse::header` | `(Self, String) -> String?` (case-insensitive) |
| `FetchResponse::ok` | `(Self) -> Bool` (2xx) |

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let ns = @bindings.durable_object(env, "COUNTER")
  let stub = ns.get_by_name("room-1")
  let resp = stub.fetch(
    "https://do/inc",
    http_method="POST",
    headers=[("content-type", "application/json")],
    body=@runtime.encode_utf8("{\"by\":1}"),
  )
  @http.Response::text(resp.text(), status=resp.status)
})
```

### Server side (Trait-Based Durable Objects + Workers RPC)

With `moonflare/vite`, define Durable Objects as normal MoonBit structs implementing the compiler-checked `@bindings.DurableObject` trait — either in the worker package or in a separate package re-exported with `pub using @counter { type Counter }`:

```moonbit
pub(open) trait DurableObject {
  async init(DurableObjectContext, @runtime.Env) -> Self raise Error
  async fetch(Self, DurableObjectRequest) -> DurableObjectResponse raise Error = _
  async alarm(Self) -> Unit raise Error = _
}
```

```moonbit
// counter/counter.mbt
pub struct Counter {
  ctx : @bindings.DurableObjectContext
  env : @runtime.Env
  mut in_memory_calls : Int32
}

pub impl @bindings.DurableObject for Counter with init(ctx, env) {
  { ctx, env, in_memory_calls: 0 }
}

pub async fn Counter::increment(self : Counter, amount : Int32) -> Int32 raise Error {
  self.in_memory_calls += 1
  let count = match self.ctx.storage.get("count") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  let next = count + amount
  self.ctx.storage.put("count", Json::number(next.to_double()))
  next
}

pub impl @bindings.DurableObject for Counter with alarm(self) {
  self.ctx.storage.put("count", Json::number(0.0))
}
```

Re-export `Counter` in `worker.mbt` (`pub using @counter { type Counter }`): `moonflare/vite` automatically generates a Cloudflare `extends DurableObject` class with per-instance state caching, `alarm()` / `fetch()` wiring, and real Workers RPC methods (`stub.increment(3)` works from both MoonBit and JS/TS callers across `js`, `wasm-gc`, and `wasm`).

### Low-level callback API

If you wire a custom entrypoint without `moonflare/vite`, you can also register Durable Object callbacks directly by class name:

```moonbit
pub fn on_durable_object_fetch(
  String,
  async (DurableObjectContext, DurableObjectRequest) -> DurableObjectResponse,
) -> Unit

pub fn on_durable_object_alarm(
  String,
  async (DurableObjectContext) -> Unit,
) -> Unit

pub fn on_durable_object_rpc(
  String,
  async (DurableObjectContext, @runtime.Env, String, Array[Json]) -> Json raise Error,
) -> Unit
```

Request/response types:

```moonbit
pub(all) struct DurableObjectRequest {
  http_method : String
  url : String
  headers : Array[(String, String)]
  body : Bytes
}

pub(all) struct DurableObjectResponse {
  status : Int32
  headers : Array[(String, String)]
  body : Bytes
}
```

Context and storage:

```moonbit
pub(all) struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
}

pub(all) struct DurableObjectStorage {
  do_id : String
}
```

| Storage method | Signature |
| --- | --- |
| `DurableObjectStorage::get` | `(Self, String) -> @json.Json? raise HostError` |
| `DurableObjectStorage::put` | `(Self, String, @json.Json) -> Unit raise HostError` |
| `DurableObjectStorage::delete` | `(Self, String) -> Bool raise HostError` |
| `DurableObjectStorage::list` | `(Self, prefix? : String, limit? : Int32) -> Array[(String, @json.Json)] raise HostError` |
| `DurableObjectStorage::set_alarm` | `(Self, Int64) -> Unit raise HostError` (epoch milliseconds) |
| `DurableObjectStorage::get_alarm` | `(Self) -> Int64? raise HostError` |
| `DurableObjectStorage::delete_alarm` | `(Self) -> Unit raise HostError` |
| `SqlStorage::exec` | `(Self, String, params~ : Array[Json] = []) -> SqlStorageResult raise HostError` (`ctx.storage.sql.exec(...)`) |
| `SqlStorage::database_size` | `(Self) -> Int64 raise HostError` (`ctx.storage.sql.database_size()`) |

### Embedded SQLite (`ctx.storage.sql`)

SQLite-backed Durable Objects (`storage: "sqlite"` in `cloudflare.config.ts`) expose `ctx.storage.sql` identically on `js`, `wasm-gc`, and `wasm`. Because `DurableObject::init` is `async`, you can run `CREATE TABLE IF NOT EXISTS` directly in `init` with MoonBit's `#|` multiline strings:

```moonbit
pub struct Notes {
  ctx : @bindings.DurableObjectContext
}

pub impl @bindings.DurableObject for Notes with init(ctx, _env) {
  let schema =
    #| CREATE TABLE IF NOT EXISTS notes (
    #|   id INTEGER PRIMARY KEY AUTOINCREMENT,
    #|   title TEXT NOT NULL,
    #|   body TEXT NOT NULL,
    #|   done INTEGER NOT NULL DEFAULT 0
    #| )
  let _ = ctx.storage.sql.exec(schema)
  { ctx, }
}

pub async fn Notes::create_note(
  self : Notes,
  title : String,
  body : String,
) -> Json raise Error {
  let query =
    #| INSERT INTO notes (title, body)
    #| VALUES (?, ?)
    #| RETURNING id, title, body, done
  let res = self.ctx.storage.sql.exec(
    query,
    params=[Json::string(title), Json::string(body)],
  )
  match res.one() {
    Some(row) => row
    None => Json::null()
  }
}
```

See [examples/cf-do-sqlite](../examples/cf-do-sqlite) for the full SQLite Durable Object example.

```moonbit
///|
@bindings.on_durable_object_fetch("Counter", async fn(ctx, _req) {
  let count : Int32 = match ctx.storage.get("count") {
    Some(@json.Json::Number(n, ..)) => n.to_int()
    _ => 0
  }
  let next = count + 1
  ctx.storage.put("count", @json.Json::number(next.to_double()))
  ctx.storage.set_alarm(1700000000000L)

  {
    status: 200,
    headers: [("content-type", "application/json")],
    body: @runtime.encode_utf8("{\"count\":" + next.to_string() + "}"),
  }
})

///|
@bindings.on_durable_object_alarm("Counter", async fn(ctx) {
  ctx.storage.put("count", @json.Json::number(0.0))
  ctx.storage.delete_alarm()
})
```

Storage calls are bound to the current Durable Object instance; the host rejects cross-instance `doId` access.

---

## Queues

### Producer

```moonbit
pub fn queue(env : @runtime.Env, binding : String) -> QueueProducer
```

`QueueProducer` field: `binding : String`.

| Method | Signature |
| --- | --- |
| `QueueProducer::send` | `(Self, @json.Json, content_type? : String, delay_seconds? : Int32) -> Unit raise HostError` |
| `QueueProducer::send_batch` | `(Self, Array[(@json.Json, String, Int32?)]) -> Unit raise HostError` |

`send` defaults `content_type="json"`. `send_batch` takes `(body, content_type, delay_seconds?)` tuples.

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let producer = @bindings.queue(env, "MY_QUEUE")
  let body = @json.Json::object(
    Map([
      ("event", @json.Json::string("created")),
      ("id", @json.Json::number(42.0)),
    ]),
  )

  producer.send(body)
  producer.send(body, content_type="json", delay_seconds=30)
  producer.send_batch([
    (body, "json", None),
    (@json.Json::string("hello"), "text", Some(5)),
  ])
  @http.Response::text("queued", status=202)
})
```

### Consumer

`on_queue` registers an async handler receiving a `MessageBatch`.

```moonbit
pub fn on_queue(
  async (MessageBatch, @runtime.Env, @runtime.ExecutionContext) -> Unit,
) -> Unit
```

```moonbit
pub(all) struct MessageBatch {
  queue_name : String
  messages : Array[QueueMessage]
  // private ack/retry state
}

pub(all) struct QueueMessage {
  id : String
  timestamp_ms : Int64
  attempts : Int32
  body : @json.Json
}
```

| Method | Signature |
| --- | --- |
| `MessageBatch::ack` | `(Self, String) -> Unit` |
| `MessageBatch::retry` | `(Self, String, delay_seconds? : Int32) -> Unit` |
| `MessageBatch::ack_all` | `(Self) -> Unit` |
| `MessageBatch::retry_all` | `(Self) -> Unit` |

```moonbit
///|
@bindings.on_queue(async fn(batch, _env, _ctx) {
  for msg in batch.messages {
    match msg.body {
      @json.Json::Object(_) => {
        // Process the message, then acknowledge it.
        batch.ack(msg.id)
      }
      _ => batch.retry(msg.id, delay_seconds=10)
    }
  }
})
```

Messages not explicitly acked/retried follow Cloudflare's default retry policy unless you call `ack_all` / `retry_all`.

---

## Cron Triggers

```moonbit
pub fn on_scheduled(
  async (ScheduledEvent, @runtime.Env, @runtime.ExecutionContext) -> Unit,
) -> Unit

pub(all) struct ScheduledEvent {
  cron : String
  scheduled_time_ms : Int64
}
```

```moonbit
///|
@bindings.on_scheduled(async fn(event, env, ctx) {
  let db = @bindings.d1(env, "DB")
  let _ = db
    .prepare("INSERT INTO cron_runs (cron, scheduled_at) VALUES (?, ?)")
    .bind([
      @json.Json::string(event.cron),
      @json.Json::number(event.scheduled_time_ms.to_double()),
    ])
    .run()

  ctx.wait_until(async fn() noraise {
    let _ = @bindings.kv(env, "CACHE").delete("warm") catch {
      _ => ()
    }
  })
})
```

Configure triggers in `wrangler.toml`:

```toml
[triggers]
crons = ["*/5 * * * *"]
```

---

## Outbound `fetch`

```moonbit
pub fn fetch(
  String,
  http_method? : String,
  headers? : Array[(String, String)],
  body? : Bytes,
) -> FetchResponse raise HostError
```

Defaults: `http_method="GET"`, `headers=[]`, `body=b""`. The response is the same `FetchResponse` type used by Durable Object stubs.

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let token = env.var_required("API_KEY")

  let resp = @bindings.fetch(
    "https://api.example.com/items",
    http_method="POST",
    headers=[
      ("content-type", "application/json"),
      ("authorization", "Bearer " + token),
    ],
    body=@runtime.encode_utf8("{\"name\":\"Ada\"}"),
  )

  if resp.ok() {
    let data = resp.json()
    @http.Response::json(data, status=resp.status)
  } else {
    @http.Response::error("upstream failed: " + resp.text(), status=502)
  }
})
```

`FetchResponse::json` raises `@runtime.HostError` on malformed JSON; HTTP-level non-2xx statuses are not errors — check `resp.ok()` or inspect `resp.status`.

---

## Low-level runtime helpers

Useful when testing Workers or writing custom dispatch code:

| API | Signature | Purpose |
| --- | --- | --- |
| `@runtime.host_call` | `async (String, @json.Json, body? : Bytes) -> HostResponse raise HostError` | Invoke a host opcode with JSON metadata and raw body |
| `@runtime.host_call_raw` | `async (String, String, Bytes) -> HostResponse raise HostError` | Same, with pre-serialized metadata |
| `@runtime.set_mock_host` | `((String, String, Bytes) -> Result[HostResponse, String])? -> Unit` | In-process mock for cross-target tests |
| `@runtime.run_async_for_test` | `(async () -> Unit noraise) -> Unit` | Drive async test code on all 3 targets |
| `@runtime.reset_runtime_for_test` | `() -> Unit` | Clear pending calls and mock host |
| `@runtime.pending_call_count` | `() -> Int32` | Assert no leaked suspended calls |
| `@runtime.dispatch` | `(Int32, Int32) -> Unit` | Universal event dispatch entrypoint |
| `@runtime.resolve` | `(Int32, Int32) -> Unit` | Resume a suspended host call |
| `@runtime.HostError` | `HostError(String)` | Error type raised by host operations |
