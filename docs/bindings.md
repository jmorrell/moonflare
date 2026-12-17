# Bindings Reference

Complete API reference for MoonFlare's HTTP layer, Router, Cloudflare platform bindings, entrypoint/runtime bridges, and testing utilities. All signatures below match the generated `.mbti` files for `jmorrell/moonflare/http`, `jmorrell/moonflare/router`, `jmorrell/moonflare/bindings`, `jmorrell/moonflare/runtime`, and `jmorrell/moonflare/testing` (under `packages/moonflare/{http,router,bindings,runtime,testing}/`), plus the standalone `jmorrell/cf_sys` module (`packages/cf_sys/`).

> **Architecture:** `jmorrell/cf_sys` is the **single source of truth for all Cloudflare platform bindings** — KV, D1, R2, Queue producer, AI, Vectorize, Hyperdrive, Analytics Engine, Rate Limit, Cache, Images, Workflows client, Tracing, Pipelines, Secrets Store, Stream, Container, DispatchNamespace, SendEmail, WorkerLoader, Crypto, and Web `fetch`/`Request`/`Response`/`Headers`. It is auto-generated from `@cloudflare/workers-types` plus thin pure-MoonBit ergonomic extensions (`packages/cf_sys/extensions.mbt`). `jmorrell/moonflare/bindings` stays lean and focused on entrypoint wiring, traits, and runtime bridges: Durable Objects (+ SQLite/WebSocket Hibernation), `WorkerEntrypoint` / `WorkflowEntrypoint`, `on_scheduled` / `on_queue` / `on_tail` / `on_email`, WebSockets, TCP Sockets, Assets, and outbound `fetch` / `fetch_stream`.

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
  "jmorrell/moonflare/http",
  "jmorrell/moonflare/router",
  "jmorrell/moonflare/bindings",
  "jmorrell/moonflare/runtime",
  "jmorrell/cf_sys",
  "jmorrell/moonflare/host_ffi",
  "jmorrell/moonflare/testing",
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

> With `moonflare/vite`, you can export `pub async fn fetch(req, env, ctx) -> @http.Response` directly without calling `register()`. Use `pub fn register() -> Unit` when registering callbacks explicitly.

```moonbit
///|
pub fn register() -> Unit {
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
}
```

### `Request`

`Request` is an opaque `pub struct` with two public fields (`headers`, `body`, and `params` are private — use the accessor methods below):

| Field | Type |
| --- | --- |
| `http_method` | `Method` |
| `url` | `Url` |

Methods:

| Method | Signature | Notes |
| --- | --- | --- |
| `Request::new` | `(Method, Url, headers? : Headers, body? : Bytes) -> Request` | Build a Request directly (handy in tests) |
| `Request::from_event` | `(@runtime.EventPayload) -> Request raise @runtime.HostError` | Builds a Request from the runtime's wire payload |
| `Request::text` | `async (Self) -> String raise @runtime.HostError` | Decodes the body as UTF-8 (lossy on malformed bytes) |
| `Request::json` | `async (Self) -> @json.Json raise @runtime.HostError` | Parses the body as JSON |
| `Request::json_as` | `async [T : @json.FromJson] (Self) -> T` | Parses the body straight into a `#derive(FromJson)` struct |
| `Request::bytes` | `async (Self) -> Bytes raise @runtime.HostError` | Raw request body |
| `Request::body_stream` | `(Self) -> ReadableStream? raise @runtime.HostError` | The request body as a stream (see Streaming) |
| `Request::header` | `(Self, String) -> String?` | Case-insensitive header lookup |
| `Request::param` | `(Self, String) -> String?` | Route parameter captured by the Router |
| `Request::set_params` | `(Self, Map[String, String]) -> Unit` | Set route parameters (used by custom routers/tests) |
| `Request::query` | `(Self, String) -> String?` | Decoded URL query parameter |
| `Request::form_data` | `async (Self) -> FormData raise @runtime.HostError` | Parse `multipart/form-data` / `application/x-www-form-urlencoded` |
| `Request::cookie` | `(Self, String) -> String?` | Single cookie by name |
| `Request::cookies` | `(Self) -> Map[String, String]` | All cookies |
| `Request::cf` | `(Self) -> CfProperties` | Cloudflare request metadata (`cf.colo`, `cf.country`, …) |

```moonbit
let token = req.header("authorization")
let id = req.param("id")
let page = req.url.query_int("page", 1)
let body = req.text()
let colo = req.cf().colo
```

### `Response`

`Response` is a `pub struct` with one public field: `status : Int32`. Headers and body are private — inspect them via `header`, `headers_all`, `body_bytes`, and `body_text`.

Constructors and helpers:

| Function | Signature | Defaults |
| --- | --- | --- |
| `Response::new` | `(Bytes, status? : Int32, headers? : Headers) -> Response` | `status=200` |
| `Response::text` | `(String, status? : Int32) -> Response` | `status=200`, `text/plain; charset=utf-8` |
| `Response::html` | `(String, status? : Int32) -> Response` | `status=200`, `text/html; charset=utf-8` |
| `Response::json` | `(@json.Json, status? : Int32) -> Response` | `status=200`, `application/json; charset=utf-8` |
| `Response::json_str` | `(String, status? : Int32) -> Response` | `status=200`, `application/json; charset=utf-8` |
| `Response::json_value` | `[T : @json.ToJson] (T, status? : Int32) -> Response` | Serializes a `#derive(ToJson)` struct |
| `Response::bytes` | `(Bytes, status? : Int32, content_type? : String) -> Response` | `status=200`, `application/octet-stream` |
| `Response::redirect` | `(String, status? : Int32) -> Response` | `status=302`, sets `location` |
| `Response::not_found` | `(msg? : String) -> Response` | `msg="Not Found"`, `status=404` |
| `Response::error` | `(String, status? : Int32) -> Response` | `status=500` |
| `Response::stream` | `(ReadableStream, status? : Int32, headers? : Headers, content_type? : String) -> Response` | Streaming body (see Streaming) |
| `Response::sse` | `async (async (SseWriter) -> Unit, status? : Int32, headers? : Headers) -> Response raise @runtime.HostError` | Server-Sent Events (see Streaming) |
| `Response::body_bytes` | `(Self) -> Bytes` | Buffered body bytes |
| `Response::body_text` | `(Self) -> String` | Buffered body decoded as UTF-8 |
| `Response::header` | `(Self, String) -> String?` | Case-insensitive header lookup |
| `Response::headers_all` | `(Self, String) -> Array[String]` | All values for a header name |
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

`Url` public fields: `raw`, `scheme`, `host`, `pathname`, `search` (parsed query storage is private — use `query_get` / `query_int`).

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
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(req, _env, _ctx) {
    let form = req.form_data()
    match form.get("username") {
      Some(@http.FormField::Text(u)) => @http.Response::text("hi, \{u}")
      _ => @http.Response::not_found()
    }
  })
}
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

MoonFlare supports streaming response bodies and Server-Sent Events on **both targets** (`js` and `wasm-gc`) with backpressure and cancellation.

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
///|
pub fn register() -> Unit {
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
}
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
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, _env, _ctx) {
    @http.Response::sse(async fn(sse) {
      sse.comment("connected")
      for i in 0..<5 {
        sse.send("tick \{i}", event="tick", id="\{i}", retry=1000)
      }
    })
  })
}
```

`Response::sse` closes the stream automatically when the producer returns normally, or aborts it if the producer raises.

`SseWriter` methods:

| Method | Signature | Notes |
| --- | --- | --- |
| `SseWriter::send` | `async (Self, String, event? : String, id? : String, retry? : Int32) -> Unit raise @runtime.HostError` | One SSE event; multi-line data becomes multiple `data:` fields |
| `SseWriter::comment` | `async (Self, String) -> Unit raise @runtime.HostError` | `: comment` line (keep-alive) |
| `SseWriter::close` | `async (Self) -> Unit raise @runtime.HostError` | Close the stream |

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
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, _env, _ctx) {
    let (client, server) = @bindings.WebSocketPair::new()
    server.accept()
    @bindings.websocket_upgrade_response(client)
  })
}
```

### `WebSocket`

| Method | Signature |
| --- | --- |
| `WebSocket::accept` | `async (Self) -> Unit raise @runtime.HostError` |
| `WebSocket::send_text` | `async (Self, String) -> Unit raise @runtime.HostError` |
| `WebSocket::send_bytes` | `async (Self, Bytes) -> Unit raise @runtime.HostError` |
| `WebSocket::close` | `async (Self, code? : Int32, reason? : String) -> Unit raise @runtime.HostError` (default `code=1000`) |
| `WebSocket::serialize_attachment` | `async (Self, @json.Json) -> Unit raise @runtime.HostError` |
| `WebSocket::deserialize_attachment` | `async (Self) -> @json.Json? raise @runtime.HostError` |

`WebSocketMessage` (for DO hibernation hooks):

```moonbit
pub(all) enum WebSocketMessage {
  Text(String)
  Binary(Bytes)
}
```

---

### CORS (`@http.Cors` & `Router::use_cors`)

Optional cross-target CORS helper (no Cloudflare runtime binding needed):

```moonbit
let cors = @http.Cors::new(
  origins=["https://app.example.com"],
  methods=["GET", "POST"],
  credentials=true,
  max_age=600,
)

// Either as router middleware (handles OPTIONS preflight + response headers):
let app = @router.Router::new()
  .use_cors(cors)
  .get("/api/items", ...)

// Or directly on an individual Response:
let resp = @http.Response::json(payload).with_cors(req, cors)
```

---

## Router (Optional MoonFlare Helper)

> **Note:** Cloudflare Workers does not provide a built-in router. `@router.Router` (`jmorrell/moonflare/router`) is an optional pure-MoonBit convenience helper bundled by MoonFlare (similar to `worker::Router` in Rust's `workers-rs`) for `:param` captures, `*wildcard` tails, middleware, 404/405 handling, and error hooks. You can equally pattern-match directly on `(req.http_method, req.url.pathname)` or bring any other MoonBit router.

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
| `Router::use_cors` | `(Self, @http.Cors) -> Self` |
| `Router::not_found` | `(Self, handler) -> Self` |
| `Router::on_error` | `(Self, handler) -> Self` |

Handler type: `async (@http.Request, @runtime.Env, @runtime.ExecutionContext) -> @http.Response`.

Middleware type: `async (@http.Request, @runtime.Env, @runtime.ExecutionContext, next) -> @http.Response`, where `next(req, env, ctx)` runs the rest of the chain.

### Example

```moonbit
///|
pub fn register() -> Unit {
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
      let _body = req.text()
      @http.Response::text("stored", status=201)
    })
    .not_found(async fn(_req, _env, _ctx) {
      @http.Response::text("custom 404", status=404)
    })
    .on_error(async fn(_req, _env, _ctx) {
      @http.Response::text("custom error", status=500)
    })

  router.register()
}
```

Behavior details:

- **Precedence**: static segments beat `:params`, which beat `*wildcards` (scored by specificity).
- **Named cast**: `*path` captures the remaining path as `req.param("path")`; a bare `*` uses the param name `"wildcard"`.
- **405 Method Not Allowed**: if the path matches a route but no route matches the method, the router returns 405 with an `allow` header listing allowed methods.
- **Middleware**: runs outside-in before the handler and can mutate the response or short-circuit by not calling `next`.
- **Errors**: raised errors invoke the `on_error` handler (or a default 500 response). `Router::handle` itself never raises (`noraise`).
- **Automatic OpenTelemetry tracing (`cloudflare:workers` `tracing`)**: when a route matches in Cloudflare Workers, `Router` automatically reads `@cf_sys.tracing().get_active_span()` and annotates the invocation root span per OTel HTTP server semantic conventions:
  - Sets `http.route` to the matched route template (e.g. `"/users/:id"` — never set on 404/405 to avoid high-cardinality paths).
  - Renames the root span to `"{METHOD} {ROUTE}"` (e.g. `"GET /users/:id"`).
  - Records unhandled exceptions via `span.record_exception(...)` + sets span status to `Error` on raised errors or `5xx` responses.

---

## Env, Secrets & `ExecutionContext`

`@runtime.Env` reads Cloudflare `env` bindings and secrets: the host executor looks up `env[name]`.

| Function | Signature | Notes |
| --- | --- | --- |
| `Env::new` | `() -> Env` | Usually injected into handlers |
| `Env::var_opt` | `async (Self, String) -> String? raise @runtime.HostError` | `None` when missing |
| `Env::var_required` | `async (Self, String) -> String raise @runtime.HostError` | Raises `HostError` when missing |
| `Env::var_json` | `async (Self, String) -> @json.Json? raise @runtime.HostError` | Reads a JSON binding (`bindings.json(...)`) or JSON-encoded string; `None` when missing |

`var_json` returns the structured value for `bindings.json(...)` bindings (and parses JSON strings when a binding is stored as text). With `generateTypes: true`, a `FEATURE_FLAGS: bindings.json({ beta: true })` entry becomes `app_env.feature_flags() -> Json?`:

```moonbit
let flags = app_env.feature_flags() catch { _ => None }
```

`ExecutionContext` exposes `task_id : Int32`, `props()`, background work, and pass-through:

```moonbit
pub fn ExecutionContext::props(Self) -> @json.Json
pub fn ExecutionContext::wait_until(Self, async () -> Unit noraise) -> Unit
pub fn ExecutionContext::pass_through_on_exception(Self) -> Unit
```

`wait_until` maps to Cloudflare's `ctx.waitUntil(...)`. Because the closure is `noraise`, catch binding errors inside it. `pass_through_on_exception` maps to `ctx.passThroughOnException()`, which falls back to origin on unhandled exceptions. `props()` reads the `props` payload passed to a loopback `WorkerEntrypoint` export call (for example `app_exports.greeter(props=Json::object(Map([("prefix", Json::string("Hi"))])))`); see [Workers RPC & `WorkerEntrypoint`](#workers-rpc-and-workerentrypoint).

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, ctx) {
    let _api_key = env.var_required("API_KEY")
    let debug = env.var_opt("DEBUG")

    ctx.wait_until(async fn() noraise {
      let _ = @cf_sys.KVNamespace::from_env(env, "CACHE").put_text(
        "last-seen",
        "now",
      ) catch {
        _ => ()
      }
    })

    @http.Response::text(
      if debug is Some(_) { "debug enabled" } else { "ok" },
    )
  })
}
```

With `generateTypes: true`, `moonflare/vite` generates a typed `AppEnv` wrapper so you never touch raw binding strings — see the [Vite guide](vite.md#generated-types) and [Typed AppEnv](#typed-appenv-and-rpc-codegen) below.

---

## Workers KV

Workers KV lives in standalone `@cf_sys` (`jmorrell/cf_sys`). Construct the namespace with `@cf_sys.KVNamespace::from_env(env, "MY_KV")` (raises `@cf_sys.CfError`), or use the generated `app_env.my_kv()` accessor.

| Method | Signature |
| --- | --- |
| `KVNamespace::get_text` | `async (Self, String) -> String? raise @cf_sys.CfError` |
| `KVNamespace::get_json` | `async (Self, String) -> @json.Json? raise @cf_sys.CfError` |
| `KVNamespace::get_as` | `async [T : @json.FromJson] (Self, String) -> T?` |
| `KVNamespace::get_bytes` | `async (Self, String) -> Bytes? raise @cf_sys.CfError` |
| `KVNamespace::put_text` | `async (Self, String, String, options? : KVNamespacePutOptions) -> Unit raise @cf_sys.CfError` |
| `KVNamespace::put_value` | `async [T : @json.ToJson] (Self, String, T, options? : KVNamespacePutOptions) -> Unit raise @cf_sys.CfError` |
| `KVNamespace::put_bytes` | `async (Self, String, Bytes, options? : KVNamespacePutOptions) -> Unit raise @cf_sys.CfError` |
| `KVNamespace::delete` | `async (Self, String) -> Unit raise @cf_sys.CfError` |
| `KVNamespace::list` | `async (Self, options? : KVNamespaceListOptions) -> KVNamespaceListResult raise @cf_sys.CfError` |

Lower-level generated methods `get_array_buffer`, `get_stream`, `get_with_metadata_text`, `get_with_metadata_json`, and `put_js` are also available; the helpers `get_text`, `get_json`, `get_as`, `get_bytes`, `put_text`, `put_value`, and `put_bytes` come from `packages/cf_sys/extensions.mbt`.

Result and option types:

```moonbit
pub(all) struct KVNamespaceListResult {
  list_complete : Bool
  keys : Array[KVNamespaceListKey]
  cursor : String?
  cache_status : String?
}

pub(all) struct KVNamespaceListKey {
  name : String
  expiration : Double?
  metadata : @json.Json?
}

pub(all) struct KVNamespacePutOptions {
  expiration : Double?
  expiration_ttl : Double?
  metadata : @json.Json?
}
pub fn KVNamespacePutOptions::new(
  expiration? : Double,
  expiration_ttl? : Double,
  metadata? : @json.Json,
) -> Self

pub(all) struct KVNamespaceListOptions {
  limit : Double?
  prefix : String?
  cursor : String?
}
pub fn KVNamespaceListOptions::new(
  limit? : Double,
  prefix? : String,
  cursor? : String,
) -> Self
```

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, _ctx) {
    let ns = @cf_sys.KVNamespace::from_env(env, "MY_KV")

    ns.put_text(
      "user:1",
      "{\"name\":\"Ada\"}",
      options=@cf_sys.KVNamespacePutOptions::new(
        expiration_ttl=3600.0,
        metadata=@json.Json::string("profile"),
      ),
    )

    match ns.get_text("user:1") {
      Some(value) => @http.Response::text(value)
      None => @http.Response::not_found()
    }
  })
}
```

Typed reads/writes with `#derive` structs:

```moonbit
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct Profile { name : String }

ns.put_value("user:1", { name: "Ada" })
let profile : Profile? = ns.get_as("user:1")
```

For paginated listings, forward the optional `String?` cursor with `cursor?=page.cursor` when `page.list_complete` is `false`:

```moonbit
let page = ns.list(
  options=@cf_sys.KVNamespaceListOptions::new(prefix="user:", limit=50.0),
)
let next_page = ns.list(
  options=@cf_sys.KVNamespaceListOptions::new(
    prefix="user:",
    limit=50.0,
    cursor?=page.cursor,
  ),
)
```

---

## D1 SQLite

D1 lives in standalone `@cf_sys` (`jmorrell/cf_sys`). Construct the database with `@cf_sys.D1Database::from_env(env, "DB")` (raises `@cf_sys.CfError`), or use the generated `app_env.db()` accessor.

| Method | Signature |
| --- | --- |
| `D1Database::prepare` | `(Self, String) -> D1PreparedStatement raise @cf_sys.CfError` |
| `D1Database::exec` | `async (Self, String) -> D1ExecResult raise @cf_sys.CfError` |
| `D1Database::batch` | `async (Self, Array[D1PreparedStatement]) -> Array[D1Result] raise @cf_sys.CfError` |

`D1PreparedStatement` methods:

| Method | Signature |
| --- | --- |
| `D1PreparedStatement::bind` | `(Self, @json.Json) -> Self raise @cf_sys.CfError` (expects a JSON array) |
| `D1PreparedStatement::bind_values` | `(Self, Array[@json.Json]) -> Self raise @cf_sys.CfError` |
| `D1PreparedStatement::bind_one` | `(Self, @json.Json) -> Self raise @cf_sys.CfError` |
| `D1PreparedStatement::all` | `async (Self) -> D1Result raise @cf_sys.CfError` |
| `D1PreparedStatement::first` | `async (Self) -> @json.Json? raise @cf_sys.CfError` |
| `D1PreparedStatement::first_col` | `async (Self, String) -> @json.Json? raise @cf_sys.CfError` |
| `D1PreparedStatement::first_as` | `async [T : @json.FromJson] (Self) -> T?` |
| `D1PreparedStatement::run` | `async (Self) -> D1Result raise @cf_sys.CfError` |
| `D1PreparedStatement::raw` | `async (Self, options? : @json.Json) -> @json.Json raise @cf_sys.CfError` |

Result types:

```moonbit
pub(all) struct D1Result {
  success : Bool
  meta : D1Meta
  results : Array[@json.Json]
}

pub(all) struct D1Meta {
  duration : Double
  size_after : Double
  rows_read : Double
  rows_written : Double
  last_row_id : Double
  changed_db : Bool
  changes : Double
  served_by_region : String?
  served_by_colo : String?
  served_by_primary : Bool?
  timings : @json.Json?
  total_attempts : Double?
}

pub(all) struct D1ExecResult {
  count : Double
  duration : Double
}
```

`D1Result::rows_as[T : @json.FromJson](Self) -> Array[T] raise` maps every result row into a typed struct.

```moonbit
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct User {
  id : Int32
  name : String
}

///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, _ctx) {
    let db = @cf_sys.D1Database::from_env(env, "DB")

    let _ = db.exec(
      "CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT)",
    )

    let _inserted = db
      .prepare("INSERT INTO users (name) VALUES (?)")
      .bind_values([@json.Json::string("Ada")])
      .run()

    let rows : Array[User] = db
      .prepare("SELECT id, name FROM users WHERE id > ?")
      .bind_one(@json.Json::number(0.0))
      .all()
      .rows_as()

    let _first : User? = db
      .prepare("SELECT id, name FROM users WHERE id = ?")
      .bind_one(@json.Json::number(1.0))
      .first_as()

    @http.Response::json_value(rows)
  })
}
```

`D1PreparedStatement::first` returns `None` when no row matches. `bind_values` binds an array of JSON values; `bind_one` binds a single JSON value; `bind` takes the JSON array directly. `D1Meta` is fully typed (row counts, `last_row_id`, `changed_db`, `changes`, `duration`, region/colo info, and timings).

---

## R2 Object Storage

R2 lives in standalone `@cf_sys` (`jmorrell/cf_sys`). Construct the bucket with `@cf_sys.R2Bucket::from_env(env, "BUCKET")` (raises `@cf_sys.CfError`), or use the generated `app_env.bucket()` accessor.

| Method | Signature |
| --- | --- |
| `R2Bucket::get` | `async (Self, String, options? : @json.Json) -> R2ObjectBody? raise @cf_sys.CfError` |
| `R2Bucket::get_text` | `async (Self, String) -> String? raise @cf_sys.CfError` |
| `R2Bucket::get_bytes` | `async (Self, String) -> Bytes? raise @cf_sys.CfError` |
| `R2Bucket::put` | `async (Self, String, JsValue, options? : @json.Json) -> R2Object raise @cf_sys.CfError` |
| `R2Bucket::put_text` | `async (Self, String, String, options? : @json.Json) -> R2Object raise @cf_sys.CfError` |
| `R2Bucket::put_bytes` | `async (Self, String, Bytes, options? : @json.Json) -> R2Object raise @cf_sys.CfError` |
| `R2Bucket::head` | `async (Self, String) -> R2Object? raise @cf_sys.CfError` |
| `R2Bucket::delete` | `async (Self, String) -> Unit raise @cf_sys.CfError` |
| `R2Bucket::delete_many` | `async (Self, Array[String]) -> Unit raise @cf_sys.CfError` |
| `R2Bucket::list` | `async (Self, options? : R2ListOptions) -> @json.Json raise @cf_sys.CfError` |

`put` accepts any `JsValue` (strings via `@cf_sys.js_from_string`, bytes via `@cf_sys.js_from_bytes`, or streams — see Streaming R2 below). `get_text`, `get_bytes`, `put_text`, and `put_bytes` are pure-MoonBit ergonomic extensions in `packages/cf_sys/extensions.mbt`.

Option and object types:

```moonbit
pub(all) struct R2ListOptions {
  limit : Double?
  prefix : String?
  cursor : String?
  delimiter : String?
  start_after : String?
  include_ : Array[String]?
}
pub fn R2ListOptions::new(
  limit? : Double,
  prefix? : String,
  cursor? : String,
  delimiter? : String,
  start_after? : String,
  include_? : Array[String],
) -> Self

pub type R2Object
pub fn R2Object::key(Self) -> String raise @cf_sys.CfError
pub fn R2Object::size(Self) -> Double raise @cf_sys.CfError
pub fn R2Object::etag(Self) -> String raise @cf_sys.CfError
pub fn R2Object::http_etag(Self) -> String raise @cf_sys.CfError
pub fn R2Object::storage_class(Self) -> String raise @cf_sys.CfError
pub fn R2Object::version(Self) -> String raise @cf_sys.CfError
pub fn R2Object::http_metadata(Self) -> @json.Json? raise @cf_sys.CfError
pub fn R2Object::custom_metadata(Self) -> @json.Json? raise @cf_sys.CfError

pub type R2ObjectBody
pub async fn R2ObjectBody::text(Self) -> String raise @cf_sys.CfError
pub async fn R2ObjectBody::json(Self) -> @json.Json raise @cf_sys.CfError
pub async fn R2ObjectBody::read_bytes(Self) -> Bytes raise @cf_sys.CfError
pub fn R2ObjectBody::body(Self) -> @cf_sys.ReadableStream raise @cf_sys.CfError
pub fn R2ObjectBody::body_used(Self) -> Bool raise @cf_sys.CfError
pub async fn R2ObjectBody::array_buffer(Self) -> JsValue raise @cf_sys.CfError
pub async fn R2ObjectBody::blob(Self) -> JsValue raise @cf_sys.CfError
pub async fn R2ObjectBody::bytes(Self) -> JsValue raise @cf_sys.CfError
// plus the same metadata getters as R2Object (key, size, etag, http_metadata, custom_metadata, ...)
```

`R2Object` is the metadata-only head object; `R2ObjectBody` adds body-reading methods. `R2ObjectBody::body()` returns a `@cf_sys.ReadableStream` that bridges zero-copy to `@http.ReadableStream` via `@http.ReadableStream::from_cf_sys` / `to_cf_sys`.

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, _ctx) {
    let bucket = @cf_sys.R2Bucket::from_env(env, "BUCKET")

    let options = @json.Json::object(
      Map([
        ("httpMetadata", @json.Json::object(Map([("contentType", @json.Json::string("text/plain"))]))),
        ("customMetadata", @json.Json::object(Map([("author", @json.Json::string("moonflare"))]))),
      ]),
    )
    let _obj = bucket.put_text("hello.txt", "hello from R2", options=options)

    match bucket.get("hello.txt") {
      Some(obj) => {
        let text = obj.text()
        let custom = obj.custom_metadata()
        let _ = custom
        @http.Response::text(text)
      }
      None => @http.Response::not_found()
    }
  })
}
```

For `list`, pass an `R2ListOptions` (the generated API returns the raw R2 list JSON):

```moonbit
let listed = bucket.list(
  options=@cf_sys.R2ListOptions::new(prefix="hello", limit=10.0),
)
```

`get` options are passed as JSON (for example `httpMetadata`, `onlyIf`, `range`), and `put` options accept `httpMetadata` / `customMetadata`. `bucket.get_text("key")` / `bucket.get_bytes("key")` are convenient buffered shortcuts returning `None` when the key is absent; `delete_many(["a", "b"])` deletes in bulk.

### Streaming R2 (zero-copy bridge)

Large objects stream without extra copying on both `js` and `wasm-gc`. `R2ObjectBody::body()` returns `@cf_sys.ReadableStream`; convert it to `@http.ReadableStream` with `from_cf_sys` for `Response::stream`, and convert an incoming `@http.ReadableStream` with `to_cf_sys` for `bucket.put`:

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(req, env, _ctx) {
    let bucket = @cf_sys.R2Bucket::from_env(env, "BUCKET")
    match (req.http_method, req.url.pathname) {
      (@http.Method::Get, "/download") =>
        match bucket.get("video.mp4") {
          Some(obj) => {
            let stream = @http.ReadableStream::from_cf_sys(obj.body())
            @http.Response::stream(stream, content_type="application/octet-stream")
          }
          None => @http.Response::not_found()
        }
      (@http.Method::Put, "/upload") =>
        match req.body_stream() {
          Some(stream) => {
            let cf_stream = stream.to_cf_sys()
            let obj = bucket.put("upload.bin", cf_stream.as_js_value())
            @http.Response::json(
              Json::object(
                Map([
                  ("key", Json::string(obj.key())),
                  ("size", Json::number(obj.size())),
                  ("etag", Json::string(obj.etag())),
                ]),
              ),
            )
          }
          None => @http.Response::text("missing body", status=400)
        }
      _ => @http.Response::not_found()
    }
  })
}
```

`@http.ReadableStream::from_cf_sys` and `@http.ReadableStream::to_cf_sys` raise `@cf_sys.CfError`. For buffered writes, prefer `put_text` / `put_bytes`.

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
| `DurableObjectNamespace::new_unique_id` | `async (Self, jurisdiction? : String) -> String raise @runtime.HostError` |
| `DurableObjectNamespace::from_exports` | `(@runtime.ExecutionContext, String) -> Self` (loopback `ctx.exports` binding, avoids `env` self-binding duplication) |

`DurableObjectStub` fields: `binding : String`, `name : String?`, `id : String?`, `location_hint : String?`.

| Method | Signature |
| --- | --- |
| `DurableObjectStub::fetch` | `async (Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> FetchResponse raise @runtime.HostError` |
| `DurableObjectStub::fetch_http` | `async (Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> @http.Response raise @runtime.HostError` |
| `DurableObjectStub::rpc` | `async (Self, String, args? : Array[@json.Json]) -> @json.Json raise @runtime.HostError` |

Defaults for `fetch`/`fetch_http`: `http_method="GET"`, `headers=[]`, `body=b""`. `rpc` invokes a Workers RPC method on the Durable Object stub directly (for example `stub.rpc("increment", args=[Json::number(1.0)])`) across `js`, `wasm-gc`, and `wasm`. `fetch_http` returns a full `@http.Response` (status, headers, body) instead of the flattened `FetchResponse`.

`FetchResponse` fields: `status : Int32`, `headers : Array[(String, String)]`, `body : Bytes`.

| Method | Signature |
| --- | --- |
| `FetchResponse::text` | `(Self) -> String` |
| `FetchResponse::json` | `(Self) -> @json.Json raise HostError` |
| `FetchResponse::header` | `(Self, String) -> String?` (case-insensitive) |
| `FetchResponse::ok` | `(Self) -> Bool` (2xx) |

```moonbit
///|
pub fn register() -> Unit {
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
}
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

`DurableObjectContext` and `DurableObjectStorage` are `pub struct`s with private runtime fields (constructed by the runtime, or via `@testing.TestEnv::do_context` in tests):

```moonbit
pub struct DurableObjectContext {
  class_name : String
  do_id : String
  do_name : String?
  storage : DurableObjectStorage
  incarnation : Int32
  // private fields
}

pub struct DurableObjectStorage {
  do_id : String
  sql : SqlStorage
  kv : SyncKvStorage
  // private fields
}
```

| Storage method | Signature |
| --- | --- |
| `DurableObjectStorage::get` | `async (Self, String) -> @json.Json? raise @runtime.HostError` |
| `DurableObjectStorage::get_as` | `async [T : @json.FromJson] (Self, String) -> T?` |
| `DurableObjectStorage::put` | `async (Self, String, @json.Json) -> Unit raise @runtime.HostError` |
| `DurableObjectStorage::put_value` | `async [T : @json.ToJson] (Self, String, T) -> Unit` |
| `DurableObjectStorage::delete` | `async (Self, String) -> Bool raise @runtime.HostError` |
| `DurableObjectStorage::list` | `async (Self, prefix? : String, limit? : Int32) -> Array[(String, @json.Json)] raise @runtime.HostError` |
| `DurableObjectStorage::set_alarm` | `async (Self, Int64) -> Unit raise @runtime.HostError` (epoch milliseconds) |
| `DurableObjectStorage::get_alarm` | `async (Self) -> Int64? raise @runtime.HostError` |
| `DurableObjectStorage::delete_alarm` | `async (Self) -> Unit raise @runtime.HostError` |
| `DurableObjectStorage::transaction_sync` | `[T] (Self, () -> T raise) -> T raise` (sync atomic SQLite + `storage.kv`, **both `js` & `wasm-gc`**) |
| `DurableObjectStorage::transaction` | `async [T] (Self, async (DurableObjectStorage) -> T) -> T` (legacy async KV transaction, JS only) |
| `SqlStorage::exec` | `(Self, String, params? : Array[@json.Json]) -> SqlStorageResult raise @runtime.HostError` (**synchronous** on both `js` & `wasm-gc`) |
| `SqlStorage::database_size` | `(Self) -> Int64 raise @runtime.HostError` (**synchronous** on both `js` & `wasm-gc`) |
| `SyncKvStorage::get` / `get_as` | `(Self, String) -> @json.Json?` / `[T : FromJson] (Self, String) -> T?` (**synchronous** `ctx.storage.kv`) |
| `SyncKvStorage::put` / `put_value` | `(Self, String, @json.Json) -> Unit` / `[T : ToJson] (Self, String, T) -> Unit` |
| `SyncKvStorage::delete` / `list` | `(Self, String) -> Bool` / `(Self, prefix? : String, limit? : Int32) -> Array[(String, @json.Json)]` |

### Synchronous Transactions (`ctx.storage.transaction_sync`)

SQLite-backed Durable Objects expose **synchronous** `ctx.storage.sql`, **synchronous** `ctx.storage.kv`, and atomic **`ctx.storage.transaction_sync`** on **both `js` and `wasm-gc`**. If the callback raises an error, SQLite automatically rolls back all SQL and `storage.kv` writes made inside the transaction:

```moonbit
ctx.storage.transaction_sync(() => {
  let version : Int32 = match ctx.storage.kv.get_as("schema_version") {
    Some(v) => v
    None => 0
  }
  if version < 1 {
    let _ = ctx.storage.sql.exec("CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, title TEXT)")
    ctx.storage.kv.put_value("schema_version", 1)
  }
})
```

> **Legacy async `transaction`:** `DurableObjectStorage::transaction` is still available on the **JS** target for non-SQLite KV-backed DOs; for SQLite DOs on both `js` and `wasm-gc`, prefer `ctx.storage.transaction_sync`.

### Embedded SQLite (`ctx.storage.sql`)

SQLite-backed Durable Objects (`storage: "sqlite"` in `cloudflare.config.ts`) expose synchronous `ctx.storage.sql` and `ctx.storage.kv` identically on `js` and `wasm-gc`. Because `SqlStorage::exec` is synchronous, SQLite-only DO methods don't even need `async`:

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
pub fn[T : @json.FromJson] SqlStorageResult::one_as(Self) -> T? raise
pub fn[T : @json.FromJson] SqlStorageResult::rows_as(Self) -> Array[T] raise
pub fn SqlStorageResult::to_array(Self) -> Array[@json.Json]
```

Typed row mapping with `#derive`:

> **SQLite boolean columns:** SQLite has no native boolean type and returns `INTEGER DEFAULT 0` columns as JSON numbers (`0` / `1`), not JSON booleans. Because `one_as()` and `rows_as()` decode rows via `@json.from_json`, declare boolean-flag columns as `Int32` in `#derive(FromJson)` structs (and check `note.done != 0` when you want a `Bool`).

```moonbit
#derive(ToJson, FromJson, Eq)
pub(all) struct Note {
  id : Int32
  title : String
  body : String
  done : Int32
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

pub fn on_durable_object_fetch_with_env(
  String,
  async (DurableObjectContext, @runtime.Env, DurableObjectRequest) -> DurableObjectResponse,
) -> Unit

pub fn on_durable_object_alarm(
  String,
  async (DurableObjectContext) -> Unit,
) -> Unit

pub fn on_durable_object_alarm_with_env(
  String,
  async (DurableObjectContext, @runtime.Env) -> Unit,
) -> Unit

pub fn on_durable_object_rpc(
  String,
  async (DurableObjectContext, @runtime.Env, String, Array[@json.Json]) -> @json.Json,
) -> Unit
```

Request/response types (`DurableObjectResponse` is a `pub struct` with private fields — always construct it via `DurableObjectResponse::new`, `from_http`, or `websocket_upgrade`, never a struct literal):

```moonbit
pub(all) struct DurableObjectRequest {
  http_method : String
  url : String
  headers : Array[(String, String)]
  body : Bytes
}

pub struct DurableObjectResponse {
  status : Int32
  headers : Array[(String, String)]
  body : Bytes
  // private fields
}
```

`DurableObjectResponse` helpers: `new(Bytes, status? : Int32, headers? : Array[(String, String)]) -> DurableObjectResponse`, `from_http(@http.Response) -> DurableObjectResponse`, `websocket_upgrade(WebSocket, headers? : @http.Headers) -> DurableObjectResponse`, and `websocket(Self) -> WebSocket?`.

```moonbit
///|
pub fn register() -> Unit {
  @bindings.on_durable_object_fetch("Counter", async fn(ctx, _req) {
    let count : Int32 = match ctx.storage.get("count") {
      Some(@json.Json::Number(n, ..)) => n.to_int()
      _ => 0
    }
    let next = count + 1
    ctx.storage.put("count", @json.Json::number(next.to_double()))
    ctx.storage.set_alarm(1700000000000L)

    @bindings.DurableObjectResponse::new(
      @runtime.encode_utf8("{\"count\":" + next.to_string() + "}"),
      status=200,
      headers=[("content-type", "application/json")],
    )
  })

  @bindings.on_durable_object_alarm("Counter", async fn(ctx) {
    ctx.storage.put("count", @json.Json::number(0.0))
    ctx.storage.delete_alarm()
  })
}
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

pub impl @bindings.DurableObject for ChatRoom with web_socket_close(
  _self,
  ws,
  code,
  reason,
  _was_clean,
) {
  // Acknowledge the close frame so the WebSocket close handshake completes
  // promptly and never hangs; fall back to 1000 for reserved close codes.
  if code == 1004 ||
    code == 1005 ||
    code == 1006 ||
    code == 1015 ||
    code < 1000 ||
    code >= 5000 {
    ws.close(code=1000, reason="") catch {
      _ => ()
    }
  } else {
    ws.close(code~, reason~) catch {
      _ => ws.close(code=1000, reason="") catch { _ => () }
    }
  }
}

pub impl @bindings.DurableObject for ChatRoom with web_socket_error(_self, _ws, err) {
  let _ = err
}
```

### Context helpers

| Method | Signature |
| --- | --- |
| `DurableObjectContext::accept_websocket` | `async (Self, WebSocket, tags? : Array[String]) -> Unit raise @runtime.HostError` |
| `DurableObjectContext::get_websockets` | `async (Self, tag? : String) -> Array[WebSocket] raise @runtime.HostError` |
| `DurableObjectContext::get_tags` | `async (Self, WebSocket) -> Array[String] raise @runtime.HostError` |
| `DurableObjectContext::set_websocket_auto_response` | `async (Self, String, String) -> Unit raise @runtime.HostError` |

`set_websocket_auto_response` configures `state.setWebSocketAutoResponse()` so the runtime answers pings/heartbeats automatically. You can also attach JSON state to a socket with `WebSocket::serialize_attachment` / `deserialize_attachment` (Cloudflare's `serializeAttachment` / `deserializeAttachment`).

See [examples/cf-ws-chat](../examples/cf-ws-chat) for the full hibernation chat room.

---

## Workers RPC & `WorkerEntrypoint`

In addition to Durable Object RPC, MoonFlare supports **Service Bindings RPC** via the `@bindings.WorkerEntrypoint` trait. Public methods on a `WorkerEntrypoint` struct become typed RPC methods callable from another Worker.

### Server side

```moonbit
pub(open) trait WorkerEntrypoint {
  init(@runtime.ExecutionContext, @runtime.Env) -> Self
}
```

A `WorkerEntrypoint` can expose typed RPC methods (`pub [async] fn Name::method(...)`) **and** an optional HTTP `fetch` handler (`pub fn Name::fetch(self : Name, req : @http.Request) -> @http.Response`). Both can read per-call metadata via `self.ctx.props()`:

```moonbit
// api/api.mbt
#derive(ToJson, FromJson, Eq)
pub(all) struct Order {
  id : Int32
  total : Double
}

pub struct Api {
  ctx : @runtime.ExecutionContext
  env : @runtime.Env
}

pub impl @bindings.WorkerEntrypoint for Api with init(ctx, env) {
  { ctx, env }
}

pub fn Api::place_order(self : Api, amount : Double) -> Order {
  let _ = self.env
  { id: 7, total: amount * 1.2 }
}

///| Optional HTTP fetch() handler, callable via loopback ctx.exports / ServiceFetcher.
pub fn Api::fetch(self : Api, _req : @http.Request) -> @http.Response {
  let props = self.ctx.props()
  @http.Response::text("props: " + @runtime.stringify_json(props))
}
```

Export it from the worker package and declare the export in `cloudflare.config.ts`:

```moonbit
// worker.mbt
pub using @api { type Api }
```

```ts
// cloudflare.config.ts
import { defineConfig, exports } from "cf/config";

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

From another Worker, declare a remote service binding (`bindings.worker({ worker, exportName })`) and call it through `ServiceFetcher`:

```moonbit
pub fn service(env : @runtime.Env, binding : String) -> ServiceFetcher
```

| Method | Signature |
| --- | --- |
| `ServiceFetcher::fetch` | `async (Self, String, http_method? : String, headers? : Array[(String, String)], body? : Bytes) -> FetchResponse raise @runtime.HostError` |
| `ServiceFetcher::rpc` | `async (Self, String, args? : Array[@json.Json]) -> @json.Json raise @runtime.HostError` |
| `ServiceFetcher::from_exports` | `(@runtime.ExecutionContext, String, props? : @json.Json) -> Self` (loopback `ctx.exports` binding with optional `props`) |

```ts
// caller cloudflare.config.ts
import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "gateway-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    env: {
      API: bindings.worker({ worker: "api-service", exportName: "Api" }),
    },
  },
});
```

```moonbit
// Import the shared Order type (e.g. from a shared `@api` package) in moon.pkg.
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, _ctx) {
    let svc = @bindings.service(env, "API")
    let raw = svc.rpc("place_order", args=[@json.Json::number(10.0)])
    let order : @api.Order = (@json.from_json(raw) : @api.Order)
    @http.Response::json_value(order)
  })
}
```

With `generateTypes: true`:

- **Remote service bindings** (`worker: "api-service"` pointing to another Worker) generate `AppEnv::api(self) -> @bindings.ServiceFetcher` because the remote Worker's MoonBit types are outside the current package; call `app.api().rpc("place_order", args=[...])` and decode with `@json.from_json` using a shared/imported `Order` struct.
- **Same-worker / local service bindings** (`worker` set to the current Worker's own `name`, e.g. `worker: "moonflare-cf-service-rpc"` matching `worker.name`) discover the local `WorkerEntrypoint` struct and generate a strongly typed `<Name>Client` (e.g. `ApiClient`), so `app.api().place_order(10.0)` returns `Order` directly with zero manual JSON. Always pass the actual Worker `name` (do not omit `worker` or use `"self"` in `cloudflare.config.ts`). See [examples/cf-service-rpc](../examples/cf-service-rpc) and the [Vite guide](vite.md#generated-types).

### Loopback `ctx.exports` and `AppExports`

Cloudflare's loopback `ctx.exports` lets a Worker call its **own** declared `exports` without adding a duplicate self-binding to `env` (`env.COUNTER`, `env.GREETER`, etc.). Declare the exports once in `cloudflare.config.ts`:

```ts
// cloudflare.config.ts (examples/cf-exports-props)
import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-exports-props",
    entrypoint: "./entry.mjs", // re-exports Counter and Greeter for loopback exports.*
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      FEATURE_FLAGS: bindings.json({ beta: true }),
    },
    exports: {
      Counter: exports.durableObject({ storage: "sqlite" }),
      Greeter: exports.worker(),
    },
  },
});
```

With `generateTypes: true`, `moonflare.generated.mbt` emits `AppExports::from(ctx)`:

```moonbit
pub struct AppExports {
  priv ctx : @runtime.ExecutionContext
}
pub fn AppExports::from(ctx : @runtime.ExecutionContext) -> AppExports
pub fn AppExports::counter(self : AppExports) -> CounterNamespace
pub fn AppExports::greeter(self : AppExports, props? : Json) -> GreeterClient
```

`AppExports::counter()` returns a strongly typed `<Name>Namespace` backed by `DurableObjectNamespace::from_exports(ctx, "Counter")`; `AppExports::greeter(props? : Json)` returns a `<Name>Client` backed by `ServiceFetcher::from_exports(ctx, "Greeter", props?)`. The generated `GreeterClient::fetch(...)` returns `@http.Response` when the entrypoint defines `Greeter::fetch(self, req)`, alongside typed RPC methods such as `greet(name)`:

```moonbit
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  let app_exports = AppExports::from(ctx)
  let props = Json::object(Map([("prefix", Json::string("Howdy"))]))
  let client = app_exports.greeter(props=props)
  client.fetch("http://internal/greeting")   // -> @http.Response; Greeter::fetch reads ctx.props()
  let greeting = client.greet("Moon")        // -> String ("Howdy, Moon!")
  let stub = app_exports.counter().get_by_name("alpha")
  let value = stub.increment(1)              // -> Int32 via typed DO RPC
  let flags = env.feature_flags() catch { _ => None }
  @http.Response::json(
    Json::object(
      Map([
        ("greeting", Json::string(greeting)),
        ("value", Json::number(value.to_double())),
        ("flags", match flags { Some(j) => j; None => Json::null() }),
      ]),
    ),
  )
}
```

Without codegen, call the underlying bindings directly:

```moonbit
let ns = @bindings.DurableObjectNamespace::from_exports(ctx, "Counter")
let svc = @bindings.ServiceFetcher::from_exports(
  ctx,
  "Greeter",
  props=Json::object(Map([("prefix", Json::string("Hi"))])),
)
```

See [examples/cf-exports-props](../examples/cf-exports-props) for the complete Worker, generated `AppExports`, and tests.

---

## Typed AppEnv and RPC Codegen

When you set `generateTypes: true` on either plugin, `moonflare/vite` reads your `cloudflare.config.ts` `env` block and the discovered local `DurableObject` / `WorkerEntrypoint` structs, then writes a `moonflare.generated.mbt` providing:

- **`AppEnv`** — one typed accessor per binding (snake_cased), so `@cf_sys.KVNamespace::from_env(env, "MY_KV")` becomes `app_env.my_kv()` (returning `@cf_sys.KVNamespace raise @cf_sys.CfError`), `env.var_required("API_KEY")` becomes `app_env.api_key()`, and `bindings.json(...)` becomes `app_env.feature_flags() -> Json?` via `Env::var_json("FEATURE_FLAGS")`. All platform bindings return `@cf_sys.*` types (`KVNamespace`, `D1Database`, `R2Bucket`, `Queue`, `Ai`, `Vectorize`, `Hyperdrive`, `AnalyticsEngineDataset`, `RateLimit`, `ImagesBinding`, `Workflow`, `Fetcher`, `Pipeline`, `SecretsStoreSecret`, `StreamBinding`, `Container`, `DispatchNamespace`, `SendEmail`, `WorkerLoader`) with a required `"jmorrell/cf_sys"` import; Durable Objects, services, and assets return `@bindings.*` types (`<Name>Namespace` / `<Name>Client` / `ServiceFetcher`).
- **`AppExports`** — generated from the `exports` block: `AppExports::from(ctx)` exposes `<DO>Namespace` via `DurableObjectNamespace::from_exports` and `<Svc>Client` / `ServiceFetcher::from_exports(ctx, name, props?)` for `WorkerEntrypoint` exports, with zero `env` self-binding duplication.
- **`<Name>Namespace` + `<Name>Stub`** — per local Durable Object, with strongly typed RPC methods.
- **`<Svc>Client`** — per same-worker `WorkerEntrypoint`, with `fetch` (returning `@http.Response` when the entrypoint defines `fetch`) and strongly typed RPC methods (remote service bindings return `@bindings.ServiceFetcher`).

All RPC args and returns marshal through `ToJson` / `FromJson`, so structs carry `#derive(ToJson, FromJson)` and you never write stringly-typed binding names or manual JSON. The file only rewrites on disk when content changes (no Vite watch loop), and validates required `moon.pkg` imports before writing.

Full details and examples live in the [Vite plugin guide](vite.md#generated-types).

---

## Cloudflare Workflows (`WorkflowEntrypoint`)

Cloudflare Workflows run durable, multi-step orchestration on both `js` and `wasm-gc`. Define a `pub struct`, implement `@bindings.WorkflowEntrypoint`, and define `<Name>::run(self, event, step)`; `moonflare/vite` exports it as a real `extends WorkflowEntrypoint` class (see [Vite guide](vite.md#workflowentrypoint-discovery)).

### Trait and types

```moonbit
pub(open) trait WorkflowEntrypoint {
  fn init(@runtime.ExecutionContext, @runtime.Env) -> Self
}

pub(all) struct WorkflowEvent {
  payload : @json.Json
  timestamp : String
  instance_id : String
  workflow_name : String
}
pub fn[T : @json.FromJson] WorkflowEvent::payload_as(Self) -> T raise

pub struct WorkflowStep { /* private fields */ }

pub async fn WorkflowStep::do_step(
  Self,
  name : String,
  config? : WorkflowStepConfig,
  async (WorkflowStepContext) -> @json.Json,
) -> @json.Json raise @runtime.HostError

pub async fn[T : @json.ToJson + @json.FromJson] WorkflowStep::do_step_as(
  Self,
  name : String,
  config? : WorkflowStepConfig,
  async (WorkflowStepContext) -> T,
) -> T

pub async fn WorkflowStep::sleep(
  Self,
  name : String,
  duration : String,
) -> Unit raise @runtime.HostError

pub async fn WorkflowStep::sleep_until(
  Self,
  name : String,
  timestamp_iso : String,
) -> Unit raise @runtime.HostError

pub async fn WorkflowStep::wait_for_event(
  Self,
  name : String,
  event_type : String,
  timeout? : String,
) -> WorkflowStepEvent raise @runtime.HostError

pub(all) struct WorkflowStepContext {
  step_name : String
  step_count : Int32
  attempt : Int32
}

pub(all) struct WorkflowStepConfig {
  retries_limit : Int32?
  retries_delay : String?
  retries_backoff : String?
  timeout : String?
}
pub fn WorkflowStepConfig::new(
  retries_limit? : Int32,
  retries_delay? : String,
  retries_backoff? : String,
  timeout? : String,
) -> WorkflowStepConfig

pub(all) struct WorkflowStepEvent {
  payload : @json.Json
  timestamp : String
  event_type : String
}
pub fn[T : @json.FromJson] WorkflowStepEvent::payload_as(Self) -> T raise
```

| Method | Notes |
| --- | --- |
| `WorkflowStep::do_step` | Run a named durable step; the callback receives `WorkflowStepContext` and returns `Json`. Pass `config=WorkflowStepConfig::new(...)` for retries and timeout. |
| `WorkflowStep::do_step_as` | Typed step: serializes the callback result with `ToJson` and decodes the durable result with `FromJson` (`do_step_as[T]`). |
| `WorkflowStep::sleep` | Sleep for a duration string (for example `"1 second"`). |
| `WorkflowStep::sleep_until` | Sleep until an ISO-8601 timestamp string. |
| `WorkflowStep::wait_for_event` | Wait for a named event type (optional `timeout`), returning a `WorkflowStepEvent`. |
| `WorkflowEvent::payload_as` / `WorkflowStepEvent::payload_as` | Decode `payload` into a `#derive(FromJson)` type. |

`WorkflowStepConfig::new` uses labelled optional arguments:
`WorkflowStepConfig::new(retries_limit=2, retries_delay="1 second", retries_backoff="2", timeout="30 seconds")`.

### Example (`examples/cf-workflows/worker.mbt`)

```moonbit
///|
/// A Cloudflare WorkflowEntrypoint orchestrated completely in MoonBit.
pub struct OrderWorkflow {
  ctx : @runtime.ExecutionContext
  env : @runtime.Env
}

///|
pub impl @bindings.WorkflowEntrypoint for OrderWorkflow with init(ctx, env) {
  { ctx, env }
}

///|
fn object_string_or(obj : Map[String, Json], key : String, fallback : String) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => fallback
  }
}

///|
pub async fn OrderWorkflow::run(
  self : OrderWorkflow,
  event : @bindings.WorkflowEvent,
  step : @bindings.WorkflowStep,
) -> Json raise Error {
  let _ = self
  let validated : @json.Json = step.do_step("validate-order", async fn(step_ctx) {
    let payload_obj = match event.payload {
      Object(obj) => obj
      _ => fail("order payload must be a JSON object")
    }
    let order_id = match payload_obj.get("orderId") {
      Some(String(s)) => s
      _ => fail("order payload is missing orderId")
    }
    let amount = match payload_obj.get("amount") {
      Some(Number(n, ..)) => n
      _ => fail("order payload is missing amount")
    }
    let out : Map[String, Json] = Map([])
    out.set("orderId", Json::string(order_id))
    out.set("amount", Json::number(amount))
    out.set("attempt", Json::number(step_ctx.attempt.to_double()))
    Json::object(out)
  })
  step.sleep("cooldown", "1 second")
  let approval = step.wait_for_event(
    "await-approval",
    "order-approved",
    timeout="1 minute",
  )
  let approved_by = match approval.payload {
    Object(obj) => object_string_or(obj, "approvedBy", "manager")
    _ => "manager"
  }
  let order_id = match validated {
    Object(obj) => object_string_or(obj, "orderId", "unknown")
    _ => "unknown"
  }
  step.do_step(
    "finalize-order",
    config=@bindings.WorkflowStepConfig::new(
      retries_limit=2,
      retries_delay="1 second",
    ),
    async fn(step_ctx) {
      let out : Map[String, Json] = Map([])
      out.set("orderId", Json::string(order_id))
      out.set("approvedBy", Json::string(approved_by))
      out.set("status", Json::string("completed"))
      out.set("attempt", Json::number(step_ctx.attempt.to_double()))
      Json::object(out)
    },
  )
}

///|
fn json_error(message : String, status~ : Int32 = 400) -> @http.Response {
  @http.Response::json(
    Json::object(Map([("error", Json::string(message))])),
    status~,
  )
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Post, "/orders") => {
      let payload = req.json() catch {
        @runtime.HostError(msg) =>
          return json_error("invalid JSON body: \{msg}")
      }
      let instance_id = match payload {
        Object(obj) =>
          match obj.get("id") {
            Some(String(s)) => Some(s)
            _ => None
          }
        _ => None
      }
      let wf = env.order_workflow() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.create(
        options=@cf_sys.WorkflowInstanceCreateOptions::new(
          id?=instance_id,
          params=payload,
        ),
      ) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let id = instance.id() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(Json::object(Map([("id", Json::string(id))])))
    }
    (@http.Method::Get, "/orders/status") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let wf = env.order_workflow() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.get(id) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=404)
      }
      let status = instance.status() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(status)
    }
    (@http.Method::Post, "/orders/approve") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let payload = req.json() catch {
        @runtime.HostError(msg) =>
          return json_error("invalid JSON body: \{msg}")
      }
      let wf = env.order_workflow() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.get(id) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=404)
      }
      let event = Json::object(
        Map([
          ("type", Json::string("order-approved")),
          ("payload", payload),
        ]),
      )
      instance.send_event(event) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(
        Json::object(
          Map([
            ("ok", Json::boolean(true)),
            ("id", Json::string(id)),
          ]),
        ),
      )
    }
    _ => @http.Response::not_found()
  }
}
```

### Triggering & managing instances (`@cf_sys.Workflow`)

Declare the workflow binding and export in `cloudflare.config.ts`:

```ts
import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-workflows",
    entrypoint: "./entry.mjs", // re-exports OrderWorkflow from worker.mbt
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      ORDER_WORKFLOW: bindings.workflow({
        name: "order-workflow",
        worker: "moonflare-cf-workflows",
        exportName: "OrderWorkflow",
      }),
    },
    exports: {
      OrderWorkflow: exports.workflow({ name: "order-workflow" }),
    },
  },
});
```

With `generateTypes: true`, `env.order_workflow()` returns a `@cf_sys.Workflow` (without codegen use `@cf_sys.Workflow::from_env(env, "ORDER_WORKFLOW")`). Trigger an instance with `create`:

```moonbit
let wf = env.order_workflow() catch {
  @cf_sys.CfError(msg) => return json_error(msg, status=500)
}
let instance = wf.create(
  options=@cf_sys.WorkflowInstanceCreateOptions::new(
    id?=instance_id,
    params=payload,
  ),
) catch {
  @cf_sys.CfError(msg) => return json_error(msg, status=500)
}
let id = instance.id()
```

`Workflow::create` accepts an optional `id`, `params : Json`, `retention`, and `location_hint : WorkflowInstanceLocationHint`. `wf.get(id)` returns a `@cf_sys.WorkflowInstance` supporting `id()`, `status()`, `send_event(event)`, `pause()`, `resume_()`, `restart(options?)`, `terminate(options?)`, and `delete()`. All raise `@cf_sys.CfError`. See [examples/cf-workflows](../examples/cf-workflows) for the Worker, config, and `introspectWorkflowInstance` tests.

---

## Queues

### Producer

The Queue **producer** lives in standalone `@cf_sys` (`jmorrell/cf_sys`): `@cf_sys.Queue::from_env(env, "MY_QUEUE")`.

| Method | Signature |
| --- | --- |
| `Queue::send` | `async (Self, @json.Json, options? : QueueSendOptions) -> @json.Json raise @cf_sys.CfError` |
| `Queue::send_batch` | `async (Self, @json.Json, options? : @json.Json) -> @json.Json raise @cf_sys.CfError` |
| `Queue::send_value` | `async [T : @json.ToJson] (Self, T, options? : QueueSendOptions) -> Unit raise @cf_sys.CfError` |

```moonbit
pub(all) struct QueueSendOptions {
  content_type : QueueContentType?
  delay_seconds : Double?
}
pub fn QueueSendOptions::new(
  content_type? : QueueContentType,
  delay_seconds? : Double,
) -> Self

pub(all) enum QueueContentType {
  Text
  Bytes
  Json
  V8
}
```

`send` and `send_batch` return Cloudflare's send result JSON. `send_batch` takes a JSON array of message bodies (or batch objects); `send_value` encodes a `#derive(ToJson)` struct and sends it.

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, _ctx) {
    let producer = @cf_sys.Queue::from_env(env, "MY_QUEUE")
    let body = @json.Json::object(
      Map([
        ("event", @json.Json::string("created")),
        ("id", @json.Json::number(42.0)),
      ]),
    )

    let _ = producer.send(
      body,
      options=@cf_sys.QueueSendOptions::new(
        content_type=@cf_sys.QueueContentType::Json,
        delay_seconds=30.0,
      ),
    )
    let _ = producer.send_batch(
      @json.Json::array([body, @json.Json::string("hello")]),
      options=@json.Json::object(Map([("delaySeconds", @json.Json::number(5.0))])),
    )
    producer.send_value(body)
    @http.Response::text("queued", status=202)
  })
}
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

`QueueMessage::body_as[T : @json.FromJson](Self) -> T raise` decodes a message body into a typed struct.

```moonbit
///|
pub fn register() -> Unit {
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
}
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
pub fn register() -> Unit {
  @bindings.on_scheduled(async fn(event, env, ctx) {
    let db = @cf_sys.D1Database::from_env(env, "DB")
    let _ = db
      .prepare("INSERT INTO cron_runs (cron, scheduled_at) VALUES (?, ?)")
      .bind_values([
        @json.Json::string(event.cron),
        @json.Json::number(event.scheduled_time_ms.to_double()),
      ])
      .run()

    ctx.wait_until(async fn() noraise {
      let _ = @cf_sys.KVNamespace::from_env(env, "CACHE").delete("warm") catch {
        _ => ()
      }
    })
  })
}
```

Configure cron triggers in `cloudflare.config.ts` using `cf/config`:

```ts
import { defineConfig, triggers } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-cron-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    triggers: [triggers.scheduled({ schedule: "*/5 * * * *" })],
  },
});
```

---

## Outbound `fetch`

```moonbit
pub async fn fetch(
  String,
  http_method? : String,
  headers? : Array[(String, String)],
  body? : Bytes,
  cf? : @json.Json,
  timeout_ms? : Int32,
  redirect? : String,
) -> FetchResponse raise @runtime.HostError

pub async fn fetch_stream(
  String,
  http_method? : String,
  headers? : Array[(String, String)],
  body? : Bytes,
  cf? : @json.Json,
  timeout_ms? : Int32,
  redirect? : String,
) -> StreamingFetchResponse raise @runtime.HostError
```

Defaults: `http_method="GET"`, `headers=[]`, `body=b""`. `timeout_ms` wires `AbortSignal.timeout(...)` on JS / a host timeout on Wasm; `redirect` accepts standard fetch modes (`"follow"`, `"manual"`, `"error"`). `fetch` returns the same buffered `FetchResponse` type used by Durable Object stubs.

```moonbit
///|
pub fn register() -> Unit {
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
      timeout_ms=5000,
      redirect="follow",
    )

    if resp.ok() {
      let data = resp.json()
      @http.Response::json(data, status=resp.status)
    } else {
      @http.Response::error("upstream failed: " + resp.text(), status=502)
    }
  })
}
```

`FetchResponse::json` raises `@runtime.HostError` on malformed JSON; HTTP-level non-2xx statuses are not errors — check `resp.ok()` or inspect `resp.status`.

### Streaming outbound responses (`fetch_stream`)

`fetch_stream` returns a `StreamingFetchResponse` with an unbuffered `@http.ReadableStream` body plus the final response URL and redirect state:

```moonbit
pub(all) struct StreamingFetchResponse {
  status : Int32
  url : String
  redirected : Bool
  headers : @http.Headers
  body : @http.ReadableStream
}

pub fn StreamingFetchResponse::ok(Self) -> Bool
pub fn StreamingFetchResponse::header(Self, String) -> String?
pub async fn StreamingFetchResponse::text(Self) -> String raise @runtime.HostError
pub async fn StreamingFetchResponse::bytes(Self) -> Bytes raise @runtime.HostError
pub async fn StreamingFetchResponse::json(Self) -> @json.Json raise @runtime.HostError
pub async fn StreamingFetchResponse::cancel(Self) -> Unit raise @runtime.HostError
```

Pipe the body straight through to a client response, or drain/cancel it explicitly:

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, _env, _ctx) {
    let upstream = @bindings.fetch_stream(
      "https://cdn.example.com/stream",
      timeout_ms=10_000,
      redirect="follow",
    )
    if !upstream.ok() {
      upstream.cancel()
      return @http.Response::error("upstream failed", status=502)
    }
    let headers = @http.Headers::new()
    headers.set("x-upstream-url", upstream.url)
    headers.set("x-upstream-redirected", if upstream.redirected { "1" } else { "0" })
    @http.Response::stream(upstream.body, status=upstream.status, headers=headers)
  })
}
```

Calling `text()`/`bytes()`/`json()` drains the stream into the returned value; call `cancel()` to release the body without consuming it (for example on an error status). On `js`, `.url` and `.redirected` come from the native `Response`; on `wasm-gc` they are captured from the host fetch metadata.

---

## Structured Logging

```moonbit
pub fn log_info(event : String, data? : @json.Json) -> Unit
pub fn log_warn(event : String, data? : @json.Json) -> Unit
pub fn log_error(event : String, data? : @json.Json) -> Unit
```

Emit structured log events from inside handlers on both targets. On `--target js`, `@runtime.log_info` / `log_warn` / `log_error` call `console.log` / `console.warn` / `console.error` with the event name and native JSON data; on Wasm targets they invoke the host `core.log` op with `{ "level": ..., "event": ..., "data": ... }`.

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(req, _env, _ctx) {
    @runtime.log_info(
      "request.received",
      data=@json.Json::object(
        Map([
          ("method", @json.Json::string(req.http_method.to_string())),
          ("path", @json.Json::string(req.url.pathname)),
        ]),
      ),
    )
    match req.header("authorization") {
      Some(_) => @http.Response::text("ok")
      None => {
        @runtime.log_warn("auth.missing", data=@json.Json::string(req.url.pathname))
        @http.Response::text("unauthorized", status=401)
      }
    }
  })
}
```

Use `@runtime.log_error("task.failed", data=...)` for failures; all three emit on JS, WasmGC, and linear Wasm.

---

## Full Platform Bindings

### Cache API

Cache lives in standalone `@cf_sys` (`jmorrell/cf_sys`):

```moonbit
pub fn caches() -> CacheStorage raise @cf_sys.CfError
pub fn cache() -> CacheContext raise @cf_sys.CfError

pub fn CacheStorage::default_(Self) -> Cache raise @cf_sys.CfError
pub async fn CacheStorage::open(Self, String) -> Cache raise @cf_sys.CfError
```

| Method | Signature |
| --- | --- |
| `Cache::match_url` | `async (Self, String, options? : CacheQueryOptions) -> @cf_sys.Response? raise @cf_sys.CfError` |
| `Cache::put_url` | `async (Self, String, @cf_sys.Response) -> Unit raise @cf_sys.CfError` |
| `Cache::delete_url` | `async (Self, String, options? : CacheQueryOptions) -> Bool raise @cf_sys.CfError` |
| `Cache::match_` / `put` / `delete` | Low-level request/response variants |
| `CacheContext::purge` / `invalidate` | `async (Self, CachePurgeOptions) -> @json.Json raise @cf_sys.CfError` (from `@cf_sys.cache()`) |

`CacheQueryOptions::new(ignore_method? : Bool)` and `CachePurgeOptions::new(tags? : Array[String], path_prefixes? : Array[String], purge_everything? : Bool)` are typed option structs.

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(req, _env, _ctx) {
    let cache = @cf_sys.caches().default_()
    let url = req.url.raw
    match cache.match_url(url) {
      Some(hit) => {
        let body = hit.read_bytes()
        @http.Response::bytes(body, status=hit.status().to_int())
      }
      None => {
        let resp = @cf_sys.Response::new(
          body=@cf_sys.js_from_string("miss"),
        )
        cache.put_url(url, resp)
        @http.Response::text("miss")
      }
    }
  })
}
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

Workers AI lives in standalone `@cf_sys` (`jmorrell/cf_sys`):

```moonbit
pub fn Ai::from_env[E : EnvLike](E, String) -> Ai raise @cf_sys.CfError
pub async fn Ai::run(Self, String, @json.Json, options? : @json.Json) -> @json.Json raise @cf_sys.CfError
pub async fn Ai::models(Self, params? : @json.Json) -> @json.Json raise @cf_sys.CfError
pub async fn Ai::to_markdown(Self, @json.Json, options? : @json.Json) -> @json.Json raise @cf_sys.CfError
pub fn Ai::gateway(Self, String) -> JsValue raise @cf_sys.CfError
pub fn Ai::ai_gateway_log_id(Self) -> String? raise @cf_sys.CfError
```

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, env, _ctx) {
    let ai = @cf_sys.Ai::from_env(env, "AI")
    let input = @json.Json::object(
      Map([("prompt", @json.Json::string("Write a haiku about Workers"))]),
    )
    let output = ai.run("@cf/meta/llama-3.1-8b-instruct", input)
    @http.Response::json(output)
  })
}
```

### Vectorize

```moonbit
pub fn Vectorize::from_env[E : EnvLike](E, String) -> Vectorize raise @cf_sys.CfError
```

| Method | Signature |
| --- | --- |
| `Vectorize::insert` | `async (Self, @json.Json) -> VectorizeAsyncMutation raise @cf_sys.CfError` |
| `Vectorize::upsert` | `async (Self, @json.Json) -> VectorizeAsyncMutation raise @cf_sys.CfError` |
| `Vectorize::query` | `async (Self, @json.Json, options? : VectorizeQueryOptions) -> VectorizeMatches raise @cf_sys.CfError` |
| `Vectorize::query_by_id` | `async (Self, String, options? : VectorizeQueryOptions) -> VectorizeMatches raise @cf_sys.CfError` |
| `Vectorize::get_by_ids` | `async (Self, Array[String]) -> @json.Json raise @cf_sys.CfError` |
| `Vectorize::delete_by_ids` | `async (Self, Array[String]) -> VectorizeAsyncMutation raise @cf_sys.CfError` |
| `Vectorize::describe` | `async (Self) -> @json.Json raise @cf_sys.CfError` |

Typed result and option structs:

```moonbit
pub(all) struct VectorizeMatches {
  matches : Array[VectorizeMatch]
  count : Double
}

pub(all) struct VectorizeMatch {
  values : Array[Double]?
  id : String
  namespace_ : String?
  metadata : @json.Json?
  score : Double
}

pub(all) struct VectorizeAsyncMutation {
  mutation_id : String
}

pub(all) struct VectorizeQueryOptions {
  top_k : Double?
  namespace_ : String?
  return_values : Bool?
  return_metadata : @json.Json?
  filter : @json.Json?
}
pub fn VectorizeQueryOptions::new(
  top_k? : Double,
  namespace_? : String,
  return_values? : Bool,
  return_metadata? : @json.Json,
  filter? : @json.Json,
) -> Self
```

```moonbit
let idx = @cf_sys.Vectorize::from_env(env, "VEC")
let _mut = idx.upsert(
  @json.Json::array([
    @json.Json::object(
      Map([
        ("id", Json::string("a")),
        (
          "values",
          Json::array([Json::number(0.1), Json::number(0.2), Json::number(0.3)]),
        ),
      ]),
    ),
  ]),
)
let results = idx.query(
  @json.Json::array([Json::number(0.1), Json::number(0.2), Json::number(0.3)]),
  options=@cf_sys.VectorizeQueryOptions::new(top_k=3.0, return_values=true),
)
for m in results.matches {
  let _ = (m.id, m.score)
}
```

### Hyperdrive

Hyperdrive lives in standalone `@cf_sys` and exposes synchronous getters:

```moonbit
pub fn Hyperdrive::from_env[E : EnvLike](E, String) -> Hyperdrive raise @cf_sys.CfError
pub fn Hyperdrive::connection_string(Self) -> String raise @cf_sys.CfError
pub fn Hyperdrive::host(Self) -> String raise @cf_sys.CfError
pub fn Hyperdrive::port(Self) -> Double raise @cf_sys.CfError
pub fn Hyperdrive::user(Self) -> String raise @cf_sys.CfError
pub fn Hyperdrive::password(Self) -> String raise @cf_sys.CfError
pub fn Hyperdrive::database(Self) -> String raise @cf_sys.CfError
pub fn Hyperdrive::ip(Self) -> String raise @cf_sys.CfError
pub fn Hyperdrive::connect(Self) -> JsValue raise @cf_sys.CfError
```

```moonbit
let hd = @cf_sys.Hyperdrive::from_env(env, "HYPERDRIVE")
let conn = hd.connection_string()
let host = hd.host()
let port = hd.port().to_int()
```

Use `connection_string()` with a TCP client or `@bindings.connect_tcp(host, port)`, or `connect()` for the native socket handle.

### TCP Sockets

```moonbit
pub async fn connect_tcp(
  String,
  Int32,
  secure_transport? : String,
  allow_half_open? : Bool,
) -> TcpSocket raise @runtime.HostError
```

`secure_transport` defaults to `"off"` (`"off"`, `"on"`, or `"starttls"`). Methods:

| Method | Signature |
| --- | --- |
| `TcpSocket::write` | `async (Self, Bytes) -> Unit raise @runtime.HostError` |
| `TcpSocket::read` | `async (Self) -> Bytes? raise @runtime.HostError` (`None` at EOF) |
| `TcpSocket::close` | `async (Self) -> Unit raise @runtime.HostError` |

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(_req, _env, _ctx) {
    let sock = @bindings.connect_tcp("example.com", 80)
    sock.write(
      @runtime.encode_utf8("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n"),
    )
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
}
```

### Analytics Engine

Analytics Engine lives in standalone `@cf_sys`; `write_data_point` is **synchronous** on both targets:

```moonbit
pub fn AnalyticsEngineDataset::from_env[E : EnvLike](E, String) -> AnalyticsEngineDataset raise @cf_sys.CfError
pub fn AnalyticsEngineDataset::write_data_point(
  Self,
  event? : AnalyticsEngineDataPoint,
) -> Unit raise @cf_sys.CfError

pub(all) struct AnalyticsEngineDataPoint {
  indexes : Array[@json.Json?]?
  doubles : Array[Double]?
  blobs : Array[@json.Json?]?
}
pub fn AnalyticsEngineDataPoint::new(
  indexes? : Array[@json.Json?],
  doubles? : Array[Double],
  blobs? : Array[@json.Json?],
) -> Self
```

```moonbit
let analytics = @cf_sys.AnalyticsEngineDataset::from_env(env, "ANALYTICS")
analytics.write_data_point(
  event=@cf_sys.AnalyticsEngineDataPoint::new(
    indexes=[Some(Json::string("path:/"))],
    doubles=[1.0],
    blobs=[Some(Json::string("request"))],
  ),
)
```

### Rate Limiter

Rate Limiter lives in standalone `@cf_sys` with typed `RateLimitOptions` / `RateLimitOutcome`:

```moonbit
pub fn RateLimit::from_env[E : EnvLike](E, String) -> RateLimit raise @cf_sys.CfError
pub async fn RateLimit::limit(Self, RateLimitOptions) -> RateLimitOutcome raise @cf_sys.CfError
pub async fn RateLimit::is_allowed(Self, String) -> Bool raise @cf_sys.CfError

pub(all) struct RateLimitOptions {
  key : String
  delta : Double?
}
pub fn RateLimitOptions::new(key~ : String, delta? : Double) -> Self

pub(all) struct RateLimitOutcome {
  success : Bool
}
```

`is_allowed(key)` is a pure-MoonBit extension that wraps `limit(RateLimitOptions::new(key=key))` and returns `outcome.success`.

```moonbit
///|
pub fn register() -> Unit {
  @http.on_fetch(async fn(req, env, _ctx) {
    let limiter = @cf_sys.RateLimit::from_env(env, "RL")
    let key = req.header("cf-connecting-ip").unwrap_or("anon")
    if limiter.is_allowed(key) {
      @http.Response::text("ok")
    } else {
      @http.Response::text("rate limited", status=429)
    }
  })
}
```

### Tracing

Tracing lives in standalone `@cf_sys` and works identically on JS and WasmGC:

```moonbit
pub fn tracing() -> Tracing raise @cf_sys.CfError
pub fn Tracing::start_span(Self, String) -> Span raise @cf_sys.CfError
pub fn Tracing::get_active_span(Self) -> Span? raise @cf_sys.CfError
pub fn[T] Tracing::enter_span(Self, String, (Span) -> T raise) -> T raise
pub async fn[T] Tracing::enter_span_async(Self, String, async (Span) -> T) -> T
pub fn[T] Tracing::with_active_span(Self, Span, () -> T raise) -> T raise
pub async fn[T] Tracing::with_active_span_async(Self, Span, async () -> T) -> T
```

`Span` supports `set_attribute[V : SpanAttrValue](String, V)`, `set_attributes(@json.Json)`, `update_name`, `set_status(TracingSpanStatus)`, `record_exception`, `add_link` / `add_links`, `span_context() -> TracingSpanContext`, `is_traced()`, and `end()`.

```moonbit
let tr = @cf_sys.tracing()
let span = tr.start_span("moonflare.work")
let _ = span.set_attribute("http.status_code", 200)
span.end()
```

### Images

Images lives in standalone `@cf_sys`:

```moonbit
pub fn ImagesBinding::from_env[E : EnvLike](E, String) -> ImagesBinding raise @cf_sys.CfError
pub fn ImagesBinding::input(Self, JsValue, options? : ImageInputOptions) -> ImageTransformer raise @cf_sys.CfError
pub fn ImagesBinding::text(Self, String, @json.Json) -> ImageTransformer raise @cf_sys.CfError
pub async fn ImagesBinding::info(Self, JsValue, options? : ImageInputOptions) -> @json.Json raise @cf_sys.CfError
```

`ImageTransformer` offers `transform(ImageTransform)`, `draw(JsValue, options?)`, and `async output(ImageOutputOptions) -> ImageTransformationResult` (with `content_type()`, `image(options?)`, and `response(options? : ImageTransformationResponseOptions)`). Enums include `ImageFit`, `ImageFlip`, `ImageRotate`, `ImageSegment`, `ImageOutputFormat`, and `ImageInputEncoding`. See [examples/cf-sys-demo](../examples/cf-sys-demo) for a full pipeline.

### Workflows client (`@cf_sys.Workflow`)

Triggering and managing Workflow instances lives in standalone `@cf_sys` (server-side `WorkflowEntrypoint`, `WorkflowStep`, and `WorkflowEvent` remain in `@bindings`):

```moonbit
pub fn Workflow::from_env[E : EnvLike](E, String) -> Workflow raise @cf_sys.CfError
pub async fn Workflow::create(Self, options? : WorkflowInstanceCreateOptions) -> WorkflowInstance raise @cf_sys.CfError
pub async fn Workflow::get(Self, String) -> WorkflowInstance raise @cf_sys.CfError
pub async fn Workflow::create_batch(Self, @json.Json) -> @json.Json raise @cf_sys.CfError
pub async fn Workflow::delete_batch(Self, Array[String]) -> @json.Json raise @cf_sys.CfError
```

`WorkflowInstance` supports `id()`, `status() -> InstanceStatus` (typed `status`, `error`, `output`), `send_event(@json.Json)`, `pause()`, `resume_()`, `restart(options?)`, `terminate(options?)`, and `delete()`. See [Cloudflare Workflows](#cloudflare-workflows-workflowentrypoint) above for a full example.

### Pipelines

```moonbit
pub fn Pipeline::from_env[E : EnvLike](E, String) -> Pipeline raise @cf_sys.CfError
pub async fn Pipeline::send(Self, @json.Json) -> Unit raise @cf_sys.CfError
```

### Secrets Store

```moonbit
pub fn SecretsStoreSecret::from_env[E : EnvLike](E, String) -> SecretsStoreSecret raise @cf_sys.CfError
pub async fn SecretsStoreSecret::get(Self) -> String raise @cf_sys.CfError
```

### Stream binding

```moonbit
pub fn StreamBinding::from_env[E : EnvLike](E, String) -> StreamBinding raise @cf_sys.CfError
pub async fn StreamBinding::upload(Self, String, params? : @json.Json) -> @json.Json raise @cf_sys.CfError
pub async fn StreamBinding::clip(Self, String, @json.Json) -> @json.Json raise @cf_sys.CfError
pub async fn StreamBinding::create_direct_upload(Self, @json.Json) -> @json.Json raise @cf_sys.CfError
pub fn StreamBinding::video(Self, String) -> StreamVideoHandle raise @cf_sys.CfError
```

`StreamVideoHandle` supports `id()`, `details()`, `update(@json.Json)`, `delete()`, and `generate_token(options? : @json.Json)`.

### Containers

```moonbit
pub fn Container::from_env[E : EnvLike](E, String) -> Container raise @cf_sys.CfError
// start(options?) · destroy(error?) · exec(cmd, options?) -> JsValue
// get_tcp_port(port : Double) -> Fetcher · images() -> Json
// inspect() -> Json? · monitor() · running() -> Bool
// set_inactivity_timeout(seconds : Double) · signal(signal : Double)
```

### Dispatch Namespace

```moonbit
pub fn DispatchNamespace::from_env[E : EnvLike](E, String) -> DispatchNamespace raise @cf_sys.CfError
pub fn DispatchNamespace::get(Self, String, args? : @json.Json, options? : @json.Json) -> Fetcher raise @cf_sys.CfError
```

### Send Email

```moonbit
pub fn SendEmail::from_env[E : EnvLike](E, String) -> SendEmail raise @cf_sys.CfError
pub async fn SendEmail::send(Self, @json.Json) -> @json.Json raise @cf_sys.CfError
```

### Worker Loader

```moonbit
pub fn WorkerLoader::from_env[E : EnvLike](E, String) -> WorkerLoader raise @cf_sys.CfError
pub fn WorkerLoader::get(Self, String?, JsValue) -> @json.Json raise @cf_sys.CfError
pub fn WorkerLoader::load(Self, @json.Json) -> @json.Json raise @cf_sys.CfError
```

### Crypto & Web globals

```moonbit
pub fn crypto() -> Crypto raise @cf_sys.CfError
pub fn Crypto::random_uuid(Self) -> String raise @cf_sys.CfError
pub fn Crypto::subtle(Self) -> SubtleCrypto raise @cf_sys.CfError
```

`SubtleCrypto` exposes `digest`, `encrypt`, `decrypt`, `sign`, `verify`, `generate_key`, `import_key`, `export_key`, `derive_bits`, `derive_key`, `wrap_key`, `unwrap_key`, and `timing_safe_equal`. `@cf_sys.fetch`, `@cf_sys.fetch_request`, `@cf_sys.Request`, `@cf_sys.Response`, and `@cf_sys.Headers` are also available when you want the raw Web/Workers API surface instead of MoonFlare's `@http` layer.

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
pub fn register() -> Unit {
  @bindings.on_tail(async fn(events, _env, _ctx) {
    for event in events {
      let _ = event.outcome
    }
  })
}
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
  // private fields
}
```

| Method | Signature |
| --- | --- |
| `EmailMessage::forward` | `(Self, String) -> Unit` |
| `EmailMessage::set_reject` | `(Self, String) -> Unit` |

```moonbit
///|
pub fn register() -> Unit {
  @bindings.on_email(async fn(msg, _env, _ctx) {
    msg.forward("inbox@example.com")
  })
}
```

---

## Auto-generated `@cf_sys` Bindings

`jmorrell/cf_sys` (`packages/cf_sys/`) is a **standalone** MoonBit module and the **single source of truth for all Cloudflare platform bindings**. It is auto-generated from `@cloudflare/workers-types` `.d.ts` definitions by `tools/cf-sys-gen` (`.d.ts` → IR → MoonBit for `js` + `wasm-gc` + ESM bridge), with thin pure-MoonBit ergonomic extensions in `packages/cf_sys/extensions.mbt` (`KVNamespace::get_text` / `get_json` / `get_as` / `get_bytes` / `put_text` / `put_value` / `put_bytes`, `D1PreparedStatement::bind_values` / `bind_one` / `first_as`, `D1Result::rows_as`, `R2Bucket::put_text` / `put_bytes` / `get_text` / `get_bytes`, `R2ObjectBody::read_bytes`, `Queue::send_value`, `RateLimit::is_allowed`, `Cache::match_url` / `put_url` / `delete_url`, `Request::read_bytes`, `Response::read_bytes`). It depends **only on `moonbitlang/core/json`** — **zero dependency on `jmorrell/moonflare`** — so any MoonBit library can build against Cloudflare Workers types with **no npm or Vite required**. It compiles to both `js` (zero-overhead native V8 interop) and `wasm-gc` (direct `externref` + `wasm:js-string` + a single shared Promise→CPS trampoline).

### Coverage

- **39 Cloudflare & Web interfaces:**
  - **Web / Fetch / Streams / WebSocket / Crypto:** `Headers`, `Request`, `Response`, `WebSocket`, `ReadableStream`, `WritableStream`, `Crypto`, `SubtleCrypto`, `Cache`, `CacheStorage`
  - **Cloudflare bindings:** `Tracing`, `Span`, `ImagesBinding`, `ImageTransformer`, `ImageTransformationResult`, `KVNamespace`, `CacheContext`, `Workflow`, `WorkflowInstance`, `SecretsStoreSecret`, `Pipeline`, `StreamBinding`, `StreamVideoHandle`, `R2Bucket`, `R2Object`, `R2ObjectBody`, `D1Database`, `D1PreparedStatement`, `Fetcher`, `Ai`, `Vectorize`, `Queue`, `Hyperdrive`, `AnalyticsEngineDataset`, `RateLimit`, `DispatchNamespace`, `SendEmail`, `Container`, `WorkerLoader`
- **12 auto-generated literal-union enums:** `ImageFit` (`ScaleDown`, `Contain`, `Pad`, `Squeeze`, `Cover`, `Crop`), `ImageFlip` (`H`, `V`, `Hv`), `ImageRotate` (`Deg0`, `Deg90`, `Deg180`, `Deg270`), `ImageSegment` (`Foreground`), `ImageOutputFormat` (`Jpeg`, `Png`, `Gif`, `Webp`, `Avif`, `Rgb`, `Rgba`), `ImageInputEncoding` (`Base64`), `TracingSpanStatusCode` (`Unset`, `Ok`, `Error`), `WorkflowInstanceLocationHint` (`Wnam`, `Enam`, `Sam`, `Weur`, `Eeur`, `Apac`, `ApacNe`, `ApacSe`, `Oc`, `Afr`, `Me`), `RequestInitCache`, `RequestInitEncodeResponseBody`, `ResponseInitEncodeBody`, `QueueContentType`.
- **15 typed option structs** with labelled-optional `::new(...)` constructors: `ImageTransform`, `ImageOutputOptions`, `ImageInputOptions`, `ImageTransformationResponseOptions`, `KVNamespacePutOptions`, `KVNamespaceListOptions`, `CachePurgeOptions`, `WorkflowInstanceCreateOptions`, `RequestInit`, `ResponseInit`, `CacheQueryOptions`, `VectorizeQueryOptions`, `QueueSendOptions`, `AnalyticsEngineDataPoint`, `RateLimitOptions`. (Required fields such as `ImageOutputOptions::new(format=Webp)` are labelled too.)
- **Typed result structs:** `KVNamespaceListResult` / `KVNamespaceListKey`, `D1Result` / `D1Meta` / `D1ExecResult`, `R2ListOptions`, `VectorizeMatches` / `VectorizeMatch` / `VectorizeAsyncMutation`, `RateLimitOutcome`, `InstanceStatus` (Workflow), plus `TracingSpanContext` / `TracingSpanStatus` accepted/returned by the tracing APIs.
- **Singletons & globals:** `@cf_sys.tracing() -> Tracing raise CfError` (including `start_span`, `get_active_span`, `enter_span`, `enter_span_async`, `with_active_span`, `with_active_span_async`), `@cf_sys.cache() -> CacheContext raise CfError`, `@cf_sys.crypto() -> Crypto raise CfError`, `@cf_sys.caches() -> CacheStorage raise CfError`, `@cf_sys.fetch(String, init? : RequestInit) -> Response raise CfError`, and `@cf_sys.fetch_request(Request, init? : RequestInit) -> Response raise CfError`.
- **Web constructors:** `Headers::new`, `Request::new`, `Response::new`, `Response::from_json`, and `Response::redirect`.
- **Errors & environment trait:** every generated operation raises `@cf_sys.CfError`. Environment-bound interfaces are constructed with `Type::from_env(env, "BINDING")` through `@cf_sys.EnvLike` — implemented for raw `JsValue` **and** MoonFlare's `@runtime.Env` — plus `from_js_value` / `as_js_value` for raw handles.
- **`SpanAttrValue` union trait:** `Span::set_attribute[V : SpanAttrValue](Self, String, V) -> Self raise CfError` accepts native MoonBit values directly — no `Json::string(...)` boilerplate. Impls: `Bool`, `Int32`, `Int64`, `Double`, `String`, `Array[T : @json.ToJson]`, and `@json.Json`.

### Using standalone `@cf_sys` (no MoonFlare, npm, or Vite)

A third-party library — for example a JSON-RPC package — can depend only on `jmorrell/cf_sys`:

```moonbit
// moon.mod — no jmorrell/moonflare, no npm, no Vite
import {
  "jmorrell/cf_sys@0.1.0",
}
```

```moonbit
// moon.pkg
import {
  "jmorrell/cf_sys",
  "moonbitlang/core/json",
}
```

```moonbit
///|
pub fn jsonrpc_ok(
  env : @cf_sys.JsValue, // also works with @runtime.Env via EnvLike
  result : @json.Json,
) -> @cf_sys.Response raise @cf_sys.CfError {
  let _kv = @cf_sys.KVNamespace::from_env(env, "KV")
  let headers = @cf_sys.Headers::new()
  headers.set("content-type", "application/json")
  let _ = headers
  @cf_sys.Response::from_json(
    @json.Json::object(Map([("jsonrpc", @json.Json::string("2.0")), ("result", result)])),
  )
}
```

If your library also needs the idiomatic HTTP layer, depend on `jmorrell/moonflare` and import `jmorrell/moonflare/http` — also a pure MoonBit package that needs no npm or Vite. `@cf_sys` is the canonical home for **all** Cloudflare platform bindings (Web `fetch`/`Request`/`Response`/Streams/Crypto, Tracing, Images, Cache, Workflows client, Stream, Pipelines, Secrets Store, AI, Vectorize, KV, D1, R2, Queue producer, Hyperdrive, Analytics Engine, Rate Limit, Containers, DispatchNamespace, SendEmail, Worker Loader, etc.). MoonFlare's `jmorrell/moonflare/bindings` package layers entrypoint wiring, traits, and runtime bridges on top of it (Durable Objects, `WorkerEntrypoint` / `WorkflowEntrypoint`, `on_scheduled` / `on_queue` / `on_tail` / `on_email`, WebSockets, TCP Sockets, Assets, and outbound `fetch` / `fetch_stream`).

### Example (`examples/cf-sys-demo/worker.mbt`)

```moonbit
// moon.pkg: import "jmorrell/cf_sys"
///|
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match req.url.pathname {
    "/tracing" => {
      let tr = @cf_sys.tracing()
      let span = tr.start_span("moonflare.cf_sys.demo")
      let _ = span
        .set_attribute("service.name", "moonflare")
        .set_attribute("http.status_code", 200)
        .set_attribute("cache.hit", true)
        .set_attribute("tags", ["edge", "moonbit"])
        .set_attributes(
          Json::object(
            Map([
              ("demo.count", Json::number(42.0)),
              ("demo.ok", Json::boolean(true)),
            ]),
          ),
        )
        .update_name("moonflare.cf_sys.traced")
        .set_status({
          code: @cf_sys.TracingSpanStatusCode::Ok,
          message: Some("completed"),
        })
      let is_traced = span.is_traced()
      let span_ctx = span.span_context()
      span.end()
      @http.Response::json(
        Json::object(
          Map([
            ("is_traced", Json::boolean(is_traced)),
            ("trace_id_len", Json::number(span_ctx.trace_id.length().to_double())),
            ("span_id_len", Json::number(span_ctx.span_id.length().to_double())),
          ]),
        ),
      )
    }
    "/images" => {
      let images = @cf_sys.ImagesBinding::from_env(env, "IMAGES")
      let stream = @cf_sys.js_from_string("fake-png-stream")
      let info = images.info(stream)
      let transformed = images
        .input(stream)
        .transform(
          @cf_sys.ImageTransform::new(
            width=320.0,
            fit=ScaleDown,
            rotate=Deg90,
          ),
        )
        .output(
          @cf_sys.ImageOutputOptions::new(
            format=Webp,
            quality=80.0,
          ),
        )
      let content_type = transformed.content_type()
      @http.Response::json(
        Json::object(
          Map([
            ("info", info),
            ("content_type", Json::string(content_type)),
          ]),
        ),
      )
    }
    "/cache" => {
      let result = @cf_sys.cache().purge(
        @cf_sys.CachePurgeOptions::new(
          tags=["demo-tag"],
          purge_everything=false,
        ),
      )
      @http.Response::json(result)
    }
    _ => @http.Response::not_found()
  }
}
```

KV, R2, D1, Workflows, Pipelines, Secrets Store, Stream, and Fetcher follow the same pattern — for example:

```moonbit
let kv = @cf_sys.KVNamespace::from_env(env, "DEMO_KV")
kv.put_text(
  "cfg",
  "{\"mode\":\"auto\"}",
  options=@cf_sys.KVNamespacePutOptions::new(expiration_ttl=3600.0),
)
let listed = kv.list(
  options=@cf_sys.KVNamespaceListOptions::new(prefix="g", limit=10.0),
)

let wf = @cf_sys.Workflow::from_env(env, "DEMO_WORKFLOW")
let instance = wf.create(
  options=@cf_sys.WorkflowInstanceCreateOptions::new(
    id="wf-1",
    params=Json::object(Map([("n", Json::number(1.0))])),
  ),
)
let status = instance.status()
```

See [examples/cf-sys-demo](../examples/cf-sys-demo) for route tests covering tracing, KV, images, cache, workflows, secrets, pipelines, R2, D1, fetchers, web globals, crypto, caches, AI, Vectorize, queues, Hyperdrive, analytics, rate limit, dispatch, email, containers, and worker loading.

---

## Testing with `TestEnv`

`jmorrell/moonflare/testing` (`packages/moonflare/testing`) provides slim pure-MoonBit in-memory test doubles that run identically on **JS, WasmGC, and Wasm** under `moon test`. `TestEnv` is focused on **HTTP handlers, routers, `Env` vars, `fetch` mocks, and Durable Object storage / SQLite / alarms**; real Cloudflare platform bindings (KV, D1, R2, Queues, Cache, Workflows, Tracing, etc.) live in `@cf_sys` and are tested directly in `workerd` via `@cloudflare/vitest-plugin` (`examples/*`). See [docs/testing.md](testing.md) for the real `workerd` testing setup.

### Building a `TestEnv`

```moonbit
pub fn TestEnv::new() -> TestEnv
```

Every `with_*` method returns `Self` so they chain:

| Method | Signature |
| --- | --- |
| `TestEnv::with_var` | `(Self, String, String) -> TestEnv` |
| `TestEnv::with_fetch_mock` | `(Self, (String, String, Array[(String, String)], Bytes) -> (Int32, Array[(String, String)], Bytes)) -> TestEnv` |
| `TestEnv::with_do_storage` | `(Self, String) -> TestEnv` |
| `TestEnv::with_sql_rows` | `(Self, String, Array[@json.Json]) -> TestEnv` |
| `TestEnv::with_sql_handler` | `(Self, (String, Array[@json.Json]) -> Array[@json.Json]) -> TestEnv` |

Seed and inspect Durable Object state with `do_context`, `do_storage_put` / `do_storage_get` / `do_storage_list` / `do_storage_delete` / `do_storage_delete_all`, `do_alarm_set` / `do_alarm_get` / `do_alarm_delete`, and `sql_exec`:

| Helper | Signature |
| --- | --- |
| `TestEnv::do_context` | `(Self, @runtime.Env, String, class_name? : String, do_name? : String?) -> @bindings.DurableObjectContext` |
| `TestEnv::do_storage_put` | `(Self, String, String, @json.Json) -> Unit` |
| `TestEnv::do_storage_get` | `(Self, String, String) -> @json.Json?` |
| `TestEnv::do_storage_list` | `(Self, String, prefix? : String, limit? : Int32) -> Array[(String, @json.Json)]` |
| `TestEnv::do_storage_delete` | `(Self, String, String) -> Bool` |
| `TestEnv::do_storage_delete_all` | `(Self, String) -> Unit` |
| `TestEnv::do_alarm_set` | `(Self, String, Int64) -> Unit` |
| `TestEnv::do_alarm_get` | `(Self, String) -> Int64?` |
| `TestEnv::do_alarm_delete` | `(Self, String) -> Unit` |
| `TestEnv::sql_exec` | `(Self, String, String, Array[@json.Json]) -> Array[@json.Json] raise @runtime.HostError` |

### Driving Worker code

| Method | Signature |
| --- | --- |
| `TestEnv::run` | `(Self, async (@runtime.Env, @runtime.ExecutionContext) -> Unit) -> Unit raise` |
| `TestEnv::run_async` | `async (Self, async (@runtime.Env, @runtime.ExecutionContext) -> Unit) -> Unit` |
| `TestEnv::dispatch_request` | `(Self, async (@http.Request, @runtime.Env, @runtime.ExecutionContext) -> @http.Response, @http.Request) -> @http.Response raise` |

`run` drives the async block to completion synchronously (and fails loudly if genuinely async work suspends); `run_async` awaits for real inside `async test` blocks. `dispatch_request` wraps a fetch handler and returns its `Response`.

### Request builders

```moonbit
pub fn test_request(
  String,
  http_method? : String,
  headers? : Array[(String, String)],
  body? : Bytes,
) -> @http.Request

pub fn test_json_request(
  String,
  @json.Json,
  http_method? : String,
  headers? : Array[(String, String)],
) -> @http.Request
```

### Example

```moonbit
///|
test "handler greets by name" {
  let env = @testing.TestEnv::new().with_var("GREETING", "hello")
  let req = @testing.test_request("https://example.com/?name=Ada")
  let resp = env.dispatch_request(async fn(req, env, _ctx) {
    let name = req.query("name").unwrap_or("World")
    @http.Response::text(env.var_required("GREETING") + ", " + name)
  }, req)
  inspect(resp.body_text(), content="hello, Ada")
}
```

For a Durable Object test, combine `with_do_storage` with `do_context` and the `do_storage_*` / `do_alarm_*` helpers; for a binding integration test (KV, D1, R2, Queues, Cache, Workflows, Tracing, etc.), use `@cloudflare/vitest-plugin` in `workerd` as described in [docs/testing.md](testing.md).

This test runs unchanged under `moon test --target js`, `--target wasm-gc`, and `--target wasm`.

---

## Low-level runtime helpers

Useful when testing Workers or writing custom dispatch code. Note that MoonFlare's JS backend talks directly to V8 Promises and native bindings, while the Wasm / WasmGC backend uses the host-call bridge (`packages/moonflare/runtime/async_bridge.mbt` is gated to `["wasm", "wasm-gc"]`):

| API | Signature | Targets | Purpose |
| --- | --- | --- | --- |
| `@runtime.now_ms` | `() -> Int64` | Both (`js`, `wasm-gc`) | Wall-clock Unix timestamp in milliseconds (`Date.now()`) |
| `@runtime.sleep_ms` | `async (Int32) -> Unit raise HostError` | Both (`js`, `wasm-gc`) | Async timer delay in milliseconds (`setTimeout`) |
| `@runtime.run_async_for_test` | `(async () -> Unit noraise) -> Unit` | Both (`js`, `wasm-gc`) | Drive async test code on both targets |
| `@runtime.spawn_background` | `(async () -> Unit) -> Unit` | All (`js`, `wasm-gc`, `wasm`) | Spawn a detached async task (used by streaming/SSE) |
| `@runtime.encode_utf8` / `decode_utf8_lossy` | `(String) -> Bytes` / `(Bytes) -> String` | All (`js`, `wasm-gc`, `wasm`) | UTF-8 codecs (native `TextEncoder`/`TextDecoder` on JS) |
| `@runtime.parse_json` / `stringify_json` | `(String) -> @json.Json raise HostError` / `(@json.Json) -> String` | All (`js`, `wasm-gc`, `wasm`) | JSON codecs (native V8 `JSON` on JS) |
| `@runtime.parse_int` | `(String) -> Int32?` | All (`js`, `wasm-gc`, `wasm`) | Strict decimal `Int32` parser |
| `@runtime.dispatch` | `(Int32, Int32) -> Unit` | All (no-op on `js`) | Universal event dispatch entrypoint (Wasm host bridge) |
| `@runtime.resolve` | `(Int32, Int32) -> Unit` | All (no-op on `js`) | Resume a suspended host call (Wasm host bridge) |
| `@runtime.HostError` | `HostError(String)` | All (`js`, `wasm-gc`, `wasm`) | Error type raised by host operations |
| `@runtime.host_call` | `async (String, @json.Json, body? : Bytes) -> HostResponse raise HostError` | Wasm / WasmGC only | Invoke a host opcode with JSON metadata and raw body |
| `@runtime.host_call_raw` | `async (String, String, Bytes) -> HostResponse raise HostError` | Wasm / WasmGC only | Same, with pre-serialized metadata |
| `@runtime.set_mock_host` / `exchange_mock_host` | `((String, String, Bytes) -> Result[HostResponse, String])? -> ...` | Wasm / WasmGC only | Low-level mock host (prefer `@testing.TestEnv` for all-target tests) |
| `@runtime.reset_runtime_for_test` | `() -> Unit` | Wasm / WasmGC only | Clear pending Wasm bridge calls and mock host |
| `@runtime.pending_call_count` | `() -> Int32` | Wasm / WasmGC only | Assert no leaked suspended Wasm bridge calls |
| `@runtime.await_js` / `run_js_promise` | `async (JsAny) -> JsAny raise HostError` / `(async () -> JsAny) -> JsAny` | JS only | Direct JS `Promise` interop on `--target js` |
| `@runtime.Env::from_js` / `raw_js` / `js_binding` | `(JsAny) -> Env` / `(Self) -> JsAny` / `(Self, String) -> JsAny raise HostError` | JS only | Direct V8 `env` interop on `--target js` |
