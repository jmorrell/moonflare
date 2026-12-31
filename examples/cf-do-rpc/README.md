# MoonFlare Multi-Package Durable Object + Workers RPC Example

This example demonstrates idiomatic struct-based Durable Objects in MoonBit with real Cloudflare Workers RPC methods, alarms, and compiler-checked `configure(cfg)` retryable hints.

## Structure

- [`counter/counter.mbt`](./counter/counter.mbt) — defines `pub struct Counter` in its own MoonBit package implementing `@bindings.DurableObject` (`init`, `alarm`, `configure`) plus RPC methods (`increment`, `get_count`, `get_stats`).
- [`src/worker.mbt`](./src/worker.mbt) — re-exports `Counter` via `pub using @counter { type Counter }` and handles HTTP requests with a typed `AppEnv` (`AppEnv::counter() -> CounterNamespace`, `CounterStub::increment/get_count/get_stats`) and `@router.Router` inside `pub async fn fetch(req, env, ctx)`. No `register()` or `mf_init()` boilerplate.
- [`src/moonflare.generated.mbt`](./src/moonflare.generated.mbt) — generated typed `AppEnv`, `CounterNamespace`, `CounterStub`, and `AppExports` produced from `cloudflare.config.ts`.
- [`cloudflare.config.ts`](./cloudflare.config.ts) — declares the `COUNTER` Durable Object binding and SQLite-backed `Counter` export.
- [`vite.config.ts`](./vite.config.ts) — registers `moonflare()` (`moonflare/vite`) alongside `cloudflare()`, automatically discovering `Counter`, its RPC methods, `configure(cfg)` retryable methods, and `alarm()`.

## Commands

```bash
cf dev                # local workerd + .mbt hot reload
cf build              # native JS production bundle
cf deploy --dry-run
```
