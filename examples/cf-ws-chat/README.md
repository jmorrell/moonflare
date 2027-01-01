# MoonFlare WebSocket Chat (Durable Object Hibernation API)

Demonstrates Cloudflare's WebSocket Hibernation API + typed Durable Object RPC in MoonBit using unified `@http.Request` / `@http.Response`:

- `GET /room/<name>` (with `Upgrade: websocket`, optional `?user=alice`) — validates `Upgrade: websocket` (returning HTTP `426 Upgrade Required` otherwise) and forwards the 101 WebSocket upgrade to the `ChatRoom` Durable Object via typed `env.rooms().get_by_name(name).fetch_request(req)`.
- `ChatRoom` (`pub impl @bindings.DurableObject` with `fetch(self, req : @http.Request) -> @http.Response`) accepts sockets with `ctx.accept_websocket(server, tags=[user])` (enforcing Cloudflare's 256-character tag limit), stores typed metadata via `server.serialize_attachment_value(...)`, returns `@bindings.websocket_upgrade_response(client)`, restores sender identity across hibernation via `ws.deserialize_attachment_as()` and `ctx.get_tags(ws)` when broadcasting in `web_socket_message`, and completes close handshakes cleanly via `web_socket_close`.
- `GET /room/<name>/stats` — invokes typed DO RPC `ChatRoomStub::get_connection_count()` and `ChatRoomStub::get_users()` via generated `AppEnv`, returning `{ room, connections, users }`.

## Build

```bash
cf dev
cf build
```
