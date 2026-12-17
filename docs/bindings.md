# Bindings Reference

Complete API reference for MoonFlare's HTTP layer, Router, and Cloudflare bindings. All signatures below match the generated `.mbti` files for `src/http`, `src/router`, `src/bindings`, and `src/runtime`.

MoonBit v1.0-rc2 reminders used throughout these examples:

- Calling an `async fn` from another `async fn` needs **no `await`** — call it directly.
- Optional/named arguments use `name=value` (for example `status=201`, `prefix="user:"`).
- There is no `try?`; use `expr catch { ... }` or a `match` on the result.
- `Map` literals are `Map([("k", v)])`, and JSON values use `@json.Json::...`.
- Generic JSON is via trait functions, never dot syntax: `ToJson::to_json(val)` and `(@json.from_json(j) : T)`.
- Multiline strings are written with `#|` lines bound to a `let`.

Typical `moon.pkg` imports:

```moonbit
import {
  "jmorrell/moonflare/src/http",
  "jmorrell/moonflare/src/router",
  "jmorrell/moonflare/src/bindings",
  "jmorrell/moonflare/src/runtime",
  "jmorrell/moonflare/src/host_ffi",
  "jmorrell/moonflare/src/testing",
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
| `Request::new` | `(Method, Url, headers? : Headers, body? : Bytes) -> Request` | Build a Request directly (handy in tests) |
| `Request::from_event` | `(@runtime.EventPayload) -> Request raise HostError` | Builds a Request from the runtime's wire payload |
| `Request::text` | `() -> String raise HostError` | Decodes the body as UTF-8 (empty string on malformed bytes) |
| `Request::json` | `() -> @json.Json raise HostError` | Parses the body as JSON |
| `Request::json_as` | `[T : FromJson] () -> T` | Parses the body straight into a `#derive(FromJson)` struct |
| `Request::bytes` | `() -> Bytes raise HostError` | Raw request body |
| `Request::body_stream` | `() -> ReadableStream? raise HostError` | The request body as a stream (see Streaming) |
| `Request::header` | `(String) -> String?` | Case-insensitive header lookup |
| `Request::param` | `(String) -> String?` | Route parameter captured by the Router |
| `Request::query` | `(String) -> String?` | Decoded URL query parameter |
| `Request::form_data` | `() -> FormData raise HostError` | Parse `multipart/form-data` / `application/x-www-form-urlencoded` |
| `Request::cookie` | `(String) -> String?` | Single cookie by name |
| `Request::cookies` | `() -> Map[String, String]` | All cookies |
| `Request::cf` | `() -> CfProperties` | Cloudflare request metadata (`cf.colo`, `cf.country`, …) |

```moonbit
let token = req.header("authorization")
let id = req.param("id")
let page = req.url.query_int("page", 1)
let body = req.text()
let colo = req.cf().colo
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
| `Response::json_value` | `[T : ToJson] (T, status? : Int32) -> Response` | Serializes a `#derive(ToJson)` struct |
| `Response::bytes` | `(Bytes, status? : Int32, content_type? : String) -> Response` | `status=200`, `application/octet-stream` |
| `Response::redirect` | `(String, status? : Int32) -> Response` | `status=302`, sets `location` |
| `Response::not_found` | `(msg? : String) -> Response` | `msg="Not Found"`, `status=404` |
| `Response::error` | `(String, status? : Int32) -> Response` | `status=500` |
| `Response::stream` | `(ReadableStream, status? : Int32, headers? : Headers, content_type? : String) -> Response` | Streaming body (see Streaming) |
| `Response::sse` | `(async (SseWriter) -> Unit, status? : Int32, headers? : Headers) -> Response raise HostError` | Server-Sent Events (see Streaming) |
| `Response::with_header` | `(Self, String, String) -> Self` | Returns a copy with the header set |
| `Response::with_appended_header` | `(Self, String, String) -> Self` | Appends an additional header value |
| `Response::with_cookie` | `(Self, SetCookie) -> Self` | Sets a `Set-Cookie` header |
| `Response::to_event_result` | `(Self) -> @runtime.EventResult` | Wire serialization used by the runtime |

```moonbit
@http.Response::text("created", status=201)
  .with_header("x-request-id", "abc123")

@http.Response::redirect("/login")
@http.Response::error("bad gateway", status=502)
@http.Response::not_found(msg="No such route")

#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct Greeting { message : String }

@http.Response::json_value({ message: "hi" }, status=200)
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

### `FormData`, `Cookies`, and `CfProperties`

Parse multipart and URL-encoded bodies with `Request::form_data()`:

```moonbit
pub(all) enum FormField {
  Text(String)
  File(name~ : String, content_type~ : String, data~ : Bytes)
}
```

```moonbit
@http.on_fetch(async fn(req, _env, _ctx) {
  let form = req.form_data()
  match form.get("username") {
    Some(@http.FormField::Text(u)) => @http.Response::text("hi, \{u}")
    _ => @http.Response::not_found()
  }
})
```

`FormData::get_all("file")` returns every field with that name (useful for multi-file uploads); `FormData::get_text("field")` returns the text of the first match.

Cookies are read with `Request::cookie(name)` / `Request::cookies()`, or parsed from any header string with `parse_cookies`:

```moonbit
let session = req.cookie("session")
let all : Map[String, String] = @http.parse_cookies(req.header("cookie").unwrap_or(""))
```

Write cookies with `SetCookie` and `Response::with_cookie`:

```moonbit
let cookie = @http.SetCookie::new(
  "session",
  "abc123",
  path="/",
  http_only=true,
  secure=true,
  same_site="lax",
)
@http.Response::text("ok").with_cookie(cookie)
```

`Request::cf()` exposes Cloudflare's `IncomingRequestCfProperties`:

```moonbit
pub(all) struct CfProperties {
  colo : String?
  country : String?
  city : String?
  region : String?
  continent : String?
  timezone : String?
  asn : Int32?
  as_organization : String?
  http_protocol : String?
  tls_version : String?
  raw : @json.Json
}
```

---

## Streaming & SSE

MoonFlare supports streaming response bodies and Server-Sent Events on **all three targets** (`js`, `wasm-gc`, `wasm`) with backpressure and cancellation.

### `ReadableStream`, `StreamWriter`, and `create_stream_pair`

```moonbit
pub async fn create_stream_pair() -> (ReadableStream, StreamWriter) raise HostError

pub async fn ReadableStream::read(Self) -> Bytes? raise HostError      // None at EOF
pub async fn ReadableStream::read_all(Self) -> Bytes raise HostError
pub async fn ReadableStream::cancel(Self) -> Unit raise HostError
pub fn ReadableStream::from_bytes(Bytes) -> Self

pub async fn StreamWriter::write_bytes(Self, Bytes) -> Unit raise HostError
pub async fn StreamWriter::write_text(Self, String) -> Unit raise HostError
pub async fn StreamWriter::close(Self) -> Unit raise HostError
pub async fn StreamWriter::abort(Self, reason? : String) -> Unit raise HostError
```

### `Response::stream`

Attach a `ReadableStream` as the response body. The writer drives the stream from a background task:

```moonbit
@http.on_fetch(async fn(_req, _env, _ctx) {
  let (stream, writer) = @http.create_stream_pair()
  @runtime.spawn_background(async fn() {
    for i in 0..<10 {
      writer.write_text("chunk \{i}\n")
    }
    writer.close()
  })
  @http.Response::stream(stream, content_type="text/plain")
})
```

Reading the request body as a stream:

```moonbit
match req.body_stream() {
  Some(stream) => {
    let all = stream.read_all()
    // process all bytes
  }
  None => ()
}
```

### `Response::sse` (Server-Sent Events)

`Response::sse` sets `Content-Type: text/event-stream`, `Cache-Control: no-cache`, and runs the producer as a detached background task so it keeps emitting after `fetch` returns:

```moonbit
@http.on_fetch(async fn(_req, _env, _ctx) {
  @http.Response::sse(async fn(sse) {
    sse.comment("connected")
    for i in 0..<5 {
      sse.send("tick \{i}", event="tick", id="\{i}", retry=1000)
    }
    sse.close()
  })
})
```

`SseWriter` methods:

| Method | Signature | Notes |
| --- | --- | --- |
| `SseWriter::send` | `(Self, data : String, event? : String, id? : String, retry? : Int32) -> Unit` | One SSE event; multi-line data becomes multiple `data:` fields |
| `SseWriter::comment` | `(Self, text : String) -> Unit` | `: comment` line (keep-alive) |
| `SseWriter::close` | `(Self) -> Unit` | Close the stream |

CR/LF are stripped from `event`/`id` field names to prevent injection, `id` must not contain NUL, and `retry` must be non-negative — violations raise `HostError`.

Cancellation & backpressure: if the producer raises, the writer is aborted with the error reason; when the client disconnects, pending `write_*` calls surface as `HostError`, so `catch { _ => () }` lets you tear down cleanly. See [examples/cf-streaming-sse](../examples/cf-streaming-sse) for the runnable demo.

---

## WebSockets

Cloudflare Workers WebSockets are backed directly by the native `WebSocket` object. Hibernation support (WebSocket Hibernation Durable Objects) is covered in [Durable Objects](#durable-objects) below.

### `WebSocketPair` and upgrade

```moonbit
pub async fn WebSocketPair::new() -> (WebSocket, WebSocket) raise HostError
pub fn websocket_upgrade_response(WebSocket, headers? : @http.Headers) -> @http.Response
```

`WebSocketPair::new()` returns `(client, server)`. Accept the server side and upgrade the response with the client side:

```moonbit
@http.on_fetch(async fn(_req, _env, _ctx) {
  let (client, server) = @bindings.WebSocketPair::new()
  server.accept()
  @http.Response::from_websocket_js(
    @bindings.websocket_upgrade_response(client),
  )
})
```

### `WebSocket`

| Method | Signature |
| --- | --- |
| `WebSocket::accept` | `(Self) -> Unit` |
| `WebSocket::send_text` | `(Self, String) -> Unit` |
| `WebSocket::send_bytes` | `(Self, Bytes) -> Unit` |
| `WebSocket::close` | `(Self, code? : Int32, reason? : String) -> Unit` (default `code=1000`) |
| `WebSocket::serialize_attachment` | `(Self, @json.Json) -> Unit` |
| `WebSocket::deserialize_attachment` | `(Self) -> @json.Json?` |

`WebSocketMessage` (for DO hibernation hooks):

```moonbit
pub(all) enum WebSocketMessage {
  Text(String)
  Binary(Bytes)
}
```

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

`ExecutionContext` exposes `task_id : Int32`, background work, and pass-through:

```moonbit
pub fn ExecutionContext::wait_until(
  Self,
  async () -> Unit noraise,
) -> Unit

pub fn ExecutionContext::pass_through_on_exception(Self) -> Unit
```

`wait_until` maps to Cloudflare's `ctx.waitUntil(...)`. Because the closure is `noraise`, catch binding errors inside it. `pass_through_on_exception` maps to `ctx.passThroughOnException()`, which falls back to origin on unhandled exceptions.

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

With `generateTypes: true`, `moonflare/vite` generates a typed `AppEnv` wrapper so you never touch raw binding strings — see the [Vite guide](vite.md#generated-types) and [Typed AppEnv](#typed-appenv-and-rpc-codegen) below.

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
| `KvNamespace::get_as` | `[T : FromJson] (Self, String) -> T?` |
| `KvNamespace::put` | `(Self, String, String, expiration_ttl? : Int32, expiration? : Int64, metadata? : @json.Json) -> Unit raise HostError` |
| `KvNamespace::put_bytes` | `(Self, String, Bytes, expiration_ttl? : Int32, expiration? : Int64, metadata? : @json.Json) -> Unit raise HostError` |
| `KvNamespace::put_value` | `[T : ToJson] (Self, String, T, expiration_ttl? : Int32, expiration? : Int64, metadata? : @json.Json) -> Unit` |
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

Typed reads/writes with `#derive` structs:

```moonbit
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct Profile { name : String }

ns.put_value("user:1", { name: "Ada" })
let profile : Profile? = ns.get_as("user:1")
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
| `D1PreparedStatement::first_as` | `[T : FromJson] (Self) -> T?` |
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

`D1Result::rows_as[T : FromJson](Self) -> Array[T]` maps every result row into a typed struct.

```moonbit
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct User {
  id : Int
  name : String
}

@http.on_fetch(async fn(_req, env, _ctx) {
  let db = @bindings.d1(env, "DB")

  let _ = db.exec(
    "CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT)",
  )

  let inserted = db
    .prepare("INSERT INTO users (name) VALUES (?)")
    .bind([@json.Json::string("Ada")])
    .run()

  let rows : Array[User] = db
    .prepare("SELECT id, name FROM users WHERE id > ?")
    .bind_one(@json.Json::number(0.0))
    .all()
    .rows_as()

  let first : User? = db
    .prepare("SELECT id, name FROM users WHERE id = ?")
    .bind_one(@json.Json::number(1.0))
    .first_as()

  @http.Response::json_value(rows)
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
| `R2Bucket::get` | `(Self, String, range_offset? : Int32, range_length? : Int32, only_if_etag? : String) -> R2Object? raise HostError` |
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
  precondition_failed : Bool
}

pub(all) struct R2ListResult {
  objects : Array[R2ObjectHead]
  truncated : Bool
  cursor : String?
  delimited_prefixes : Array[String]
}
```

Methods: `R2Object::text(Self) -> String` decodes `body` as UTF-8.

Conditional reads via `only_if_etag` and byte ranges via `range_offset` / `range_length`:

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let bucket = @bindings.r2(env, "BUCKET")

  // Conditional read: only fetch if the etag matches (precondition).
  match bucket.get("asset.bin", only_if_etag="\"abc123\"") {
    Some(obj) =>
      if obj.precondition_failed {
        @http.Response::not_found()
      } else {
        @http.Response::bytes(obj.body)
      }
    None => @http.Response::not_found()
  }

  // Byte range: first 1024 bytes.
  match bucket.get("asset.bin", range_offset=0, range_length=1024) {
    Some(obj) => @http.Response::bytes(obj.body)
    None => @http.Response::not_found()
  }
})
```

When the precondition fails (`onlyIf.etagMatches`), the object is returned with `precondition_failed = true`; when no object matches, `get` returns `None`.

```moonbit
let custom : Map[String, String] = Map([("author", "moonflare")])
let head = bucket.put_text(
  "hello.txt",
  "hello from R2",
  content_type="text/plain",
  custom_metadata=custom,
)

let listed = bucket.list(prefix="hello", limit=10)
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
| `DurableObjectNamespace::get_by_name` | `(Self, String, location_hint? : String) -> DurableObjectStub` |
| `DurableObjectNamespace::get_by_id` | `(Self, String, location_hint? : String) -> DurableObjectStub` |
| `DurableObjectNamespace::new_unique_id` | `(Self, jurisdiction? : String) -> String raise HostError` |

`DurableObjectStub` fields: `binding : String`, `name : String?`, `id : String?`, `location_hint : String?`.

| Method | Signature |
| --- | --- |
| `DurableObjectStub::fetch` | `(Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> FetchResponse raise HostError` |
| `DurableObjectStub::fetch_http` | `(Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> @http.Response raise HostError` |
| `DurableObjectStub::rpc` | `(Self, String, args? : Array[Json]) -> Json raise HostError` |

Defaults for `fetch`/`fetch_http`: `http_method="GET"`, `headers=[]`, `body=b""`. `rpc` invokes a Workers RPC method on the Durable Object stub directly (for example `stub.rpc("increment", args=[Json::number(1.0)])`) across `js`, `wasm-gc`, and `wasm`. `fetch_http` returns a full `@http.Response` (status, headers, body) instead of the flattened `FetchResponse`.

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
  async fn init(DurableObjectContext, @runtime.Env) -> Self
  async fn fetch(Self, DurableObjectRequest) -> DurableObjectResponse = _
  async fn alarm(Self) -> Unit = _
  async fn web_socket_message(Self, WebSocket, WebSocketMessage) -> Unit = _
  async fn web_socket_close(Self, WebSocket, Int32, String, Bool) -> Unit = _
  async fn web_socket_error(Self, WebSocket, String) -> Unit = _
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

### Single-flight work & incarnation-safe caching

`DurableObjectContext` carries the current `incarnation : Int32`; `moonflare/vite` keys the generated instance cache by `(do_id, incarnation)` so a recreated instance re-runs `init()`.

`block_concurrency_while` (Cloudflare's `state.blockConcurrencyWhile`) runs a closure with a single-flight gate — concurrent events wait until the closure completes, and the gate is released even if the closure raises:

```moonbit
pub async fn[T] DurableObjectContext::block_concurrency_while(
  Self,
  async () -> T,
) -> T
```

```moonbit
pub async fn Counter::increment(self : Counter, amount : Int32) -> Int32 raise Error {
  self.ctx.block_concurrency_while(async fn() {
    let count = match self.ctx.storage.get("count") {
      Some(Number(n, ..)) => n.to_int()
      _ => 0
    }
    let next = count + amount
    self.ctx.storage.put("count", Json::number(next.to_double()))
    next
  })
}
```

### Context and storage

```moonbit
pub(all) struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
  incarnation : Int32
}

pub(all) struct DurableObjectStorage {
  do_id : String
  sql : SqlStorage
}
```

| Storage method | Signature |
| --- | --- |
| `DurableObjectStorage::get` | `(Self, String) -> @json.Json? raise HostError` |
| `DurableObjectStorage::get_as` | `[T : FromJson] (Self, String) -> T?` |
| `DurableObjectStorage::put` | `(Self, String, @json.Json) -> Unit raise HostError` |
| `DurableObjectStorage::put_value` | `[T : ToJson] (Self, String, T) -> Unit` |
| `DurableObjectStorage::delete` | `(Self, String) -> Bool raise HostError` |
| `DurableObjectStorage::list` | `(Self, prefix? : String, limit? : Int32) -> Array[(String, @json.Json)] raise HostError` |
| `DurableObjectStorage::set_alarm` | `(Self, Int64) -> Unit raise HostError` (epoch milliseconds) |
| `DurableObjectStorage::get_alarm` | `(Self) -> Int64? raise HostError` |
| `DurableObjectStorage::delete_alarm` | `(Self) -> Unit raise HostError` |
| `DurableObjectStorage::transaction` | `[T] (Self, async (DurableObjectStorage) -> T) -> T` |
| `SqlStorage::exec` | `(Self, String, params? : Array[Json]) -> SqlStorageResult raise HostError` (`ctx.storage.sql.exec(...)`) |
| `SqlStorage::database_size` | `(Self) -> Int64 raise HostError` (`ctx.storage.sql.databaseSize()`) |

### Transactions

`DurableObjectStorage::transaction` runs a closure against a transaction-scoped storage view that commits atomically on completion:

```moonbit
pub async fn[T] DurableObjectStorage::transaction(
  Self,
  async (DurableObjectStorage) -> T,
) -> T
```

```moonbit
let next = self.ctx.storage.transaction(async fn(txn) {
  let count = match txn.get("count") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  let next = count + 1
  txn.put("count", Json::number(next.to_double()))
  next
})
```

> **Target note:** `transaction` is fully supported on the **JS** target (backed by Cloudflare's `storage.transaction`). On **Wasm / WasmGC** it raises an explicit `HostError` — use the JS target, or a single atomic statement via `ctx.storage.sql.exec(...)` instead.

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
```

`SqlStorageResult` helpers:

```moonbit
pub(all) struct SqlStorageResult {
  rows : Array[@json.Json]
  column_names : Array[String]
  rows_read : Int32
  rows_written : Int32
}
pub fn SqlStorageResult::one(Self) -> @json.Json?
pub fn[T : @json.FromJson] SqlStorageResult::one_as(Self) -> T?
pub fn[T : @json.FromJson] SqlStorageResult::rows_as(Self) -> Array[T]
pub fn SqlStorageResult::to_array(Self) -> Array[@json.Json]
```

Typed row mapping with `#derive`:

```moonbit
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct Note {
  id : Int
  title : String
  body : String
  done : Bool
}

pub async fn Notes::create_note(
  self : Notes,
  title : String,
  body : String,
) -> Note raise Error {
  let query =
    #| INSERT INTO notes (title, body)
    #| VALUES (?, ?)
    #| RETURNING id, title, body, done
  let res = self.ctx.storage.sql.exec(
    query,
    params=[Json::string(title), Json::string(body)],
  )
  match res.one_as() {
    Some(note) => note
    None => fail("insert returned no row")
  }
}
```

See [examples/cf-do-sqlite](../examples/cf-do-sqlite) for the full SQLite Durable Object example.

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

`DurableObjectResponse` helpers: `new(Bytes, status?, headers?)`, `from_http(@http.Response)`, `websocket_upgrade(WebSocket, headers?)`, and `websocket(Self) -> WebSocket?`.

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

## WebSockets & Durable Object Hibernation

WebSocket Hibernation lets a Durable Object keep thousands of connections alive with zero CPU while idle. `moonflare/vite` wires the hibernation lifecycle hooks from the `@bindings.DurableObject` trait automatically.

### Upgrade & accept

Return `DurableObjectResponse::websocket_upgrade(client, headers?)` from `DurableObject::fetch` to upgrade a request into a WebSocket:

```moonbit
pub impl @bindings.DurableObject for ChatRoom with fetch(self, req) {
  let (client, server) = @bindings.WebSocketPair::new()
  // Tag the server-side socket for later lookup.
  self.ctx.accept_websocket(server, tags=["room"])
  @bindings.DurableObjectResponse::websocket_upgrade(client)
}
```

### Hibernation hooks

Implement the `web_socket_message`, `web_socket_close`, and `web_socket_error` trait methods to react to events without an in-memory instance:

```moonbit
pub impl @bindings.DurableObject for ChatRoom with web_socket_message(self, ws, msg) {
  match msg {
    @bindings.WebSocketMessage::Text(text) =>
      for peer in self.ctx.get_websockets(tag="room") {
        peer.send_text(text)
      }
    @bindings.WebSocketMessage::Binary(bytes) => ws.send_bytes(bytes)
  }
}

pub impl @bindings.DurableObject for ChatRoom with web_socket_close(self, _ws, code, reason, was_clean) {
  let _ = (code, reason, was_clean)
}

pub impl @bindings.DurableObject for ChatRoom with web_socket_error(self, _ws, err) {
  let _ = err
}
```

### Context helpers

| Method | Signature |
| --- | --- |
| `DurableObjectContext::accept_websocket` | `(Self, WebSocket, tags? : Array[String]) -> Unit` |
| `DurableObjectContext::get_websockets` | `(Self, tag? : String) -> Array[WebSocket]` |
| `DurableObjectContext::get_tags` | `(Self, WebSocket) -> Array[String]` |
| `DurableObjectContext::set_websocket_auto_response` | `(Self, request : String, response : String) -> Unit` |

`set_websocket_auto_response` configures `state.setWebSocketAutoResponse()` so the runtime answers pings/heartbeats automatically. You can also attach JSON state to a socket with `WebSocket::serialize_attachment` / `deserialize_attachment` (Cloudflare's `serializeAttachment` / `deserializeAttachment`).

See [examples/cf-ws-chat](../examples/cf-ws-chat) for the full hibernation chat room.

---

## Workers RPC & `WorkerEntrypoint`

In addition to Durable Object RPC, MoonFlare supports **Service Bindings RPC** via the `@bindings.WorkerEntrypoint` trait. Public methods on a `WorkerEntrypoint` struct become typed RPC methods callable from another Worker.

### Server side

```moonbit
pub(open) trait WorkerEntrypoint {
  fn init(@runtime.ExecutionContext, @runtime.Env) -> Self
}
```

```moonbit
// api/api.mbt
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct Order { id : Int, total : Double }

pub struct Api {
  env : @runtime.Env
}

pub impl @bindings.WorkerEntrypoint for Api with init(_ctx, env) {
  { env, }
}

pub async fn Api::place_order(self : Api, amount : Double) -> Order raise Error {
  { id: 7, total: amount * 1.2 }
}
```

Export it from the worker package and declare the binding in `cloudflare.config.ts`:

```moonbit
// worker.mbt
pub using @api { type Api }
```

```ts
// cloudflare.config.ts
import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "api-service",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    exports: {
      Api: exports.worker(),
    },
  },
});
```

### Client side

From another Worker, declare a service binding and call it through `ServiceFetcher`:

```moonbit
pub fn service(env : @runtime.Env, binding : String) -> ServiceFetcher
```

| Method | Signature |
| --- | --- |
| `ServiceFetcher::fetch` | `(Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> FetchResponse raise HostError` |
| `ServiceFetcher::rpc` | `(Self, String, args? : Array[@json.Json]) -> @json.Json raise HostError` |

```ts
// caller cloudflare.config.ts
env: {
  API: bindings.worker({ entrypoint: "Api" }),
},
```

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let svc = @bindings.service(env, "API")
  let raw = svc.rpc("place_order", args=[Json::number(10.0)])
  let order : Order = (@json.from_json(raw) : Order)
  @http.Response::json_value(order)
})
```

With `generateTypes: true`, `moonflare/vite` generates a typed `<Svc>Client` so `svc.place_order(10.0)` returns a typed `Order` directly — no manual JSON. See [examples/cf-service-rpc](../examples/cf-service-rpc) and the [Vite guide](vite.md#generated-types).

---

## Typed `AppEnv` & RPC Codegen

When you set `generateTypes: true` on either plugin, `moonflare/vite` reads your `cloudflare.config.ts` `env` block and the discovered `DurableObject` / `WorkerEntrypoint` structs, then writes a `moonflare.generated.mbt` providing:

- **`AppEnv`** — one typed accessor per binding (snake_cased), so `env.var_required("MY_KV")` becomes `app_env.my_kv()`.
- **`<Name>Namespace` + `<Name>Stub`** — per Durable Object, with strongly typed RPC methods.
- **`<Svc>Client`** — per `WorkerEntrypoint`, with strongly typed RPC methods.

All RPC args and returns marshal through `ToJson` / `FromJson`, so structs carry `#derive(ToJson, FromJson)` and you never write stringly-typed binding names or manual JSON. The file only rewrites on disk when content changes (no Vite watch loop), and validates required `moon.pkg` imports before writing.

Full details and examples live in the [Vite plugin guide](vite.md#generated-types).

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
| `QueueProducer::send_value` | `[T : ToJson] (Self, T, delay_seconds? : Int32) -> Unit` |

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

`QueueMessage::body_as[T : FromJson](Self) -> T` decodes a message body into a typed struct.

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
  cf? : @json.Json,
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

## Full Platform Bindings

### Cache API

```moonbit
pub fn cache_default() -> Cache
pub async fn cache_open(String) -> Cache raise HostError
```

| Method | Signature |
| --- | --- |
| `Cache::match_url` | `(Self, String) -> FetchResponse? raise HostError` |
| `Cache::put_url` | `(Self, String, status? : Int32, headers? : Array[(String, String)], body? : Bytes) -> Unit raise HostError` |
| `Cache::delete_url` | `(Self, String) -> Bool raise HostError` |

```moonbit
@http.on_fetch(async fn(req, _env, _ctx) {
  let cache = @bindings.cache_default()
  let url = req.url.raw
  match cache.match_url(url) {
    Some(hit) => @http.Response::bytes(hit.body, status=hit.status)
    None => {
      let resp = @http.Response::text("miss")
      let _ = cache.put_url(url, status=resp.status, body=resp.body_bytes())
      resp
    }
  }
})
```

### Assets

`assets` returns a `ServiceFetcher` bound to Cloudflare's [Assets](https://developers.cloudflare.com/workers/static-assets/) service:

```moonbit
pub fn assets(env : @runtime.Env, binding? : String) -> ServiceFetcher
```

```moonbit
let assets = @bindings.assets(env)
let resp = assets.fetch("https://assets.example/index.html")
```

### Workers AI

```moonbit
pub fn ai(env : @runtime.Env, binding? : String) -> Ai
pub async fn Ai::run(Self, model : String, input : @json.Json) -> @json.Json raise HostError
```

```moonbit
@http.on_fetch(async fn(_req, env, _ctx) {
  let ai = @bindings.ai(env)
  let input = @json.Json::object(
    Map([("prompt", @json.Json::string("Write a haiku about Workers"))]),
  )
  let output = ai.run("@cf/meta/llama-3.1-8b-instruct", input)
  @http.Response::json(output)
})
```

### Vectorize

```moonbit
pub fn vectorize(env : @runtime.Env, binding : String) -> VectorizeIndex
```

| Method | Signature |
| --- | --- |
| `VectorizeIndex::insert` | `(Self, Array[VectorizeVector]) -> @json.Json raise HostError` |
| `VectorizeIndex::upsert` | `(Self, Array[VectorizeVector]) -> @json.Json raise HostError` |
| `VectorizeIndex::query` | `(Self, Array[Double], top_k? : Int32, return_values? : Bool, return_metadata? : String, filter? : @json.Json) -> Array[VectorizeMatch] raise HostError` |
| `VectorizeIndex::get_by_ids` | `(Self, Array[String]) -> Array[VectorizeVector] raise HostError` |
| `VectorizeIndex::delete_by_ids` | `(Self, Array[String]) -> @json.Json raise HostError` |

```moonbit
pub(all) struct VectorizeVector {
  id : String
  values : Array[Double]
  namespace_ : String?
  metadata : @json.Json?
}

pub(all) struct VectorizeMatch {
  id : String
  score : Double
  values : Array[Double]?
  metadata : @json.Json?
}
```

```moonbit
let idx = @bindings.vectorize(env, "VEC")
let _ = idx.upsert([
  { id: "a", values: [0.1, 0.2, 0.3], namespace_: None, metadata: None },
])
let matches = idx.query([0.1, 0.2, 0.3], top_k=3, return_values=true)
```

### Hyperdrive

```moonbit
pub fn hyperdrive(env : @runtime.Env, binding : String) -> Hyperdrive
pub async fn Hyperdrive::config(Self) -> HyperdriveConfig raise HostError
```

```moonbit
pub(all) struct HyperdriveConfig {
  connection_string : String
  host : String
  port : Int32
  user : String
  password : String
  database : String
}
```

Use the returned `connection_string` with a TCP client or `cloudflare:sockets`-backed driver.

### TCP Sockets

```moonbit
pub async fn connect_tcp(
  hostname : String,
  port : Int32,
  secure_transport~ : String = "off",
  allow_half_open~ : Bool = false,
) -> TcpSocket raise HostError
```

`secure_transport` is `"off"`, `"on"`, or `"starttls"`. Methods:

| Method | Signature |
| --- | --- |
| `TcpSocket::write` | `(Self, Bytes) -> Unit raise HostError` |
| `TcpSocket::read` | `(Self) -> Bytes? raise HostError` (`None` at EOF) |
| `TcpSocket::close` | `(Self) -> Unit raise HostError` |

```moonbit
@http.on_fetch(async fn(_req, _env, _ctx) {
  let sock = @bindings.connect_tcp("example.com", 80)
  sock.write(@runtime.encode_utf8("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n"))
  let buf = StringBuilder()
  while true {
    match sock.read() {
      Some(chunk) => buf.write_string(@runtime.decode_utf8_lossy(chunk))
      None => break
    }
  }
  sock.close()
  @http.Response::text(buf.to_string())
})
```

### Analytics Engine

```moonbit
pub fn analytics_engine(env : @runtime.Env, binding : String) -> AnalyticsEngine
pub async fn AnalyticsEngine::write_data_point(
  Self,
  blobs? : Array[String],
  doubles? : Array[Double],
  indexes? : Array[String],
) -> Unit raise HostError
```

```moonbit
let analytics = @bindings.analytics_engine(env, "ANALYTICS")
analytics.write_data_point(
  blobs=["request"],
  doubles=[1.0],
  indexes=["path:/"],
)
```

### Rate Limiter

```moonbit
pub fn rate_limiter(env : @runtime.Env, binding : String) -> RateLimiter
pub async fn RateLimiter::limit(Self, String) -> Bool raise HostError
```

```moonbit
@http.on_fetch(async fn(req, _env, env) {
  let limiter = @bindings.rate_limiter(env, "RL")
  let key = req.header("cf-connecting-ip").unwrap_or("anon")
  if limiter.limit(key) {
    @http.Response::text("ok")
  } else {
    @http.Response::text("rate limited", status=429)
  }
})
```

### Tail Workers

```moonbit
pub fn on_tail(
  async (Array[TailEvent], @runtime.Env, @runtime.ExecutionContext) -> Unit,
) -> Unit

pub(all) struct TailEvent {
  script_name : String?
  outcome : String
  event_timestamp : Int64
  logs : Array[@json.Json]
  exceptions : Array[@json.Json]
  raw : @json.Json
}
```

```moonbit
///|
@bindings.on_tail(async fn(events, _env, _ctx) {
  for event in events {
    let _ = event.outcome
  }
})
```

### Email Routing

```moonbit
pub fn on_email(
  async (EmailMessage, @runtime.Env, @runtime.ExecutionContext) -> Unit,
) -> Unit

pub(all) struct EmailMessage {
  from : String
  to : String
  headers : Array[(String, String)]
  raw : Bytes
  raw_size : Int32
}
```

| Method | Signature |
| --- | --- |
| `EmailMessage::forward` | `(Self, String) -> Unit` |
| `EmailMessage::set_reject` | `(Self, String) -> Unit` |

```moonbit
///|
@bindings.on_email(async fn(msg, _env, _ctx) {
  msg.forward("inbox@example.com")
})
```

---

## Testing with `TestEnv`

`src/testing` provides pure MoonBit in-memory test doubles that run identically on **JS, WasmGC, and Wasm** under `moon test`.

### Building a `TestEnv`

```moonbit
pub fn TestEnv::new() -> TestEnv
```

Every `with_*` method returns `Self` so they chain:

| Method | Signature |
| --- | --- |
| `TestEnv::with_var` | `(Self, String, String) -> TestEnv` |
| `TestEnv::with_kv` | `(Self, String) -> TestEnv` |
| `TestEnv::with_r2` | `(Self, String) -> TestEnv` |
| `TestEnv::with_queue` | `(Self, String) -> TestEnv` |
| `TestEnv::with_do_storage` | `(Self, String) -> TestEnv` |
| `TestEnv::with_cache` | `(Self) -> TestEnv` |
| `TestEnv::with_sql_rows` | `(Self, String, Array[@json.Json]) -> TestEnv` |
| `TestEnv::with_sql_handler` | `(Self, (String, Array[@json.Json]) -> Array[@json.Json]) -> TestEnv` |
| `TestEnv::with_fetch_mock` | `(Self, (String, String, Array[(String, String)], Bytes) -> (Int32, Array[(String, String)], Bytes)) -> TestEnv` |
| `TestEnv::with_d1_mock` | `(Self, String, (String, Array[@json.Json]) -> Array[@json.Json]) -> TestEnv` |

Seed and inspect state with `kv_put` / `kv_get`, `r2_put` / `r2_get`, `queue_messages`, `do_storage_put` / `do_storage_get` / `do_storage_list` / `do_storage_delete`, `do_alarm_set` / `do_alarm_get` / `do_alarm_delete`, and `sql_exec`.

### Driving Worker code

| Method | Signature |
| --- | --- |
| `TestEnv::run` | `(Self, async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error) -> Unit raise Error` |
| `TestEnv::run_async` | `(Self, async (@runtime.Env, @runtime.ExecutionContext) -> Unit raise Error) -> Unit raise Error` |
| `TestEnv::dispatch_request` | `(Self, async (@http.Request, @runtime.Env, @runtime.ExecutionContext) -> @http.Response raise Error, @http.Request) -> @http.Response raise Error` |

`run` drives the async block to completion synchronously (and fails loudly if genuinely async work suspends); `run_async` awaits for real on the JS target. `dispatch_request` wraps a fetch handler and returns its `Response`.

### Request builders

```moonbit
pub fn test_request(
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> @http.Request

pub fn test_json_request(
  url : String,
  body : @json.Json,
  http_method~ : String = "POST",
  headers~ : Array[(String, String)] = [],
) -> @http.Request
```

### Example

```moonbit
///|
test "handler greets by name" {
  let env = @testing.TestEnv::new().with_kv("CACHE").with_var("GREETING", "hello")
  let req = @testing.test_request("https://example.com/?name=Ada")
  let resp = env.dispatch_request(async fn(req, env, _ctx) {
    let name = req.query("name").unwrap_or("World")
    @http.Response::text(env.var_required("GREETING") + ", " + name)
  }, req)
  inspect!(resp.body_text(), content="hello, Ada")
}
```

This test runs unchanged under `moon test --target js`, `--target wasm-gc`, and `--target wasm`.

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
