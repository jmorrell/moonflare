///|
/// A Durable Object implementing Cloudflare's WebSocket Hibernation API: the
/// server-side WebSocket is accepted (tagged) and never read synchronously —
/// incoming messages are delivered via `web_socket_message`, disconnects via
/// `web_socket_close`.
pub struct ChatRoom {
  ctx : @bindings.DurableObjectContext
}

///|
pub impl @bindings.DurableObject for ChatRoom with init(ctx, _env) {
  { ctx, }
}

///|
fn extract_user(raw_url : String) -> String {
  match raw_url.split_once("?") {
    Some((_, query)) => {
      for part in query.split("&") {
        let seg = part.to_owned()
        match seg.split_once("=") {
          Some((k, v)) =>
            if k.to_owned() == "user" {
              let val = v.to_owned()
              if val.length() > 0 {
                return val
              }
            }
          None => ()
        }
      }
      "user"
    }
    None => "user"
  }
}

///|
/// Upgrade an incoming HTTP request into a hibernating WebSocket connection.
pub impl @bindings.DurableObject for ChatRoom with fetch(self, req) {
  let user = extract_user(req.url)
  let (client, server) = @bindings.WebSocketPair::new()
  self.ctx.accept_websocket(server, tags=[user])
  server.serialize_attachment(
    Json::object(
      Map([("user", Json::string(user)), ("joined", Json::boolean(true))]),
    ),
  )
  @bindings.DurableObjectResponse::websocket_upgrade(client)
}

///|
/// Broadcast an incoming message to every connected socket in the room.
pub impl @bindings.DurableObject for ChatRoom with web_socket_message(
  self,
  _ws,
  message,
) {
  match message {
    @bindings.WebSocketMessage::Text(text) =>
      for peer in self.ctx.get_websockets() {
        peer.send_text(text) catch {
          _ => ()
        }
      }
    @bindings.WebSocketMessage::Binary(bytes) =>
      for peer in self.ctx.get_websockets() {
        peer.send_bytes(bytes) catch {
          _ => ()
        }
      }
  }
}

///|
/// Acknowledge the close frame so the handshake completes promptly, then
/// release the connection (Hibernation close must not hang).
pub impl @bindings.DurableObject for ChatRoom with web_socket_close(
  _self,
  ws,
  code,
  reason,
  _was_clean,
) {
  if code == 1004 ||
    code == 1005 ||
    code == 1006 ||
    code == 1015 ||
    code < 1000 ||
    code >= 5000 {
    ws.close(code=1000, reason="") catch {
      _ => ()
    }
  } else {
    ws.close(code~, reason~) catch {
      _ => ws.close(code=1000, reason="") catch { _ => () }
    }
  }
}

///|
/// Workers RPC: the number of currently connected WebSockets.
pub async fn ChatRoom::get_connection_count(
  self : ChatRoom,
) -> Int32 raise Error {
  self.ctx.get_websockets().length()
}

///|
/// Forward the WebSocket handshake headers that `stub.fetch_http` must
/// re-send for a 101 upgrade to succeed.
fn ws_headers(req : @http.Request) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  for name in [
    "upgrade",
    "connection",
    "sec-websocket-key",
    "sec-websocket-version",
    "sec-websocket-protocol",
    "origin",
  ] {
    match req.header(name) {
      Some(v) => out.push((name, v))
      None => ()
    }
  }
  out
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, path) =>
      if path.has_prefix("/room/") {
        let rest = path[6:].to_owned()
        if rest.has_suffix("/stats") && rest.length() > 6 {
          let name = rest[:rest.length() - 6].to_owned()
          let stub = env.rooms().get_by_name(name)
          let count = stub.get_connection_count()
          @http.Response::json(
            Json::object(
              Map([
                ("room", Json::string(name)),
                ("connections", Json::number(count.to_double())),
              ]),
            ),
          )
        } else if rest.length() > 0 {
          let stub = @bindings.durable_object(env.env(), "ROOMS").get_by_name(
            rest,
          )
          stub.fetch_http(req.url.raw, headers=ws_headers(req))
        } else {
          @http.Response::not_found()
        }
      } else {
        @http.Response::text(
          "MoonFlare WebSocket chat — connect to /room/<name> or GET /room/<name>/stats",
          status=200,
        )
      }
    _ => @http.Response::not_found()
  }
}
