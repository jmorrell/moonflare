# MoonFlare Multi-Package Durable Object + Workers RPC Example

This example demonstrates idiomatic struct-based Durable Objects in MoonBit with real Cloudflare Workers RPC methods — working identically across **`js`**, **`wasm-gc`**, and **`wasm`**.

## Structure

- [`counter/counter.mbt`](./counter/counter.mbt) — defines `pub struct Counter` in its own MoonBit package implementing `@bindings.DurableObject` (`init` + `alarm`) plus RPC methods (`increment`, `get_count`, `get_stats`).
- [`worker.mbt`](./worker.mbt) — re-exports `Counter` via `pub using @counter { type Counter }` and handles HTTP requests with a plain `let app = build_router()` inside `pub async fn fetch(req, env, ctx)`. No `register()` or `mf_init()` boilerplate.
- [`cloudflare.config.ts`](./cloudflare.config.ts) — declares the `COUNTER` Durable Object binding and SQLite-backed `Counter` export.
- [`vite.config.ts`](./vite.config.ts) — wires `moonflare()` + `cloudflare()`; `moonflare/vite` automatically discovers `Counter`, its RPC methods, and `alarm()`.

## Commands

```bash
cf dev                                # local workerd + .mbt hot reload
cf build                              # native JS target (default)
MOONFLARE_TARGET=wasm-gc cf build     # WasmGC with wasm:js-string builtins
MOONFLARE_TARGET=wasm cf build        # linear-memory Wasm
cf deploy --dry-run
```
