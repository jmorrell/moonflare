# MoonFlare Streaming, SSE, Forms, Cookies & `request.cf`

Demonstrates streaming HTTP primitives in MoonBit on Cloudflare Workers (`js` and `wasm-gc`):

- `GET /sse?count=3` — Server-Sent Events via `@http.Response::sse` (`event: tick`, `id: 1..N`, `data: {"n":...}`).
- `POST /echo-stream` — Streaming request-to-response passthrough via `req.body_stream()` + `@http.Response::stream`.
- `GET /chunks` — Manual chunked response via `@http.create_stream_pair()`.
- `POST /form` — `multipart/form-data` and `application/x-www-form-urlencoded` parsing via `req.form_data()`.
- `GET /cookies` — Cookie parsing (`@http.parse_cookies`) and multiple `Set-Cookie` headers (`@http.Response::with_cookie`).
- `GET /cf` — Cloudflare request metadata (`req.cf()`).

## Build

```bash
cf build                                # native JS (moonflare/vite/js)
MOONFLARE_TARGET=wasm-gc cf build       # WasmGC (moonflare/vite/wasm)
```
