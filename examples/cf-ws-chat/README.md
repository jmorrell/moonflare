# MoonFlare WebSocket Chat (Durable Object Hibernation API)

Demonstrates Cloudflare's WebSocket Hibernation API + typed Durable Object RPC in MoonBit on both `js` and `wasm-gc`:

- `GET /room/<name>` (with `Upgrade: websocket`, optional `?user=alice`) — forwards the 101 WebSocket upgrade to the `ChatRoom` Durable Object via `stub.fetch_http(...)`.
- `ChatRoom` (`pub impl @bindings.DurableObject`) accepts sockets with `ctx.accept_websocket(server, tags=[user])`, stores JSON attachment metadata via `server.serialize_attachment(...)`, broadcasts incoming messages via `web_socket_message`, and completes close handshakes cleanly via `web_socket_close`.
- `GET /room/<name>/stats` — invokes typed DO RPC `ChatRoomStub::get_connection_count()` via generated `AppEnv`.

## Build

```bash
cf build                                # native JS (moonflare/vite/js)
MOONFLARE_TARGET=wasm-gc cf build       # WasmGC (moonflare/vite/wasm)
```
