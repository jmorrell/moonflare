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
const MAX_TAG_LEN : Int = 256

///|
fn extract_user(raw_url : String) -> String {
  let candidate = match @http.Url::parse(raw_url).query_get("user") {
    Some(v) => v.trim().to_owned()
    None => ""
  }
  if candidate.length() == 0 {
    return "user"
  }
  // Cloudflare WebSocket Hibernation tags are limited to 256 characters/bytes.
  let buf = StringBuilder()
  let mut chars = 0
  let mut bytes = 0
  for c in candidate {
    let code = c.to_int()
    let char_bytes = if code <= 0x7F {
      1
    } else if code <= 0x7FF {
      2
    } else if code <= 0xFFFF {
      3
    } else {
      4
    }
    if chars + 1 > MAX_TAG_LEN || bytes + char_bytes > MAX_TAG_LEN {
      break
    }
    buf.write_char(c)
    chars = chars + 1
    bytes = bytes + char_bytes
  }
  let sanitized = buf.to_string()
  if sanitized.length() == 0 {
    "user"
  } else {
    sanitized
  }
}

///|
fn is_websocket_upgrade_http(req : @http.Request) -> Bool {
  match req.header("upgrade") {
    Some(v) => v.to_lower() == "websocket"
    None => false
  }
}

///|
fn is_websocket_upgrade_do(req : @bindings.DurableObjectRequest) -> Bool {
  for pair in req.headers {
    let (k, v) = pair
    if k.to_lower() == "upgrade" && v.to_lower() == "websocket" {
      return true
    }
  }
  false
}

///|
fn upgrade_required_response() -> @http.Response {
  @http.Response::text("Expected Upgrade: websocket", status=426).with_header(
    "upgrade",
    "websocket",
  )
}

///|
/// Upgrade an incoming HTTP request into a hibernating WebSocket connection.
pub impl @bindings.DurableObject for ChatRoom with fetch(self, req) {
  if !(is_websocket_upgrade_do(req)) {
    return @bindings.DurableObjectResponse::from_http(
      upgrade_required_response(),
    )
  }
  let user = extract_user(req.url)
  let (client, server) = @bindings.WebSocketPair::new()
  try {
    self.ctx.accept_websocket(server, tags=[user])
    server.serialize_attachment(
      Json::object(
        Map([("user", Json::string(user)), ("joined", Json::boolean(true))]),
      ),
    )
  } catch {
    @runtime.HostError(msg) => {
      server.close(code=1011, reason="init failed") catch {
        _ => ()
      }
      raise @runtime.HostError(msg)
    }
  }
  @bindings.DurableObjectResponse::websocket_upgrade(client)
}

///|
/// Restore the sender identity for a hibernated WebSocket using both its
/// serialized attachment and its hibernation tags.
async fn ChatRoom::sender_of(
  self : ChatRoom,
  ws : @bindings.WebSocket,
) -> String {
  let attachment_user : String? = match
    (ws.deserialize_attachment() catch { _ => None }) {
    Some(Object(m)) =>
      match m.get("user") {
        Some(String(u)) => if u.length() > 0 { Some(u) } else { None }
        _ => None
      }
    _ => None
  }
  let tags = self.ctx.get_tags(ws) catch { _ => [] }
  match attachment_user {
    Some(u) => u
    None =>
      if tags.length() > 0 && tags[0].length() > 0 {
        tags[0]
      } else {
        "user"
      }
  }
}

///|
/// Broadcast an incoming message to every connected socket in the room,
/// prefixing text frames with the restored sender identity.
pub impl @bindings.DurableObject for ChatRoom with web_socket_message(
  self,
  ws,
  message,
) {
  let sender = self.sender_of(ws)
  match message {
    @bindings.WebSocketMessage::Text(text) => {
      let payload = "\{sender}: \{text}"
      for peer in self.ctx.get_websockets() {
        peer.send_text(payload) catch {
          _ => ()
        }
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
/// Workers RPC: list the restored user identities of all connected sockets
/// (verifying WebSocket Hibernation attachment and tag persistence).
pub async fn ChatRoom::get_users(
  self : ChatRoom,
) -> Array[String] raise Error {
  let users : Array[String] = []
  for ws in self.ctx.get_websockets() {
    users.push(self.sender_of(ws))
  }
  users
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
          let users = stub.get_users()
          let user_json : Array[Json] = []
          for u in users {
            user_json.push(Json::string(u))
          }
          @http.Response::json(
            Json::object(
              Map([
                ("room", Json::string(name)),
                ("connections", Json::number(count.to_double())),
                ("users", Json::array(user_json)),
              ]),
            ),
          )
        } else if rest.length() > 0 {
          if !(is_websocket_upgrade_http(req)) {
            return upgrade_required_response()
          }
          env.rooms().get_by_name(rest).fetch_http(
            req.url.raw,
            headers=ws_headers(req),
          )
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
