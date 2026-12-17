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
fn json_error(message : String, status~ : Int32 = 400) -> @http.Response {
  @http.Response::json(
    Json::object(Map([("error", Json::string(message))])),
    status~,
  )
}

///|
fn parse_pagination(
  req : @http.Request,
) -> Result[(Int32?, Int32?), @http.Response] {
  let limit : Int32? = match req.query("limit") {
    None => None
    Some(raw) =>
      match @runtime.parse_int(raw) {
        Some(n) if n >= 1 && n <= 200 => Some(n)
        _ =>
          return Err(
            json_error("limit must be an integer between 1 and 200"),
          )
      }
  }
  let offset : Int32? = match req.query("offset") {
    None => None
    Some(raw) =>
      match @runtime.parse_int(raw) {
        Some(n) if n >= 0 => Some(n)
        _ => return Err(json_error("offset must be a non-negative integer"))
      }
  }
  Ok((limit, offset))
}

///|
fn build_router() -> @router.Router {
  @router.Router::new()
  .post("/boards/:board/notes", async fn(req, env, _ctx) {
    let board = board_of(req)
    let payload = req.json() catch {
      @runtime.HostError(msg) => return json_error("invalid JSON body: \{msg}")
    }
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
      _ => return json_error("expected a JSON object")
    }
    if title.length() == 0 {
      return json_error("title is required")
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    let created = stub.create_note(title, body)
    @http.Response::json(created, status=201)
  })
  .get("/boards/:board/notes", async fn(req, env, _ctx) {
    let board = board_of(req)
    let (limit, offset) = match parse_pagination(req) {
      Ok(pair) => pair
      Err(resp) => return resp
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    let notes = stub.list_notes(limit?, offset?)
    let out : Map[String, Json] = Map([])
    out.set("board", Json::string(board))
    out.set("notes", Json::array(notes))
    @http.Response::json(Json::object(out))
  })
  .get("/boards/:board/notes/:id", async fn(req, env, _ctx) {
    let board = board_of(req)
    let id = match parse_id(req) {
      Some(n) => n
      None => return json_error("invalid id")
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    match stub.find_note(id) {
      Some(note) => @http.Response::json_value(note)
      None => @http.Response::not_found()
    }
  })
  .get("/boards/:board/notes-typed", async fn(req, env, _ctx) {
    let board = board_of(req)
    let (limit, offset) = match parse_pagination(req) {
      Ok(pair) => pair
      Err(resp) => return resp
    }
    let stub = AppEnv::from(env).notes().get_by_name(board)
    let notes : Array[@notes.Note] = stub.all_notes(limit?, offset?)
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
