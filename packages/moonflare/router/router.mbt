///|
/// Request context bundling the incoming HTTP request, typed environment `E`,
/// and Cloudflare `ExecutionContext`.
pub(all) struct Context[E] {
  req : @http.Request
  env : E
  ctx : @workers.ExecutionContext
}

///|
pub fn[E] Context::new(
  req : @http.Request,
  env : E,
  ctx : @workers.ExecutionContext,
) -> Context[E] {
  { req, env, ctx, }
}

///|
priv enum Segment {
  Static(String)
  Param(String)
  Wildcard(String)
}

///|
priv struct Route[E] {
  http_method : @http.Method?
  pattern : String
  segments : Array[Segment]
  score : Int32
  leading_static : Int32
  has_wildcard : Bool
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error
}

///|
priv struct Mount[E] {
  prefix_segs : Array[String]
  score : Int32
  router : Router[E]
}

///|
priv struct Middleware[E] {
  pattern_segs : Array[Segment]?
  call : async (
    @http.Request,
    E,
    @workers.ExecutionContext,
    async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
  ) -> @http.Response raise Error
}

///|
/// Generic async HTTP router supporting params, wildcards, middleware,
/// sub-router mounting, and fallbacks over any environment type `E` (such as
/// `@workers.Env` or generated `AppEnv`).
struct Router[E] {
  routes : Array[Route[E]]
  mounts : Array[Mount[E]]
  middlewares : Array[Middleware[E]]
  mut not_found_handler : (async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error)?
  mut error_handler : (async (
    @http.Request,
    E,
    @workers.ExecutionContext,
    Error,
  ) -> @http.Response raise Error)?
}

///|
pub fn[E] Router::new() -> Router[E] {
  {
    routes: [],
    mounts: [],
    middlewares: [],
    not_found_handler: None,
    error_handler: None,
  }
}

///|
/// Create a router bound to `@workers.Env` without requiring a type cast or
/// annotation.
pub fn new() -> Router[@workers.Env] {
  Router::new()
}

///|
fn[E] Router::add_route(
  self : Router[E],
  http_method : @http.Method?,
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  let (segments, score, leading_static, has_wildcard) = parse_segments(pattern)
  self.routes.push({
    http_method,
    pattern,
    segments,
    score,
    leading_static,
    has_wildcard,
    handler,
  })
  self
}

///|
pub fn[E] Router::route(
  self : Router[E],
  http_method : @http.Method,
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.add_route(Some(http_method), pattern, handler)
}

///|
pub fn[E] Router::all(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.add_route(None, pattern, handler)
}

///|
pub fn[E] Router::get(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Get, pattern, handler)
}

///|
pub fn[E] Router::post(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Post, pattern, handler)
}

///|
pub fn[E] Router::put(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Put, pattern, handler)
}

///|
pub fn[E] Router::patch(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Patch, pattern, handler)
}

///|
pub fn[E] Router::delete(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Delete, pattern, handler)
}

///|
pub fn[E] Router::head(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Head, pattern, handler)
}

///|
pub fn[E] Router::options(
  self : Router[E],
  pattern : String,
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.route(@http.Method::Options, pattern, handler)
}

///|
pub fn[E] Router::use_middleware(
  self : Router[E],
  mw : async (
    @http.Request,
    E,
    @workers.ExecutionContext,
    async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
  ) -> @http.Response raise Error,
) -> Router[E] {
  self.middlewares.push({ pattern_segs: None, call: mw, })
  self
}

///|
/// Register middleware that runs only when the request pathname matches
/// `pattern` (using the same `:param` and `*wildcard` segment syntax as routes).
/// Preserves registration order across global and path-scoped middleware.
pub fn[E] Router::use_at(
  self : Router[E],
  pattern : String,
  mw : async (
    @http.Request,
    E,
    @workers.ExecutionContext,
    async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
  ) -> @http.Response raise Error,
) -> Router[E] {
  let (pattern_segs, _, _, _) = parse_segments(pattern)
  self.middlewares.push({ pattern_segs: Some(pattern_segs), call: mw, })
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
  handler : async (@http.Request, E, @workers.ExecutionContext) -> @http.Response raise Error,
) -> Router[E] {
  self.not_found_handler = Some(handler)
  self
}

///|
/// Register a custom error handler receiving the raised `Error`.
pub fn[E] Router::on_error(
  self : Router[E],
  handler : async (@http.Request, E, @workers.ExecutionContext, Error) -> @http.Response raise Error,
) -> Router[E] {
  self.error_handler = Some(handler)
  self
}

///|
/// Mount a sub-router at `prefix` (normalized so `"/api/v1/"` becomes
/// `"/api/v1"` and `""` becomes `"/"`). Matches the exact prefix (sub-router
/// sees `"/"`) and nested paths (sub-router sees the remaining path), never
/// partial segment prefixes like `"/api/v10"`.
///
/// The sub-router's own middleware, `405` + `allow` handling, `not_found`, and
/// `on_error` run for matched requests. If the sub-router has no `not_found`,
/// unmatched requests fall through to the parent router's `not_found` handler.
/// If the sub-router has no `on_error`, raised errors propagate to the parent
/// router's `on_error` handler.
pub fn[E] Router::mount(
  self : Router[E],
  prefix : String,
  sub : Router[E],
) -> Router[E] {
  let prefix_segs : Array[String] = []
  for seg in collect_path_views(prefix) {
    prefix_segs.push(seg.to_owned())
  }
  self.mounts.push({
    prefix_segs,
    score: prefix_segs.length() * 10,
    router: sub,
  })
  self
}

///|
fn collect_path_views(path : String) -> Array[StringView] {
  let out : Array[StringView] = []
  for seg in path.split("/") {
    if seg.length() > 0 {
      out.push(seg)
    }
  }
  out
}

///|
extern "js" fn js_percent_decode_path(
  input : String,
  decode_slash : Bool,
) -> String =
  #| (s, ds) => {
  #|   const dec = (x) =>
  #|     x.replace(/(?:%[0-9a-f]{2})+/gi, (m) => {
  #|       try { return decodeURIComponent(m); } catch { return m; }
  #|     });
  #|   return ds
  #|     ? dec(s)
  #|     : s.split(/(%2f)/i).map((p, i) => (i & 1 ? p : dec(p))).join("");
  #| }

///|
fn decode_path_segment(raw : String, decode_slash~ : Bool) -> String {
  if raw.contains("%") {
    js_percent_decode_path(raw, decode_slash)
  } else {
    raw
  }
}

///|
fn parse_segments(pattern : String) -> (Array[Segment], Int32, Int32, Bool) {
  let segs : Array[Segment] = []
  let mut score = 0
  let mut leading_static = 0
  let mut seen_dynamic = false
  let mut has_wildcard = false
  for raw_seg in pattern.split("/") {
    if raw_seg.length() == 0 {
      continue
    }
    if raw_seg.has_prefix("*") {
      let raw_name = raw_seg[1:]
      let name = if raw_name.length() > 0 {
        raw_name.to_owned()
      } else {
        "wildcard"
      }
      segs.push(Wildcard(name))
      has_wildcard = true
      break
    } else if raw_seg.has_prefix(":") {
      segs.push(Param(raw_seg[1:].to_owned()))
      score = score + 3
      seen_dynamic = true
    } else {
      segs.push(Static(raw_seg.to_owned()))
      score = score + 10
      if !seen_dynamic {
        leading_static = leading_static + 1
      }
    }
  }
  (segs, score, leading_static, has_wildcard)
}

///|
fn route_beats_mount(
  route_leading_static : Int32,
  route_score : Int32,
  route_has_wildcard : Bool,
  mount_prefix_len : Int32,
) -> Bool {
  if route_leading_static != mount_prefix_len {
    route_leading_static > mount_prefix_len
  } else {
    let mount_score = mount_prefix_len * 10
    route_score > mount_score ||
    (route_score == mount_score && !route_has_wildcard)
  }
}

///|
fn mismatch_beats_mount(
  mismatch_leading_static : Int32,
  mismatch_score : Int32,
  mount_prefix_len : Int32,
) -> Bool {
  mismatch_leading_static > mount_prefix_len ||
  (
    mismatch_leading_static == mount_prefix_len &&
    mismatch_score == mount_prefix_len * 10
  )
}

///|
fn is_more_specific(
  score : Int32,
  has_wildcard : Bool,
  best_score : Int32,
  best_has_wildcard : Bool,
) -> Bool {
  score > best_score ||
  (score == best_score && !has_wildcard && best_has_wildcard)
}

///|
fn match_segments(
  p_segs : Array[Segment],
  r_segs : Array[StringView],
) -> Map[String, String]? {
  let mut params : Map[String, String]? = None
  let mut i = 0
  while i < p_segs.length() {
    match p_segs[i] {
      Wildcard(name) => {
        let buf = StringBuilder()
        let mut j = i
        while j < r_segs.length() {
          if j > i {
            buf.write_char('/')
          }
          if r_segs[j].contains("%") {
            buf.write_string(
              decode_path_segment(r_segs[j].to_owned(), decode_slash=false),
            )
          } else {
            buf.write_view(r_segs[j])
          }
          j = j + 1
        }
        let map = match params {
          Some(m) => m
          None => {
            let m : Map[String, String] = Map([])
            params = Some(m)
            m
          }
        }
        map.set(name, buf.to_string())
        return Some(map)
      }
      Param(name) => {
        if i >= r_segs.length() {
          return None
        }
        let map = match params {
          Some(m) => m
          None => {
            let m : Map[String, String] = Map([])
            params = Some(m)
            m
          }
        }
        map.set(
          name,
          decode_path_segment(r_segs[i].to_owned(), decode_slash=true),
        )
        i = i + 1
      }
      Static(lit) => {
        if i >= r_segs.length() || r_segs[i] != lit[:] {
          return None
        }
        i = i + 1
      }
    }
  }
  if i == r_segs.length() {
    Some(params.unwrap_or(Map([])))
  } else {
    None
  }
}

///|
fn matches_mount_prefix(
  prefix_segs : Array[String],
  path_segs : Array[StringView],
) -> Bool {
  if path_segs.length() < prefix_segs.length() {
    return false
  }
  for i, p_seg in prefix_segs {
    if path_segs[i] != p_seg[:] {
      return false
    }
  }
  true
}

///|
fn strip_mount_prefix(
  prefix_segs : Array[String],
  pathname : String,
  path_segs : Array[StringView],
) -> String {
  if prefix_segs.length() == 0 {
    return if pathname.length() > 0 { pathname } else { "/" }
  }
  if path_segs.length() == prefix_segs.length() {
    return "/"
  }
  let buf = StringBuilder()
  let mut j = prefix_segs.length()
  while j < path_segs.length() {
    buf.write_char('/')
    buf.write_view(path_segs[j])
    j = j + 1
  }
  buf.to_string()
}

///|
async fn strip_head_body(resp : @http.Response) -> @http.Response noraise {
  if resp.status == 101 ||
    (resp.is_buffered() && resp.body_bytes().length() == 0) {
    return resp
  }
  if !resp.is_buffered() {
    let _ = resp.cancel() catch { _ => () }
  }
  @http.Response::new(b"", status=resp.status, headers=resp.headers())
}

///|
fn method_not_allowed(allowed : Array[String]) -> @http.Response {
  let resp = @http.Response::text("Method Not Allowed", status=405)
  if allowed.length() > 0 {
    if allowed.contains("GET") && !allowed.contains("HEAD") {
      allowed.push("HEAD")
    }
    let allow_value = allowed.join(", ")
    resp.with_header("allow", allow_value)
  } else {
    resp
  }
}

///|
async fn[E] Router::dispatch(
  self : Router[E],
  prefix : String,
  req : @http.Request,
  env : E,
  ctx : @workers.ExecutionContext,
  is_root : Bool,
  fell_through : Ref[Bool],
) -> @http.Response raise Error {
  let path_segs = collect_path_views(req.url.pathname)
  let is_head = req.http_method == @http.Method::Head
  let mut best_index = -1
  let mut best_score = -1
  let mut best_leading_static = -1
  let mut best_has_wildcard = true
  let mut best_params : Map[String, String] = Map([])
  let mut best_get_index = -1
  let mut best_get_score = -1
  let mut best_get_leading_static = -1
  let mut best_get_has_wildcard = true
  let mut best_get_params : Map[String, String] = Map([])
  let mut best_mismatch_index = -1
  let mut best_mismatch_leading_static = -1
  let mut best_mismatch_score = -1
  let mut path_matched = false
  let allowed : Array[String] = []
  for i, route in self.routes {
    match match_segments(route.segments, path_segs) {
      Some(params) => {
        path_matched = true
        let method_matches = match route.http_method {
          None => true
          Some(m) => m == req.http_method
        }
        if method_matches {
          if is_more_specific(
              route.score,
              route.has_wildcard,
              best_score,
              best_has_wildcard,
            ) {
            best_index = i
            best_score = route.score
            best_leading_static = route.leading_static
            best_has_wildcard = route.has_wildcard
            best_params = params
          }
        } else if is_head && route.http_method == Some(@http.Method::Get) {
          if is_more_specific(
              route.score,
              route.has_wildcard,
              best_get_score,
              best_get_has_wildcard,
            ) {
            best_get_index = i
            best_get_score = route.score
            best_get_leading_static = route.leading_static
            best_get_has_wildcard = route.has_wildcard
            best_get_params = params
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
          if !route.has_wildcard &&
            (
              best_mismatch_index < 0 ||
              route.leading_static > best_mismatch_leading_static ||
              (
                route.leading_static == best_mismatch_leading_static &&
                route.score > best_mismatch_score
              )
            ) {
            best_mismatch_index = i
            best_mismatch_leading_static = route.leading_static
            best_mismatch_score = route.score
          }
        }
      }
      None => ()
    }
  }
  let mut best_mount_index = -1
  let mut best_mount_score = -1
  let mut best_mount_prefix_len = -1
  for i, m in self.mounts {
    if matches_mount_prefix(m.prefix_segs, path_segs) &&
      m.score > best_mount_score {
      best_mount_index = i
      best_mount_score = m.score
      best_mount_prefix_len = m.prefix_segs.length()
    }
  }
  let winner_index = if best_index >= 0 && best_get_index >= 0 {
    if is_more_specific(
        best_get_score, best_get_has_wildcard, best_score, best_has_wildcard,
      ) {
      best_get_index
    } else {
      best_index
    }
  } else if best_index >= 0 {
    best_index
  } else {
    best_get_index
  }
  let winner_is_auto_head = winner_index >= 0 && winner_index != best_index
  let winner_score = if winner_is_auto_head {
    best_get_score
  } else {
    best_score
  }
  let winner_leading_static = if winner_is_auto_head {
    best_get_leading_static
  } else {
    best_leading_static
  }
  let winner_has_wildcard = if winner_is_auto_head {
    best_get_has_wildcard
  } else {
    best_has_wildcard
  }
  let winner_params = if winner_is_auto_head {
    best_get_params
  } else {
    best_params
  }
  if winner_index >= 0 &&
    (
      best_mount_index < 0 ||
      route_beats_mount(
        winner_leading_static, winner_score, winner_has_wildcard, best_mount_prefix_len,
      )
    ) {
    let matched = self.routes[winner_index]
    trace_matched_route(
      req.http_method,
      join_route_pattern(prefix, matched.pattern),
    )
    req.set_params(winner_params)
    let resp = (matched.handler)(req, env, ctx)
    if winner_is_auto_head {
      strip_head_body(resp)
    } else {
      resp
    }
  } else if best_mismatch_index >= 0 &&
    (
      best_mount_index < 0 ||
      mismatch_beats_mount(
        best_mismatch_leading_static, best_mismatch_score, best_mount_prefix_len,
      )
    ) {
    method_not_allowed(allowed)
  } else if best_mount_index >= 0 {
    let matched_mount = self.mounts[best_mount_index]
    let stripped = strip_mount_prefix(
      matched_mount.prefix_segs,
      req.url.pathname,
      path_segs,
    )
    let sub_req = req.with_pathname(stripped)
    let next_prefix = join_route_pattern(
      prefix,
      format_mount_prefix(matched_mount.prefix_segs),
    )
    let sub_fell_through : Ref[Bool] = Ref(false)
    let resp = matched_mount.router.run_with_prefix(
      next_prefix, sub_req, env, ctx, false, sub_fell_through,
    )
    if sub_fell_through.val && resp.status == 404 {
      match self.not_found_handler {
        Some(handler) => handler(req, env, ctx)
        None => {
          if !is_root {
            fell_through.val = true
          }
          resp
        }
      }
    } else {
      resp
    }
  } else if path_matched {
    method_not_allowed(allowed)
  } else {
    match self.not_found_handler {
      Some(handler) => handler(req, env, ctx)
      None => {
        if !is_root {
          fell_through.val = true
        }
        @http.Response::not_found()
      }
    }
  }
}

///|
async fn[E] Router::run_middleware(
  self : Router[E],
  index : Int32,
  prefix : String,
  req : @http.Request,
  env : E,
  ctx : @workers.ExecutionContext,
  is_root : Bool,
  fell_through : Ref[Bool],
  error_handled : Ref[Bool],
) -> @http.Response raise Error {
  try {
    if index >= self.middlewares.length() {
      self.dispatch(prefix, req, env, ctx, is_root, fell_through)
    } else {
      let mw = self.middlewares[index]
      let should_run = match mw.pattern_segs {
        None => true
        Some(segs) =>
          match match_segments(segs, collect_path_views(req.url.pathname)) {
            None => false
            Some(params) => {
              req.set_params(params)
              true
            }
          }
      }
      if should_run {
        let next = async fn(req2, env2, ctx2) {
          self.run_middleware(
            index + 1,
            prefix,
            req2,
            env2,
            ctx2,
            is_root,
            fell_through,
            error_handled,
          )
        }
        (mw.call)(req, env, ctx, next)
      } else {
        self.run_middleware(
          index + 1,
          prefix,
          req,
          env,
          ctx,
          is_root,
          fell_through,
          error_handled,
        )
      }
    }
  } catch {
    @http.HttpError::_ as err => err.to_response()
    err =>
      if !error_handled.val {
        match self.error_handler {
          Some(handler) => {
            error_handled.val = true
            trace_route_error(err)
            handler(req, env, ctx, err)
          }
          None =>
            if is_root {
              error_handled.val = true
              trace_route_error(err)
              @workers.log_error("Unhandled router error: \{err}")
              @http.Response::error("Internal Server Error", status=500)
            } else {
              raise err
            }
        }
      } else {
        raise err
      }
  }
}

///|
async fn[E] Router::run_with_prefix(
  self : Router[E],
  prefix : String,
  req : @http.Request,
  env : E,
  ctx : @workers.ExecutionContext,
  is_root : Bool,
  fell_through : Ref[Bool],
  error_handled~ : Ref[Bool] = Ref(false),
) -> @http.Response raise Error {
  self.run_middleware(
    0, prefix, req, env, ctx, is_root, fell_through, error_handled,
  )
}

///|
async fn[E] Router::run(
  self : Router[E],
  req : @http.Request,
  env : E,
  ctx : @workers.ExecutionContext,
  error_handled : Ref[Bool],
) -> @http.Response raise Error {
  let fell_through : Ref[Bool] = Ref(false)
  self.run_with_prefix("", req, env, ctx, true, fell_through, error_handled~)
}

///|
/// Execute the router's middleware chain and route handlers for a request.
pub async fn[E] Router::handle(
  self : Router[E],
  req : @http.Request,
  env : E,
  ctx : @workers.ExecutionContext,
) -> @http.Response noraise {
  let error_handled : Ref[Bool] = Ref(false)
  let resp = self.run(req, env, ctx, error_handled) catch {
    err => {
      trace_route_error(err)
      @workers.log_error("Unhandled router error: \{err}")
      @http.Response::error("Internal Server Error", status=500)
    }
  }
  if !error_handled.val {
    trace_5xx_status(resp.status)
  }
  if req.http_method == @http.Method::Head {
    strip_head_body(resp)
  } else {
    resp
  }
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
/// Register a `Router[@workers.Env]` as the runtime's fetch handler.
pub fn Router::register(self : Router[@workers.Env]) -> Unit {
  @workers.on_fetch(async fn(req, env, ctx) { self.handle(req, env, ctx) })
}

///|
/// Register a generic `Router[E]` as the runtime's fetch handler using
/// `map_env` (for example `AppEnv::from`) to wrap `@workers.Env` into `E`.
pub fn[E] Router::register_with(
  self : Router[E],
  map_env : (@workers.Env) -> E,
) -> Unit {
  @workers.on_fetch(async fn(req, raw_env, ctx) {
    self.handle(req, map_env(raw_env), ctx)
  })
}
