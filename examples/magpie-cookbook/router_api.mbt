///|
/// Authenticated Magpie user attached to incoming requests by auth middleware.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct SessionUser {
  id : String
  username : String
  plan : String
}

///|
/// Request payload for saving a new URL to a user's Magpie library.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct SaveBookmarkRequest {
  url : String
  title : String
  excerpt : String?
  starred : Bool
  tags : Array[String]
}

///|
/// Upstream oEmbed / OpenGraph metadata fetched during link preview.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct LinkPreview {
  title : String
  site_name : String
  excerpt : String
}

///|
/// Extend `@http.TypedBox` so middleware can share typed auth state with
/// downstream handlers and mounted sub-routers without unsafe casts.
extenum @http.TypedBox += {
  MagpieUser(SessionUser)
}

///|
pub let auth_user_key : @http.TypedKey[SessionUser] = @http.TypedKey::new(
  name="magpie_user",
  box=user => MagpieUser(user),
  unbox=boxed => {
    match boxed {
      MagpieUser(user) => Some(user)
      _ => None
    }
  },
)

///|
fn extract_bearer_token(req : @http.Request) -> String? {
  match req.header("authorization") {
    Some(header) =>
      if header.has_prefix("Bearer ") && header.length() > 7 {
        Some(header[7:].to_owned())
      } else {
        None
      }
    None => req.cookie("magpie_session")
  }
}

///|
/// Authenticate a request by looking up the session token in KV (or via the
/// `CachedSession` entrypoint in production) and stashing `SessionUser` on the
/// request's typed locals.
pub async fn require_auth(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
  next : async (@http.Request, AppEnv, @runtime.ExecutionContext) -> @http.Response,
) -> @http.Response raise Error {
  let token = match extract_bearer_token(req) {
    Some(t) => t
    None =>
      return @http.Response::json({ "error": "Unauthorized" }, status=401, headers=[
        ("cache-control", "private, no-store"),
      ])
  }
  let user : SessionUser? = env.sessions().get_as("session:" + token)
  match user {
    None =>
      @http.Response::json({ "error": "Session expired" }, status=401, headers=[
        ("cache-control", "private, no-store"),
      ])
    Some(u) => {
      req.set_local(auth_user_key, u)
      let resp = next(req, env, ctx)
      resp
      .with_header("cache-control", "private, no-store")
      .with_header("vary", "Cookie, Authorization")
    }
  }
}

///|
/// Fetch a remote preview using `@bindings.fetch` with Cloudflare-specific
/// `RequestInitCfProperties` caching hints and typed `Response::read_json_as()`.
pub async fn fetch_link_preview(
  target_url : String,
  env : AppEnv,
) -> LinkPreview raise Error {
  let api_key = env.preview_api_key()
  let resp = @bindings.fetch(
    "https://preview.magpie.internal/v1/extract?url=" + target_url,
    http_method="GET",
    headers={
      "authorization": "Bearer " + api_key,
      "accept": "application/json",
    },
    cf=@cf.RequestInitCfProperties::new(
      cache_everything=true,
      cache_ttl=300.0,
      polish=@cf.RequestInitCfPropertiesPolish::Lossy,
    ),
    timeout_ms=5000,
    redirect="error",
  )
  if !resp.ok() {
    let err_text = resp.read_text()
    fail("Preview service returned \{resp.status}: \{err_text}")
  }
  resp.read_json_as()
}

///|
/// Forward an incoming `@http.Request` through `@bindings.fetch_request` with
/// Cloudflare cache hints while inspecting typed `IncomingRequestCfProperties`.
pub async fn proxy_with_edge_metadata(
  req : @http.Request,
) -> @http.Response raise Error {
  let incoming = req.cf().as_incoming()
  let colo = incoming.colo.unwrap_or("unknown")
  let country = incoming.country.unwrap_or("XX")
  let proto = incoming.http_protocol.unwrap_or("HTTP/1.1")

  let upstream = @bindings.fetch_request(
    req,
    cf=@cf.RequestInitCfProperties::new(cache_everything=true, cache_ttl=60.0),
    timeout_ms=10_000,
  )
  if !upstream.ok() {
    upstream.cancel()
    return @http.Response::error("upstream unavailable", status=502)
  }
  let raw_bytes = upstream.read_bytes()
  let resp_headers = @http.Headers::new()
  resp_headers.set(
    "content-type",
    upstream.header("content-type").unwrap_or("application/octet-stream"),
  )
  resp_headers.set("x-magpie-colo", colo)
  resp_headers.set("x-magpie-country", country)
  resp_headers.set("x-magpie-proto", proto)
  @http.Response::bytes(raw_bytes, status=upstream.status, headers=resp_headers)
}

///|
/// Handle a `multipart/form-data` library import upload (e.g. Pocket / Raindrop
/// CSV or ZIP archive) using V8's native `FormData` parser (enforcing the
/// 16 MiB body cap and 1,000-part limit) and persist the archive to R2.
pub async fn handle_import_upload(
  req : @http.Request,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  let user = match req.get_local(auth_user_key) {
    Some(u) => u
    None => return @http.Response::json({ "error": "Unauthorized" }, status=401)
  }
  let form = req.form_data() catch {
    err =>
      return @http.Response::json(
        { "error": "Invalid multipart upload: \{err}" },
        status=400,
      )
  }
  let source_format = form.get_text("format").unwrap_or("html-bookmarks")
  let (filename, content_type, archive_bytes) = match form.get("archive") {
    Some(@http.FormField::File(name~, content_type~, data~)) =>
      (name, content_type, data)
    _ =>
      return @http.Response::json(
        { "error": "Missing 'archive' file part" },
        status=400,
      )
  }
  if archive_bytes.length() == 0 {
    return @http.Response::json(
      { "error": "Archive file is empty" },
      status=400,
    )
  }
  let import_id = @cf.crypto().random_uuid()
  let r2_key = "imports/\{user.id}/\{import_id}/\{filename}"
  let _ = env
    .r2_bucket()
    .put_bytes(
      r2_key,
      archive_bytes,
      options=@cf.R2PutOptions::new(
        http_metadata=@cf.R2HTTPMetadata::new(content_type~).to_js_value(),
        custom_metadata={ "user_id": user.id, "format": source_format },
      ),
    )
  @http.Response::json(
    {
      "import_id": import_id,
      "format": source_format,
      "r2_key": r2_key,
      "bytes": archive_bytes.length(),
    },
    status=202,
    headers=[("x-import-id", import_id)],
  )
}

///|
/// Build the full Magpie HTTP router combining CORS, typed auth middleware,
/// mounted sub-routers, Durable Object request forwarding, Service Binding
/// image resizing, and `FormData` uploads.
pub fn build_magpie_router() -> @router.Router[AppEnv] {
  let cors = @http.Cors::new(
    origins=["https://magpie.app", "http://localhost:5173"],
    methods=["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
    allowed_headers=["content-type", "authorization"],
    credentials=true,
    max_age=600,
  )

  let api : @router.Router[AppEnv] = @router.Router::new()
    .use_middleware(require_auth)
    .get("/me", fn(req, _env, _ctx) {
      let user = req.get_local(auth_user_key)
      match user {
        Some(u) => @http.Response::json_value(u)
        None => @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
    })
    // Proxy authenticated library requests straight into the user's UserArchive DO
    .get("/library/*rest", async fn(req, env, _ctx) {
      let user = match req.get_local(auth_user_key) {
        Some(u) => u
        None =>
          return @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
      let rest = req.param("rest").unwrap_or("")
      let archive = env.user_archive().get_by_name(user.id)
      archive.fetch_request(req.with_pathname("/" + rest))
    })
    // Save a bookmark via typed DO RPC and return 201 with &ToHeaders map literal
    .post("/articles", async fn(req, env, _ctx) {
      let user = match req.get_local(auth_user_key) {
        Some(u) => u
        None =>
          return @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
      let payload : SaveBookmarkRequest = req.json_as() catch {
        _ =>
          return @http.Response::json(
            { "error": "Invalid JSON body" },
            status=400,
          )
      }
      let archive = env.user_archive().get_by_name(user.id)
      let article_id = @cf.crypto().random_uuid()
      let saved = archive.save_article(
        article_id,
        payload.url,
        payload.title,
        payload.excerpt,
        payload.starred,
      )
      @http.Response::json_value(saved, status=201, headers={
        "x-tenant": user.id,
      })
    })
    // Forward resized image fetches to the `ResizeImage` WorkerEntrypoint
    .get("/images/:image_id", async fn(req, _env, ctx) {
      let user = match req.get_local(auth_user_key) {
        Some(u) => u
        None =>
          return @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
      let image_id = req.param("image_id").unwrap_or("")
      let width = req.url.query_int("width", 800)
      let r2_path = "users/\{user.id}/images/\{image_id}"
      let resizer = AppExports::from(ctx).resize_image(props={
        "path": r2_path,
        "width": width,
      })
      let resized = resizer.fetch("https://image.internal/")
      let cache_header = if resized.ok() {
        "private, max-age=86400"
      } else {
        "private, no-store"
      }
      resized
      .with_header("cache-control", cache_header)
      .with_header("vary", "Cookie, Authorization")
    })
    .post("/imports/upload", handle_import_upload)

  (@router.Router::new() : @router.Router[AppEnv])
  .use_cors(cors)
  .get("/health", fn(req, _env, _ctx) {
    let colo = req.cf().colo.unwrap_or("local")
    @http.Response::json({ "ok": true, "colo": colo })
  })
  .get("/read/:slug", async fn(req, env, _ctx) {
    let slug = req.param("slug").unwrap_or("")
    match find_public_article(env.db(), slug) {
      Some(article) => render_article_reader(article)
      None => @http.Response::not_found(msg="Article not found")
    }
  })
  .mount("/api/v1", api)
  .not_found(fn(_req, _env, _ctx) {
    @http.Response::json({ "error": "Not found" }, status=404)
  })
  .on_error(fn(_req, _env, _ctx, err) {
    @runtime.log_error("magpie.unhandled_error", data=Json::string("\{err}"))
    @http.Response::json({ "error": "Internal server error" }, status=500)
  })
}

///|
/// Top-level Worker `fetch` delegating directly to the Magpie router.
/// `env` is the generated typed `AppEnv`; `moonflare/vite` wraps it with
/// `AppEnv::from(raw_env)` automatically.
/// `Router::handle` is `noraise`, so `fetch` omits `raise Error`.
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @runtime.ExecutionContext,
) -> @http.Response {
  build_magpie_router().handle(req, env, ctx)
}
