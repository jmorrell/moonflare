///|
/// Authenticated user attached to incoming requests by auth middleware.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct SessionUser {
  id : String
  username : String
  plan : String
}

///|
/// Validated HTTP(S) URL newtype: decoded and verified during `req.json_as()`
/// without shipping a runtime schema library.
#derive(Eq, Debug)
pub struct HttpUrl(String)

///|
pub fn HttpUrl::as_str(self : HttpUrl) -> String {
  self.0
}

///|
pub impl @json.ToJson for HttpUrl with to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for HttpUrl with from_json(json, path) {
  let raw : String = @json.from_json(json, path~)
  let trimmed = raw.trim().to_owned()
  guard trimmed.has_prefix("https://") || trimmed.has_prefix("http://") else {
    raise @json.JsonDecodeError(
      (path, "must be an http:// or https:// URL"),
    )
  }
  guard trimmed.length() <= 2048 else {
    raise @json.JsonDecodeError((path, "URL must be at most 2048 characters"))
  }
  HttpUrl(trimmed)
}

///|
/// Validated email address newtype enforced at JSON decode time.
#derive(Eq, Debug)
pub struct EmailAddress(String)

///|
pub fn EmailAddress::as_str(self : EmailAddress) -> String {
  self.0
}

///|
pub impl @json.ToJson for EmailAddress with to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for EmailAddress with from_json(json, path) {
  let raw : String = @json.from_json(json, path~)
  let trimmed = raw.trim().to_owned()
  let parts : Array[String] = trimmed
    .split("@")
    .map(fn(s) { s.to_owned() })
    .collect()
  guard parts.length() == 2 &&
    parts[0].length() > 0 &&
    parts[1].contains(".") &&
    !trimmed.contains(" ") else {
    raise @json.JsonDecodeError((path, "must be a valid email address"))
  }
  EmailAddress(trimmed)
}

///|
/// Validated non-empty trimmed title newtype.
#derive(Eq, Debug)
pub struct NonEmptyTitle(String)

///|
pub fn NonEmptyTitle::as_str(self : NonEmptyTitle) -> String {
  self.0
}

///|
pub impl @json.ToJson for NonEmptyTitle with to_json(self) {
  Json::string(self.0)
}

///|
pub impl @json.FromJson for NonEmptyTitle with from_json(json, path) {
  let raw : String = @json.from_json(json, path~)
  let trimmed = raw.trim().to_owned()
  guard trimmed.length() > 0 && trimmed.length() <= 200 else {
    raise @json.JsonDecodeError(
      (path, "title must be between 1 and 200 characters"),
    )
  }
  NonEmptyTitle(trimmed)
}

///|
/// Zero-dependency derived JSON payload for saving a bookmark (`#derive(FromJson)`).
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct SaveBookmarkRequest {
  url : String
  title : String
  excerpt : String?
  starred : Bool
  tags : Array[String]
}

///|
/// Minimal zero-dependency typed JSON handler: `#derive(FromJson)` + `req.json_as()`.
pub async fn handle_quick_save(
  req : @http.Request,
  _env : AppEnv,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  let body : SaveBookmarkRequest = req.json_as() catch {
    _ => return @http.Response::json({ "error": "Invalid JSON body" }, status=400)
  }
  @http.Response::json_value(body, status=201)
}

///|
/// Validated bookmark creation payload combining `#derive(FromJson)` with
/// custom validated newtypes (`HttpUrl`, `NonEmptyTitle`, `EmailAddress`).
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct CreateBookmarkInput {
  url : HttpUrl
  title : NonEmptyTitle
  excerpt : String?
  starred : Bool
  tags : Array[String]
  notify_email : EmailAddress?
}

///|
/// Decode and validate a JSON request body, turning `@json.JsonDecodeError`
/// into a structured field-level HTTP 400 error response.
pub async fn[T : @json.FromJson] decode_json_input(
  req : @http.Request,
) -> Result[T, @http.Response] {
  let decoded : T = req.json_as() catch {
    @json.JsonDecodeError((path, message)) =>
      return Err(
        @http.Response::json(
          {
            "error": "validation_failed",
            "field": path.to_string(),
            "message": message,
          },
          status=400,
        ),
      )
    err =>
      return Err(
        @http.Response::json(
          { "error": "invalid_json", "message": "\{err}" },
          status=400,
        ),
      )
  }
  Ok(decoded)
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
/// Typed key for sharing authenticated user state with downstream handlers
/// and mounted sub-routers without unsafe casts.
pub let auth_user_key : @http.TypedKey[SessionUser] = @http.TypedKey::new(
  "session_user",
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
    None => req.cookie("app_session")
  }
}

///|
/// Authenticate a request by looking up the session token in KV and stashing
/// `SessionUser` on the request's typed locals.
pub async fn require_auth(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
  next : async (@http.Request, AppEnv, @workers.ExecutionContext) -> @http.Response,
) -> @http.Response raise Error {
  let token = match extract_bearer_token(req) {
    Some(t) => t
    None =>
      return @http.Response::json(
        { "error": "Unauthorized" },
        status=401,
        headers={ "cache-control": "private, no-store" },
      )
  }
  let user : SessionUser? = env.sessions().get_as("session:" + token)
  match user {
    None =>
      @http.Response::json({ "error": "Session expired" }, status=401, headers={
        "cache-control": "private, no-store",
      })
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
/// Fetch a remote preview using `@http.fetch` (`&FetchInput`) with
/// Cloudflare-specific `RequestInitCfProperties` edge hints (bare enum
/// shorthand `polish=Lossy`), timeout, redirect guard, and `resp.read_json_as()`.
pub async fn fetch_link_preview(
  target_url : String,
  env : AppEnv,
) -> LinkPreview raise Error {
  let api_key = env.preview_api_key()
  let resp = @http.fetch(
    "https://preview.example.com/v1/extract?url=" + target_url,
    headers={
      "authorization": "Bearer " + api_key,
      "accept": "application/json",
    },
    cf=@cf.RequestInitCfProperties::new(
      cache_everything=true,
      cache_ttl=300.0,
      polish=Lossy,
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
/// Forward an incoming `@http.Request` directly through `@http.fetch`
/// (`&FetchInput` accepts `String`, `@http.Url`, or `@http.Request`), while
/// inspecting typed `IncomingRequestCfProperties`.
pub async fn proxy_with_edge_metadata(
  req : @http.Request,
) -> @http.Response raise Error {
  let cf = req.cf()
  let colo = cf.colo.unwrap_or("unknown")
  let country = cf.country.unwrap_or("XX")
  let proto = cf.http_protocol.unwrap_or("HTTP/1.1")

  let upstream = @http.fetch(
    req,
    cf=@cf.RequestInitCfProperties::new(cache_everything=true, cache_ttl=60.0),
    timeout_ms=10_000,
  )
  if !upstream.ok() {
    upstream.cancel()
    return @http.Response::error("upstream unavailable", status=502)
  }
  upstream
  .with_header("x-edge-colo", colo)
  .with_header("x-edge-country", country)
  .with_header("x-edge-proto", proto)
}

///|
/// Handle a `multipart/form-data` bookmark import upload using V8's native
/// `FormData` parser (enforcing the 16 MiB body cap and 1,000-part limit)
/// and persist the archive to R2.
pub async fn handle_import_upload(
  req : @http.Request,
  env : AppEnv,
  _ctx : @workers.ExecutionContext,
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
    Some(File(name~, content_type~, data~)) => (name, content_type, data)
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
    .storage()
    .put_bytes(
      r2_key,
      archive_bytes,
      options=@cf.R2PutOptions::new(
        http_metadata=@cf.R2HTTPMetadata::new(content_type~),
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
    headers={ "x-import-id": import_id },
  )
}

///|
/// Build the full HTTP router combining CORS, typed auth middleware,
/// mounted sub-routers, validated JSON decoding, Durable Object forwarding,
/// `WorkerEntrypoint` image resizing, and `FormData` uploads.
pub fn build_app_router() -> @router.Router[AppEnv] {
  let cors = @http.Cors::new(
    origins=["https://app.example.com", "http://localhost:5173"],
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
    // Proxy authenticated vault requests straight into the user's UserVault DO
    .get("/vault/*rest", async fn(req, _env, ctx) {
      let user = match req.get_local(auth_user_key) {
        Some(u) => u
        None =>
          return @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
      let rest = req.param("rest").unwrap_or("")
      let vault = AppExports::from(ctx).user_vault().get_by_name(user.id)
      vault.fetch(req.with_pathname("/" + rest))
    })
    // Validate JSON via custom FromJson newtypes and persist via typed DO RPC
    .post("/bookmarks", async fn(req, _env, ctx) {
      let user = match req.get_local(auth_user_key) {
        Some(u) => u
        None =>
          return @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
      let payload : CreateBookmarkInput = match decode_json_input(req) {
        Ok(v) => v
        Err(bad_req) => return bad_req
      }
      let vault = AppExports::from(ctx).user_vault().get_by_name(user.id)
      let bookmark_id = @cf.crypto().random_uuid()
      let saved = vault.save_bookmark(
        bookmark_id,
        payload.url.as_str(),
        payload.title.as_str(),
        payload.excerpt,
        payload.starred,
      )
      @http.Response::json_value(saved, status=201, headers={
        "x-tenant": user.id,
      })
    })
    // Forward resized image fetches to the `ImageResizer` WorkerEntrypoint
    .get("/images/:image_id", async fn(req, _env, ctx) {
      let user = match req.get_local(auth_user_key) {
        Some(u) => u
        None =>
          return @http.Response::json({ "error": "Unauthorized" }, status=401)
      }
      let image_id = req.param("image_id").unwrap_or("")
      let width = req.url.query_int("width", 800)
      let r2_path = "users/\{user.id}/images/\{image_id}"
      let resizer = AppExports::from(ctx).image_resizer(props={
        "path": r2_path,
        "width": width,
      })
      let resized = resizer.fetch("https://images.example.com/")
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

  let app : @router.Router[AppEnv] = @router.Router::new()
  app
  .use_cors(cors)
  .get("/health", fn(req, _env, _ctx) {
    let colo = req.cf().colo.unwrap_or("local")
    @http.Response::json({ "ok": true, "colo": colo })
  })
  .post("/validate-bookmark", async fn(req, _env, _ctx) {
    match (decode_json_input(req) : Result[CreateBookmarkInput, @http.Response]) {
      Ok(input) => @http.Response::json_value(input)
      Err(bad_req) => bad_req
    }
  })
  .get("/bookmarks/:slug", async fn(req, env, _ctx) {
    let slug = req.param("slug").unwrap_or("")
    match find_public_bookmark(env.db(), slug) {
      Some(bookmark) => render_bookmark_page(bookmark)
      None => @http.Response::not_found(msg="Bookmark not found")
    }
  })
  .mount("/api/v1", api)
  .not_found(fn(_req, _env, _ctx) {
    @http.Response::json({ "error": "Not found" }, status=404)
  })
  .on_error(fn(_req, _env, _ctx, err) {
    @workers.log_error("app.unhandled_error", data=Json::string("\{err}"))
    @http.Response::json({ "error": "Internal server error" }, status=500)
  })
}

///|
let app : @router.Router[AppEnv] = build_app_router()

///|
/// Top-level Worker `fetch` delegating directly to the hoisted router.
/// `env` is the generated typed `AppEnv`; `moonflare/vite` wraps it with
/// `AppEnv::from(raw_env)` automatically.
/// `Router::handle` is `noraise`, so `fetch` omits `raise Error`.
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
