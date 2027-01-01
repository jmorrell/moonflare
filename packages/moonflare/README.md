# `jmorrell/moonflare`

Write Cloudflare Workers in MoonBit targeting JavaScript on V8 (`supported_targets = "js"`).

Packages (strict linear acyclic DAG):

- `jmorrell/moonflare/cf` (`@cf`, pure auto-re-export of `jmorrell/cf_sys`, including `StructuredValue`)
- `jmorrell/moonflare/http` (`@http`, depends only on `jmorrell/cf_sys`: unified `Request`, `Response`, `Headers`, `&ToHeaders`, auto-escaping `Html <+`, `Url`, `Method`, `TypedKey`, unified `ReadableStream`, SSE, Cookies, native V8 `FormData`, `Cors`, WebSockets (`WebSocket`, `WebSocketPair`, `WebSocketMessage`, `websocket_upgrade_response`), and unified outbound `fetch(&FetchInput, ...)`)
- `jmorrell/moonflare/workers` (`@workers`, everything in `cloudflare:workers` + runtime utilities: `Env`, `ExecutionContext`, `on_fetch` / `on_scheduled` / `on_queue` / `on_tail` / `on_email`, Durable Objects + SQLite/SyncKv/WS Hibernation/`DurableObjectConfig::retryable`, `WorkerEntrypoint`, `WorkflowEntrypoint` + `NonRetryableError`, `PipelineTransformationEntrypoint`, unified `&@http.FetchInput` on `DurableObjectStub::fetch` and `ServiceFetcher::fetch`, TCP Sockets, structured logging, timers, and re-exports of `tracing`, `cache`, `wait_until`, `env`, `exports`, `CfError`, `SqlQuery`, `SqlValue`, `StructuredValue`)
- `jmorrell/moonflare/router` (`@router`, optional async HTTP router with `:params`, `*wildcards`, `mount`, middleware, `TypedKey` locals, and OTel span route tracing)
- `jmorrell/moonflare/testing` (`@testing`, pure-MoonBit in-memory `TestEnv` doubles for `moon test`)

Workers import `"jmorrell/moonflare/cf"` (`@cf`) with a single `"jmorrell/moonflare@0.1.0"` dependency in `moon.mod`. Standalone third-party MoonBit libraries can depend directly on `jmorrell/cf_sys` with zero MoonFlare dependency and identical types.
