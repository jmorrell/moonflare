# `jmorrell/cf_sys`

Standalone, auto-generated Cloudflare Workers binding types for MoonBit (`supported_targets = "js"`).

- Direct V8 JS interop generated from `@cloudflare/workers-types` + `@cloudflare/config`: **98 interfaces (532 methods/getters)**, **43 enums** (with `Unknown(String)` / `Other(String)` forward-compatible fallbacks), **81 data structs** (including partial `IncomingRequestCfProperties`), **63 option structs**, and native JS callbacks (`Headers::for_each`, `Tracing::start_active_span_async`, etc.).
- Includes shared parameterized SQLite builder `SqlQuery <+` (`sql.mbt`: `ToSqlValue`, `write_in`, `append`, unified `NULL` → `Option[T]` decoding, safe IEEE-754 `Int64` bounds) and ergonomic helpers (`extensions.mbt`) for KV, D1, R2 (`get_object`, `get_conditional` / `R2GetResult`, `put_stream`), Queue, AI (`run_json`, `run_as`, `run_bytes`), Vectorize, Cache, RateLimit, and Email.
- Depends only on `moonbitlang/core/{json,string}` — zero dependency on `jmorrell/moonflare`.
- Implement `@cf_sys.EnvLike` for your own environment type to use `Type::from_env(env, "BINDING")`.
