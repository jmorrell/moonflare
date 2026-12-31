# MoonFlare SQLite Durable Object Example

A per-board notes API backed by Cloudflare Durable Objects' built-in **SQLite storage** (`ctx.storage.sql.exec_query(...)` with `SqlQuery <+`, `transaction_sync`, `SyncKvStorage`, and `ctx.storage.sql.database_size()`).

## Files

- [`notes/notes.mbt`](./notes/notes.mbt) — strongly-typed `Note` (`#derive(ToJson, FromJson, Eq)`) and `pub struct Notes` implementing `@bindings.DurableObject` (`init` runs atomic schema migrations inside `ctx.storage.transaction_sync` tracked in `ctx.storage.kv`) plus typed Workers RPC methods (`create_note`, `list_notes`, `find_note`, `all_notes`, `toggle_note`, `delete_note`, `create_pair_atomic`, `stats`) built with parameterized `@bindings.SqlQuery <+` queries and bounded `limit`/`offset` pagination.
- [`src/worker.mbt`](./src/worker.mbt) — re-exports `Notes` via `pub using @notes { type Notes }` and exposes REST routes over `@router.Router` using generated typed `AppEnv` (`GET /boards/:board/notes?limit=&offset=`, `GET /boards/:board/notes/:id`, `GET /boards/:board/notes-typed?limit=&offset=`, `POST /boards/:board/notes`, `POST /boards/:board/notes/:id/toggle`, `DELETE /boards/:board/notes/:id`, `GET /boards/:board/stats`).
- [`src/moonflare.generated.mbt`](./src/moonflare.generated.mbt) — generated typed `AppEnv`, `NotesNamespace`, and `NotesStub`.
- [`cloudflare.config.ts`](./cloudflare.config.ts) — configures the SQLite-backed `Notes` Durable Object export and `NOTES` binding.
- [`vite.config.ts`](./vite.config.ts) — registers `moonflare()` (`moonflare/vite`) alongside `cloudflare()`.

## Commands

```bash
cf dev
cf build
```
