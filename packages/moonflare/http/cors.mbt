///|
/// Cross-Origin Resource Sharing (CORS) configuration.
///
/// Use with `Response::with_cors(req, cors)` or `@router.Router::use_cors(cors)`.
pub(all) struct Cors {
  origins : Array[String]
  methods : Array[String]
  allowed_headers : Array[String]
  exposed_headers : Array[String]
  credentials : Bool
  max_age : Int?
}

///|
/// Build a `Cors` configuration.
///
/// Defaults to allowing all origins (`["*"]`) and standard HTTP methods.
///
/// Security: when `credentials=true`, wildcard `"*"` entries in `origins` are
/// ignored (fail-closed) rather than reflecting arbitrary `Origin` headers with
/// `Access-Control-Allow-Credentials: true`. Pass explicit allowed origins
/// (e.g. `origins=["https://app.example.com"]`) whenever `credentials=true`.
pub fn Cors::new(
  origins~ : Array[String] = ["*"],
  methods~ : Array[String] = [
    "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS",
  ],
  allowed_headers~ : Array[String] = [],
  exposed_headers~ : Array[String] = [],
  credentials~ : Bool = false,
  max_age? : Int,
) -> Cors {
  { origins, methods, allowed_headers, exposed_headers, credentials, max_age }
}

///|
/// Permissive CORS configuration allowing any origin without credentials.
pub fn Cors::permissive() -> Cors {
  Cors::new()
}

///|
fn cors_resolve_origin(self : Cors, req : Request) -> (String, Bool)? {
  let req_origin = req.header("origin")
  if self.credentials {
    // Never reflect arbitrary origins via wildcard `"*"` when credentials are enabled.
    match req_origin {
      Some(origin) if origin.length() > 0 &&
        origin != "*" &&
        self.origins.contains(origin) => Some((origin, true))
      _ => None
    }
  } else if self.origins.contains("*") {
    Some(("*", false))
  } else {
    match req_origin {
      Some(origin) =>
        if self.origins.contains(origin) {
          Some((origin, true))
        } else {
          None
        }
      None => None
    }
  }
}

///|
fn merge_vary_header(existing : String?, token : String) -> String {
  match existing {
    None => token
    Some(prev) => {
      if prev.trim().length() == 0 {
        return token
      }
      let target = token.to_lower()
      for part in prev.split(",") {
        if part.trim().to_owned().to_lower() == target {
          return prev
        }
      }
      "\{prev}, \{token}"
    }
  }
}

///|
/// Apply CORS response headers to `resp` based on the incoming `req`.
///
/// If the request's `Origin` is not permitted by `self.origins`, `resp` is
/// returned unchanged.
pub fn Cors::apply(self : Cors, req : Request, resp : Response) -> Response {
  match cors_resolve_origin(self, req) {
    None => resp
    Some((allow_origin, should_vary)) => {
      let mut out = resp.with_header(
        "access-control-allow-origin", allow_origin,
      )
      if should_vary {
        let vary = merge_vary_header(out.header("vary"), "Origin")
        out = out.with_header("vary", vary)
      }
      if self.credentials {
        out = out.with_header("access-control-allow-credentials", "true")
      }
      if self.exposed_headers.length() > 0 {
        out = out.with_header(
          "access-control-expose-headers",
          self.exposed_headers.join(", "),
        )
      }
      out
    }
  }
}

///|
/// Handle a CORS preflight `OPTIONS` request.
///
/// Returns `Some(204 No Content)` with CORS preflight headers when `req` is an
/// `OPTIONS` request containing `Origin` and `Access-Control-Request-Method`,
/// or `None` for regular requests.
pub fn Cors::preflight(self : Cors, req : Request) -> Response? {
  if req.http_method != Method::Options {
    return None
  }
  if req.header("origin") is None ||
    req.header("access-control-request-method") is None {
    return None
  }
  let base = Response::new(b"", status=204)
  match cors_resolve_origin(self, req) {
    None => Some(base)
    Some((allow_origin, should_vary)) => {
      let mut out = base.with_header(
        "access-control-allow-origin", allow_origin,
      )
      let mut vary = out.header("vary")
      if should_vary {
        vary = Some(merge_vary_header(vary, "Origin"))
      }
      if self.methods.length() > 0 {
        out = out.with_header(
          "access-control-allow-methods",
          self.methods.join(", "),
        )
      }
      if self.allowed_headers.length() > 0 {
        out = out.with_header(
          "access-control-allow-headers",
          self.allowed_headers.join(", "),
        )
      } else {
        match req.header("access-control-request-headers") {
          Some(req_headers) if req_headers.trim().length() > 0 => {
            out = out.with_header("access-control-allow-headers", req_headers)
            vary = Some(
              merge_vary_header(vary, "Access-Control-Request-Headers"),
            )
          }
          _ => ()
        }
      }
      if self.credentials {
        out = out.with_header("access-control-allow-credentials", "true")
      }
      match self.max_age {
        Some(age) =>
          out = out.with_header("access-control-max-age", age.to_string())
        None => ()
      }
      match vary {
        Some(v) => out = out.with_header("vary", v)
        None => ()
      }
      Some(out)
    }
  }
}

///|
/// Apply CORS headers to this response for the given request.
pub fn Response::with_cors(
  self : Response,
  req : Request,
  cors : Cors,
) -> Response {
  cors.apply(req, self)
}
