///|
/// MoonFlare Worker demonstrating a formally verified RBAC + tenant-isolation
/// policy (`examples/verified-auth/policy`).
///
/// Demo auth headers (replace with verified JWT/session lookup in production):
///   - `x-tenant-id`: tenant slug (`acme`, `globex`, `initech`) or positive integer
///   - `x-role`: `viewer` | `editor` | `admin` | `super_admin`
///   - `x-revoked`: `true` | `1`
///   - `x-read-only`: `true` | `1`
///   - `x-delegated-tenant`: optional tenant slug or positive integer for cross-tenant reads
let actor_key : @http.TypedKey[@policy.Actor] = @http.TypedKey::new(
  "auth_actor",
)

///|
fn parse_bool_header(value : String?) -> Bool {
  match value {
    Some("true") | Some("1") | Some("yes") => true
    _ => false
  }
}

///|
/// Maps canonical tenant slugs or positive decimal IDs to `Int32`.
/// The verified policy operates on `Int32` IDs because the current Why3 prelude
/// does not model `String` equality.
fn parse_tenant_id(raw : String) -> Int32? {
  match raw {
    "acme" => Some(100)
    "globex" => Some(200)
    "initech" => Some(300)
    _ => {
      let mut acc : Int32 = 0
      let mut saw_digit = false
      for ch in raw {
        if ch >= '0' && ch <= '9' {
          let digit = ch.to_int() - '0'.to_int()
          if acc > 214748364 || (acc == 214748364 && digit > 7) {
            return None
          }
          acc = acc * 10 + digit
          saw_digit = true
        } else {
          return None
        }
      }
      if saw_digit && acc > 0 {
        Some(acc)
      } else {
        None
      }
    }
  }
}

///|
fn parse_role(raw : String) -> @policy.Role? {
  match raw {
    "viewer" => Some(Viewer)
    "editor" => Some(Editor)
    "admin" => Some(Admin)
    "super_admin" | "superadmin" => Some(SuperAdmin)
    _ => None
  }
}

///|
fn extract_actor(req : @http.Request) -> @policy.Actor? {
  let tenant_id = match req.header("x-tenant-id") {
    Some(raw) =>
      match parse_tenant_id(raw) {
        Some(id) => id
        None => return None
      }
    None => return None
  }
  let role = match req.header("x-role") {
    Some(raw) =>
      match parse_role(raw) {
        Some(r) => r
        None => return None
      }
    None => return None
  }
  let delegated_tenant_id = match req.header("x-delegated-tenant") {
    Some(raw) => parse_tenant_id(raw)
    None => None
  }
  Some({
    tenant_id,
    role,
    revoked: parse_bool_header(req.header("x-revoked")),
    read_only: parse_bool_header(req.header("x-read-only")),
    delegated_tenant_id,
  })
}

///|
fn resource_from_request(
  req : @http.Request,
  tenant_id : Int32,
) -> @policy.Resource {
  {
    tenant_id,
    public_read: parse_bool_header(req.query("public")),
    archived: parse_bool_header(req.query("archived")),
    locked: parse_bool_header(req.query("locked")),
  }
}

///|
fn json_error(
  status : Int32,
  code : String,
  message : String,
) -> @http.Response {
  @http.Response::json(
    { "ok": false, "error": code, "message": message },
    status~,
  )
}

///|
/// Evaluates the formally verified policy for a tenant-scoped action.
fn authorize_request(
  req : @http.Request,
  action : @policy.Action,
  resource : @policy.Resource,
) -> @http.Response? {
  match req.get_local(actor_key) {
    None =>
      Some(
        json_error(401, "unauthenticated", "Missing or invalid auth context"),
      )
    Some(actor) =>
      match @policy.evaluate(actor, action, resource) {
        Allow => None
        Deny(reason) => Some(json_error(403, reason.code(), reason.message()))
      }
  }
}

///|
fn resolve_route_tenant(req : @http.Request) -> Result[Int32, @http.Response] {
  match req.param("tenant") {
    Some(slug) =>
      match parse_tenant_id(slug) {
        Some(id) => Ok(id)
        None =>
          Err(json_error(400, "invalid_tenant", "Unknown tenant identifier"))
      }
    None =>
      Err(json_error(400, "missing_tenant", "Missing tenant route parameter"))
  }
}

///|
let app : @router.Router[AppEnv] = @router.Router::new()
  .use_middleware(async fn(req, env, ctx, next) {
    if req.url.pathname == "/health" {
      next(req, env, ctx)
    } else {
      match extract_actor(req) {
        Some(actor) => {
          req.set_local(actor_key, actor)
          next(req, env, ctx)
        }
        None =>
          json_error(
            401, "unauthenticated", "Provide valid x-tenant-id and x-role headers",
          )
      }
    }
  })
  .get("/health", (_req, env : AppEnv, _ctx) => {
    let app_name = env.app_name()
    @http.Response::json({ "ok": true, "app": app_name })
  })
  .get("/api/tenants/:tenant/docs/:id", fn(req, _env : AppEnv, _ctx) {
    match resolve_route_tenant(req) {
      Err(resp) => resp
      Ok(tenant_id) => {
        let resource = resource_from_request(req, tenant_id)
        match authorize_request(req, Read, resource) {
          Some(denied) => denied
          None => {
            let id = req.param("id").unwrap_or("unknown")
            @http.Response::json({
              "ok": true,
              "action": "read",
              "tenant_id": tenant_id,
              "doc_id": id,
              "public_read": resource.public_read,
              "archived": resource.archived,
              "locked": resource.locked,
            })
          }
        }
      }
    }
  })
  .put("/api/tenants/:tenant/docs/:id", fn(req, _env : AppEnv, _ctx) {
    match resolve_route_tenant(req) {
      Err(resp) => resp
      Ok(tenant_id) => {
        let resource = resource_from_request(req, tenant_id)
        match authorize_request(req, Write, resource) {
          Some(denied) => denied
          None => {
            let id = req.param("id").unwrap_or("unknown")
            @http.Response::json({
              "ok": true,
              "action": "write",
              "tenant_id": tenant_id,
              "doc_id": id,
            })
          }
        }
      }
    }
  })
  .delete("/api/tenants/:tenant/docs/:id", fn(req, _env : AppEnv, _ctx) {
    match resolve_route_tenant(req) {
      Err(resp) => resp
      Ok(tenant_id) => {
        let resource = resource_from_request(req, tenant_id)
        match authorize_request(req, Delete, resource) {
          Some(denied) => denied
          None => {
            let id = req.param("id").unwrap_or("unknown")
            @http.Response::json({
              "ok": true,
              "action": "delete",
              "tenant_id": tenant_id,
              "doc_id": id,
            })
          }
        }
      }
    }
  })
  .post("/api/tenants/:tenant/billing", fn(req, _env : AppEnv, _ctx) {
    match resolve_route_tenant(req) {
      Err(resp) => resp
      Ok(tenant_id) => {
        let resource = resource_from_request(req, tenant_id)
        match authorize_request(req, ManageBilling, resource) {
          Some(denied) => denied
          None =>
            @http.Response::json({
              "ok": true,
              "action": "manage_billing",
              "tenant_id": tenant_id,
            })
        }
      }
    }
  })

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> @http.Response {
  app.handle(req, env, ctx)
}
