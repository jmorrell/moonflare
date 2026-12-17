# MoonFlare Streaming, SSE, Forms, Cookies & `request.cf`

Demonstrates streaming HTTP primitives in MoonBit on Cloudflare Workers (`js` and `wasm-gc`):

- `GET /sse?count=3&pad=0` — Server-Sent Events via `@http.Response::sse` (`event: tick`, `id: 1..N`, `data: {"n":...}`), bounded to `1 <= count <= 1000` and `0 <= pad <= 65536`.
- `GET /sse-status` — Reports `{ sent, aborted }` from the latest SSE stream to observe backpressure and early cancellation.
- `POST /echo-stream` — Streaming request-to-response passthrough via `req.body_stream()` + `@http.Response::stream`.
- `GET /chunks` — Manual chunked response via `@http.create_stream_pair()`.
- `POST /form` — `multipart/form-data` and `application/x-www-form-urlencoded` parsing via `req.form_data()` (returns HTTP `400` on malformed or unsupported bodies).
- `GET /cookies` — Cookie parsing (`@http.parse_cookies`) reporting readable `demo_pref` and boolean `has_demo_session` (never reflecting HttpOnly cookie values), and setting `demo_token` (`HttpOnly; Secure; SameSite=Lax; Path=/`) plus non-sensitive `demo_pref` (`Secure; SameSite=Lax; Path=/`) via `@http.Response::with_cookie`.
- `GET /cf` — Cloudflare request metadata (`req.cf()`).

## Build

```bash
cf build                                # native JS (moonflare/vite/js)
MOONFLARE_TARGET=wasm-gc cf build       # WasmGC (moonflare/vite/wasm)
```
