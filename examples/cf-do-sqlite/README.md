# MoonFlare SQLite Durable Object Example

A per-board notes API backed by Cloudflare Durable Objects' built-in **SQLite storage** (`ctx.storage.sql.exec(...)` & `ctx.storage.sql.database_size()`), compiling the same MoonBit source to **`js`**, **`wasm-gc`**, and **`wasm`**.

## Files

- [`notes/notes.mbt`](./notes/notes.mbt) — `pub struct Notes` with `async fn Notes::new(ctx)` initializing the SQLite schema (`CREATE TABLE IF NOT EXISTS notes ...`) and typed Workers RPC methods (`create_note`, `list_notes`, `toggle_note`, `delete_note`, `stats`).
- [`worker.mbt`](./worker.mbt) — re-exports `Notes` via `pub using @notes { type Notes }` and exposes REST routes over `@router.Router`.
- [`cloudflare.config.ts`](./cloudflare.config.ts) — configures the SQLite-backed `Notes` Durable Object export and `NOTES` binding.

## Commands

```bash
cf dev
cf build                              # native JS (default)
MOONFLARE_TARGET=wasm-gc cf build     # WasmGC with wasm:js-string builtins
MOONFLARE_TARGET=wasm cf build        # linear-memory Wasm
```
