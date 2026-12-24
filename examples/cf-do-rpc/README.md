# MoonFlare Multi-Package Durable Object + Workers RPC Example

This example demonstrates idiomatic struct-based Durable Objects in MoonBit with real Cloudflare Workers RPC methods — working identically across **`js`**, **`wasm-gc`**, and **`wasm`**.

## Structure

- [`counter/counter.mbt`](./counter/counter.mbt) — defines `pub struct Counter` in its own MoonBit package implementing `@bindings.DurableObject` (`init` + `alarm`) plus RPC methods (`increment`, `get_count`, `get_stats`).
- [`src/worker.mbt`](./src/worker.mbt) — re-exports `Counter` via `pub using @counter { type Counter }` and handles HTTP requests with a typed `AppEnv` (`AppEnv::counter() -> CounterNamespace`, `CounterStub::increment/get_count/get_stats`) and `@router.Router` inside `pub async fn fetch(req, env, ctx)`. No `register()` or `mf_init()` boilerplate.
- [`src/moonflare.generated.mbt`](./src/moonflare.generated.mbt) — generated typed `AppEnv`, `CounterNamespace`, and `CounterStub` produced from `cloudflare.config.ts`.
- [`cloudflare.config.ts`](./cloudflare.config.ts) — declares the `COUNTER` Durable Object binding and SQLite-backed `Counter` export.
- [`vite.config.ts`](./vite.config.ts) — wires the split plugins `moonflareJs()` (`moonflare/vite/js`) and `moonflareWasm()` (`moonflare/vite/wasm`) alongside `cloudflare()`, automatically discovering `Counter`, its RPC methods, and `alarm()`.

## Commands

```bash
cf dev                                # local workerd + .mbt hot reload
cf build                              # native JS target (default)
MOONFLARE_TARGET=wasm-gc cf build     # WasmGC with wasm:js-string builtins
MOONFLARE_TARGET=wasm cf build        # linear-memory Wasm
cf deploy --dry-run
```
