# Magpie Cookbook (Compile-Checked API Recipes)

Real-world MoonFlare recipes modeled on Magpie's Cloudflare Workers architecture, compiled and type-checked directly by `moon check --deny-warn --target js` and exercised by `moon test --target js --deny-warn`.

## Modules

- [`router_api.mbt`](./router_api.mbt) — `@router.Router`, `@http.Cors`, auth middleware with `@http.TypedKey`, `&@http.ToHeaders`, V8 `Request::form_data()`, Durable Object & `WorkerEntrypoint` `fetch_request`, outbound `@bindings.fetch` with `@cf.RequestInitCfProperties`, and incoming `@cf.IncomingRequestCfProperties`.
- [`reader_html.mbt`](./reader_html.mbt) — Magpie article reader page built with `@http.Html <+` (auto-escaping, `Html::safe_url`, `Option`/`Array`/`Html` `ToHtml` composition, explicit `Html::raw`, `doc.to_response`).
- [`user_archive_do.mbt`](./user_archive_do.mbt) — Per-user SQLite Durable Object (`@http.Request` → `@http.Response`, `SqlQuery <+` with `write_in` + `append` + `Option[T]` decoding, `SyncKvStorage`, `transaction_sync`, `block_concurrency_while`, `configure(cfg)` / `cfg.retryable(...)`, `alarm`, WebSocket Hibernation with lossless `StructuredValue` attachments).
- [`storage_and_data.mbt`](./storage_and_data.mbt) — D1 (`SqlQuery <+`, `query_as`, `first_as`, `run_query`, `bind_params`, `batch`), R2 (`put_stream`, `put_value`, `get_conditional` / `R2GetResult` 304 ETag handling, `get_as`, `list`, `delete_keys`), KV (`put_value`, `get_with_metadata_as`), Cache (`match_url`, `put_url`, `@cf.cache().purge`), and Hyperdrive.
- [`async_pipelines.mbt`](./async_pipelines.mbt) — Cloudflare Workflows (`WorkflowEntrypoint`, `do_step_as`, `sleep`, `wait_for_event`, `NonRetryableError`), Queues (`send_value`, `send_batch_values`, consumer `ack`/`retry`/`ack_all`), Workers AI (`run_as`, `run_bytes`), Vectorize (`upsert_vectors`, `query_vector`), `WorkerEntrypoint` (`ResizeImage`, `CachedSession`, `on_service_rpc`), Tracing (`start_active_span_async`), typed `TailEvent`, `RateLimit::is_allowed`, `EmailMessage::new` + `SendEmail`, lazy inbound `EmailMessage` (`header`, `set_reject`, multi-recipient `forward`, `raw_bytes`), retryable/overloaded `@cf.CfError` handling, and raw `@cf` callbacks / `Unknown(String)` enum matching.
- [`cookbook_wbtest.mbt`](./cookbook_wbtest.mbt) — Whitebox unit tests verifying HTML escaping/URL safety, Router middleware + CORS, and raw `@cf` callbacks under `moon test --target js --deny-warn`.

## Verify

```bash
moon check --deny-warn --target js
moon test --target js --deny-warn
```
