# MoonFlare WebSocket Chat (Durable Object Hibernation API)

Demonstrates Cloudflare's WebSocket Hibernation API + typed Durable Object RPC in MoonBit on both `js` and `wasm-gc`:

- `GET /room/<name>` (with `Upgrade: websocket`, optional `?user=alice`) — validates `Upgrade: websocket` (returning HTTP `426 Upgrade Required` otherwise) and forwards the 101 WebSocket upgrade to the `ChatRoom` Durable Object via typed `env.rooms().get_by_name(name).fetch_http(...)`.
- `ChatRoom` (`pub impl @bindings.DurableObject`) accepts sockets with `ctx.accept_websocket(server, tags=[user])` (enforcing Cloudflare's 256-character tag limit), stores JSON attachment metadata via `server.serialize_attachment(...)`, restores sender identity across hibernation via `ws.deserialize_attachment()` and `ctx.get_tags(ws)` when broadcasting in `web_socket_message`, and completes close handshakes cleanly via `web_socket_close`.
- `GET /room/<name>/stats` — invokes typed DO RPC `ChatRoomStub::get_connection_count()` and `ChatRoomStub::get_users()` via generated `AppEnv`, returning `{ room, connections, users }`.

## Build

```bash
cf build                                # native JS (moonflare/vite/js)
MOONFLARE_TARGET=wasm-gc cf build       # WasmGC (moonflare/vite/wasm)
```
