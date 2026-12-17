///|
/// Re-export the SQLite-backed `Notes` Durable Object from `./notes/notes.mbt`.
pub using @notes { type Notes }

///|
fn board_of(req : @http.Request) -> String {
  match req.param("board") {
    Some(v) => v
    None => "default"
  }
}

///|
fn parse_id(req : @http.Request) -> Int32? {
  match req.param("id") {
    Some(raw) => @runtime.parse_int(raw)
    None => None
  }
}

///|
fn build_router() -> @router.Router {
  @router.Router::new()
  .post("/boards/:board/notes", async fn(req, env, _ctx) {
    let board = board_of(req)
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
    let stub = AppEnv::from(env).notes().get_by_name(board)
    let created = stub.create_note(title, body)
    @http.Response::json(created, status=201)
  })
  .get("/boards/:board/notes", async fn(req, env, _ctx) {
    let board = board_of(req)
    let stub = AppEnv::from(env).notes().get_by_name(board)
    let notes = stub.list_notes()
    let out : Map[String, Json] = Map([])
    out.set("board", Json::string(board))
    out.set("notes", Json::array(notes))
    @http.Response::json(Json::object(out))
  })
  .get("/boards/:board/notes/:id", async fn(req, env, _ctx) {
    let board = board_of(req)
    let id = match parse_id(req) {
      Some(n) => n
      None => return @http.Response::text("invalid id", status=400)
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    match stub.find_note(id) {
      Some(note) => @http.Response::json_value(note)
      None => @http.Response::not_found()
    }
  })
  .get("/boards/:board/notes-typed", async fn(req, env, _ctx) {
    let board = board_of(req)
    let stub = AppEnv::from(env).notes().get_by_name(board)
    let notes : Array[@notes.Note] = stub.all_notes()
    @http.Response::json_value(notes)
  })
  .post("/boards/:board/notes/:id/toggle", async fn(req, env, _ctx) {
    let board = board_of(req)
    let id = match parse_id(req) {
      Some(n) => n
      None => return @http.Response::text("invalid id", status=400)
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    match stub.toggle_note(id) {
      None => @http.Response::not_found()
      Some(updated) => @http.Response::json(updated)
    }
  })
  .delete("/boards/:board/notes/:id", async fn(req, env, _ctx) {
    let board = board_of(req)
    let id = match parse_id(req) {
      Some(n) => n
      None => return @http.Response::text("invalid id", status=400)
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    match stub.delete_note(id) {
      true => @http.Response::json(Json::object(Map([("deleted", Json::boolean(true))])))
      false => @http.Response::not_found()
    }
  })
  .get("/boards/:board/stats", async fn(req, env, _ctx) {
    let board = board_of(req)
    let stub = AppEnv::from(env).notes().get_by_name(board)
    @http.Response::json(stub.stats())
  })
}

///|
let app : @router.Router = build_router()

///|
/// `env` is the generated typed `AppEnv`; `moonflare/vite` wraps it with
/// `AppEnv::from(raw_env)` automatically.
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  app.handle(req, env.env(), ctx)
}
