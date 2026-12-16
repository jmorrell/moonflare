///|
/// Re-export the SQLite-backed `Notes` Durable Object from `./notes/notes.mbt`.
pub using @notes { type Notes }

///|
fn build_router() -> @router.Router {
  @router.Router::new()
  .post("/boards/:board/notes", async fn(req, env, _ctx) {
    let board = match req.param("board") {
      Some(v) => v
      None => "default"
    }
    let payload = req.json()
    let (title, body) = match payload {
      Object(m) => {
        let t = match m.get("title") {
          Some(String(s)) => s
          _ => ""
        }
        let b = match m.get("body") {
          Some(String(s)) => s
          _ => ""
        }
        (t, b)
      }
      _ => ("", "")
    }
    if title.length() == 0 {
      return @http.Response::text("title is required", status=400)
    }
    let stub = @bindings.durable_object(env, "NOTES").get_by_name(board)
    let created = stub.rpc(
      "create_note",
      args=[Json::string(title), Json::string(body)],
    )
    @http.Response::json(created, status=201)
  })
  .get("/boards/:board/notes", async fn(req, env, _ctx) {
    let board = match req.param("board") {
      Some(v) => v
      None => "default"
    }
    let stub = @bindings.durable_object(env, "NOTES").get_by_name(board)
    let notes = stub.rpc("list_notes")
    let out : Map[String, Json] = Map([])
    out.set("board", Json::string(board))
    out.set("notes", notes)
    @http.Response::json(Json::object(out))
  })
  .post("/boards/:board/notes/:id/toggle", async fn(req, env, _ctx) {
    let board = match req.param("board") {
      Some(v) => v
      None => "default"
    }
    let id = match req.param("id") {
      Some(raw) =>
        match @runtime.parse_int(raw) {
          Some(n) => n
          None => return @http.Response::text("invalid id", status=400)
        }
      None => return @http.Response::text("missing id", status=400)
    }
    let stub = @bindings.durable_object(env, "NOTES").get_by_name(board)
    let updated = stub.rpc("toggle_note", args=[Json::number(id.to_double())])
    match updated {
      Null => @http.Response::not_found()
      _ => @http.Response::json(updated)
    }
  })
  .delete("/boards/:board/notes/:id", async fn(req, env, _ctx) {
    let board = match req.param("board") {
      Some(v) => v
      None => "default"
    }
    let id = match req.param("id") {
      Some(raw) =>
        match @runtime.parse_int(raw) {
          Some(n) => n
          None => return @http.Response::text("invalid id", status=400)
        }
      None => return @http.Response::text("missing id", status=400)
    }
    let stub = @bindings.durable_object(env, "NOTES").get_by_name(board)
    let deleted = stub.rpc("delete_note", args=[Json::number(id.to_double())])
    match deleted {
      True => @http.Response::json(Json::object(Map([("deleted", Json::boolean(true))])))
      _ => @http.Response::not_found()
    }
  })
  .get("/boards/:board/stats", async fn(req, env, _ctx) {
    let board = match req.param("board") {
      Some(v) => v
      None => "default"
    }
    let stub = @bindings.durable_object(env, "NOTES").get_by_name(board)
    @http.Response::json(stub.rpc("stats"))
  })
}

///|
let app : @router.Router = build_router()

///|
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
