# `jmorrell/moonflare`

Write Cloudflare Workers in MoonBit targeting JavaScript on V8 (`supported_targets = "js"`).

Packages:

- `jmorrell/moonflare/cf` (`@cf`, auto-re-exports `jmorrell/cf_sys` plus `TypedBox` / `TypedKey`)
- `jmorrell/moonflare/runtime` (CPS async runtime, `Env`, `ExecutionContext`, structured logging, timers)
- `jmorrell/moonflare/http` (unified `Request`, `Response`, `Headers`, `&ToHeaders`, auto-escaping `Html <+`, `Url`, `Method`, `ReadableStream`, SSE, Cookies, native V8 `FormData`, `CfProperties`, `Cors`)
- `jmorrell/moonflare/router` (optional async HTTP router with `:params`, `*wildcards`, `mount`, middleware, `TypedKey` locals, and OTel span route tracing)
- `jmorrell/moonflare/bindings` (Durable Objects + SQLite/SyncKv/WS Hibernation/`DurableObjectConfig::retryable`, `WorkerEntrypoint`, `WorkflowEntrypoint` + `NonRetryableError`, `PipelineTransformationEntrypoint`, `on_scheduled`/`queue`/`tail`/`email`, WebSockets, TCP Sockets, outbound `fetch` / `fetch_request`, lossless `StructuredValue`)
- `jmorrell/moonflare/testing` (pure-MoonBit in-memory `TestEnv` doubles for `moon test`)

Workers import `"jmorrell/moonflare/cf"` (`@cf`) with a single `"jmorrell/moonflare@0.1.0"` dependency in `moon.mod`. Standalone third-party MoonBit libraries can depend directly on `jmorrell/cf_sys` with zero MoonFlare dependency and identical types.
