///|
/// Request context bundling the incoming HTTP request, typed environment `E`,
/// and Cloudflare `ExecutionContext`.
pub(all) struct Context[E] {
  req : @http.Request
  env : E
  ctx : @runtime.ExecutionContext
}

///|
pub fn[E] Context::new(
  req : @http.Request,
  env : E,
  ctx : @runtime.ExecutionContext,
) -> Context[E] {
  { req, env, ctx }
}

///|
pub struct Route[E] {
  priv http_method : @http.Method?
  priv pattern : String
  priv handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error
}

///|
pub struct Middleware[E] {
  priv call : async (
    @http.Request,
    E,
    @runtime.ExecutionContext,
    async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
  ) -> @http.Response raise Error
}

///|
/// Generic async HTTP router supporting params, wildcards, middleware, and
/// fallbacks over any environment type `E` (such as `@runtime.Env` or generated
/// `AppEnv`).
pub struct Router[E] {
  priv routes : Array[Route[E]]
  priv middlewares : Array[Middleware[E]]
  priv mut not_found_handler : (async (
    @http.Request,
    E,
    @runtime.ExecutionContext,
  ) -> @http.Response raise Error)?
  priv mut error_handler : (async (
    @http.Request,
    E,
    @runtime.ExecutionContext,
    Error,
  ) -> @http.Response raise Error)?
}

///|
pub fn[E] Router::new() -> Router[E] {
  { routes: [], middlewares: [], not_found_handler: None, error_handler: None }
}

///|
pub fn[E] Router::route(
  self : Router[E],
  http_method : @http.Method,
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.routes.push({ http_method: Some(http_method), pattern, handler })
  self
}

///|
pub fn[E] Router::all(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.routes.push({ http_method: None, pattern, handler })
  self
}

///|
pub fn[E] Router::get(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Get, pattern, handler)
}

///|
pub fn[E] Router::post(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Post, pattern, handler)
}

///|
pub fn[E] Router::put(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Put, pattern, handler)
}

///|
pub fn[E] Router::patch(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Patch, pattern, handler)
}

///|
pub fn[E] Router::delete(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Delete, pattern, handler)
}

///|
pub fn[E] Router::options(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Options, pattern, handler)
}

///|
pub fn[E] Router::use_middleware(
  self : Router[E],
  mw : async (
    @http.Request,
    E,
    @runtime.ExecutionContext,
    async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
  ) -> @http.Response raise Error,
) -> Router[E] {
  self.middlewares.push({ call: mw })
  self
}

///|
/// Install CORS middleware that answers preflight `OPTIONS` requests with 204
/// and applies CORS headers to all downstream responses.
pub fn[E] Router::use_cors(self : Router[E], cors : @http.Cors) -> Router[E] {
  self.use_middleware(async fn(req, env, ctx, next) {
    match cors.preflight(req) {
      Some(resp) => resp
      None => cors.apply(req, next(req, env, ctx))
    }
  })
}

///|
pub fn[E] Router::not_found(
  self : Router[E],
  handler : async (@http.Request, E, @runtime.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.not_found_handler = Some(handler)
  self
}

///|
/// Register a custom error handler receiving the raised `Error`.
pub fn[E] Router::on_error(
  self : Router[E],
  handler : async (
    @http.Request,
    E,
    @runtime.ExecutionContext,
    Error,
  ) -> @http.Response raise Error,
) -> Router[E] {
  self.error_handler = Some(handler)
  self
}

///|
fn path_segments(path : String) -> Array[String] {
  let out : Array[String] = []
  for raw_seg in path.split("/") {
    let seg = raw_seg.to_owned()
    if seg.length() > 0 {
      out.push(seg)
    }
  }
  out
}

///|
fn pattern_score(pattern : String) -> Int {
  let mut score = 0
  for seg in path_segments(pattern) {
    if seg.has_prefix("*") {
      score = score + 1
    } else if seg.has_prefix(":") {
      score = score + 3
    } else {
      score = score + 10
    }
  }
  score
}

///|
fn match_pattern(pattern : String, pathname : String) -> Map[String, String]? {
  let p_segs = path_segments(pattern)
  let r_segs = path_segments(pathname)
  let params : Map[String, String] = Map([])
  let mut i = 0
  while i < p_segs.length() {
    let seg = p_segs[i]
    if seg.has_prefix("*") {
      let name = seg[1:].to_owned()
      let param_name = if name.length() > 0 { name } else { "wildcard" }
      let mut tail = ""
      let mut j = i
      let mut first = true
      while j < r_segs.length() {
        if !first {
          tail = tail + "/"
        }
        tail = tail + r_segs[j]
        first = false
        j = j + 1
      }
      params.set(param_name, tail)
      return Some(params)
    } else if seg.has_prefix(":") {
      if i >= r_segs.length() {
        return None
      }
      let name = seg[1:].to_owned()
      params.set(name, r_segs[i])
      i = i + 1
    } else {
      if i >= r_segs.length() || r_segs[i] != seg {
        return None
      }
      i = i + 1
    }
  }
  if i == r_segs.length() {
    Some(params)
  } else {
    None
  }
}

///|
async fn[E] Router::dispatch(
  self : Router[E],
  req : @http.Request,
  env : E,
  ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  let mut best_index = -1
  let mut best_score = -1
  let mut best_params : Map[String, String] = Map([])
  let mut path_matched = false
  let allowed : Array[String] = []
  for i, route in self.routes {
    match match_pattern(route.pattern, req.url.pathname) {
      Some(params) => {
        path_matched = true
        let method_matches = match route.http_method {
          None => true
          Some(m) => m == req.http_method
        }
        if method_matches {
          let score = pattern_score(route.pattern)
          if score > best_score {
            best_index = i
            best_score = score
            best_params = params
          }
        } else {
          match route.http_method {
            Some(m) => {
              let label = m.to_string()
              if !allowed.contains(label) {
                allowed.push(label)
              }
            }
            None => ()
          }
        }
      }
      None => ()
    }
  }
  if best_index >= 0 {
    let matched = self.routes[best_index]
    trace_matched_route(req.http_method, matched.pattern)
    req.set_params(best_params)
    (matched.handler)(req, env, ctx)
  } else if path_matched {
    let resp = @http.Response::text("Method Not Allowed", status=405)
    if allowed.length() > 0 {
      let allow_value = allowed.join(", ")
      resp.with_header("allow", allow_value)
    } else {
      resp
    }
  } else {
    match self.not_found_handler {
      Some(handler) => handler(req, env, ctx)
      None => @http.Response::not_found()
    }
  }
}

///|
async fn[E] Router::run_middleware(
  self : Router[E],
  index : Int,
  req : @http.Request,
  env : E,
  ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  if index >= self.middlewares.length() {
    self.dispatch(req, env, ctx)
  } else {
    let next = async fn(req2, env2, ctx2) {
      self.run_middleware(index + 1, req2, env2, ctx2)
    }
    let mw = self.middlewares[index].call
    mw(req, env, ctx, next)
  }
}

///|
/// Execute the router's middleware chain and route handlers for a request.
pub async fn[E] Router::handle(
  self : Router[E],
  req : @http.Request,
  env : E,
  ctx : @runtime.ExecutionContext,
) -> @http.Response noraise {
  let resp = self.run_middleware(0, req, env, ctx) catch {
    err => {
      trace_route_error(err)
      return match self.error_handler {
        Some(handler) =>
          handler(req, env, ctx, err) catch {
            err2 => {
              trace_route_error(err2)
              @http.Response::error(
                "Internal Server Error: \{err2}",
                status=500,
              )
            }
          }
        None =>
          @http.Response::error("Internal Server Error: \{err}", status=500)
      }
    }
  }
  trace_5xx_status(resp.status)
  resp
}

///|
/// Execute the router for a bundled `Context[E]`.
pub async fn[E] Router::handle_context(
  self : Router[E],
  context : Context[E],
) -> @http.Response noraise {
  self.handle(context.req, context.env, context.ctx)
}

///|
/// Register a `Router[@runtime.Env]` as the runtime's fetch handler.
pub fn Router::register(self : Router[@runtime.Env]) -> Unit {
  @http.on_fetch(async fn(req, env, ctx) { self.handle(req, env, ctx) })
}

///|
/// Register a generic `Router[E]` as the runtime's fetch handler using
/// `map_env` (for example `AppEnv::from`) to wrap `@runtime.Env` into `E`.
pub fn[E] Router::register_with(
  self : Router[E],
  map_env : (@runtime.Env) -> E,
) -> Unit {
  @http.on_fetch(async fn(req, raw_env, ctx) {
    self.handle(req, map_env(raw_env), ctx)
  })
}
