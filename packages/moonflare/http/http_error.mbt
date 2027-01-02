///|
fn default_status_phrase(status : Int32) -> String {
  match status {
    400 => "Bad Request"
    401 => "Unauthorized"
    403 => "Forbidden"
    404 => "Not Found"
    405 => "Method Not Allowed"
    409 => "Conflict"
    422 => "Unprocessable Entity"
    429 => "Too Many Requests"
    500 => "Internal Server Error"
    502 => "Bad Gateway"
    503 => "Service Unavailable"
    _ => "HTTP \{status}"
  }
}

///|
/// Intentional HTTP error response that `@router.Router` converts directly into
/// an `@http.Response` inside the middleware boundary without invoking
/// `on_error` or logging an unhandled error.
pub(all) suberror HttpError {
  HttpError(status~ : Int32, message~ : String, response~ : Response?)
}

///|
/// Construct an `HttpError` with an HTTP status code, optional message (defaults
/// to a standard HTTP status phrase when empty), and optional response headers.
pub fn HttpError::new(
  status : Int32,
  message? : String = "",
  headers? : &ToHeaders,
) -> HttpError {
  let effective_msg = if message.length() == 0 {
    default_status_phrase(status)
  } else {
    message
  }
  let response = match headers {
    Some(h) => Some(Response::error(effective_msg, status~, headers=h))
    None => None
  }
  HttpError(status~, message=effective_msg, response~)
}

///|
/// Wrap a pre-built `Response` as an `HttpError` so raising it returns that
/// exact response (preserving status, headers, and body).
pub fn HttpError::from_response(response : Response) -> HttpError {
  HttpError(status=response.status, message="", response=Some(response))
}

///|
/// Construct an `HttpError` whose response is a JSON payload.
pub fn HttpError::json(
  status : Int32,
  body : @json.Json,
  headers? : &ToHeaders,
) -> HttpError {
  let response = Response::json(body, status~, headers?)
  let message = match body {
    Object(m) =>
      match m.get("message") {
        Some(String(s)) => s
        _ =>
          match m.get("error") {
            Some(String(s)) => s
            _ => default_status_phrase(status)
          }
      }
    _ => default_status_phrase(status)
  }
  HttpError(status~, message~, response=Some(response))
}

///|
/// Construct an `HttpError` whose response is a JSON-encoded value.
pub fn[T : @json.ToJson] HttpError::json_value(
  status : Int32,
  body : T,
  headers? : &ToHeaders,
) -> HttpError {
  HttpError::json(status, @json.ToJson::to_json(body), headers?)
}

///|
/// Return the HTTP status code.
pub fn HttpError::status(self : HttpError) -> Int32 {
  match self {
    HttpError(status~, ..) => status
  }
}

///|
/// Return the error message.
pub fn HttpError::message(self : HttpError) -> String {
  match self {
    HttpError(message~, ..) => message
  }
}

///|
/// Convert this error into an `@http.Response`, returning the attached response
/// when present or a plain-text error response with the effective message.
pub fn HttpError::to_response(self : HttpError) -> Response {
  match self {
    HttpError(status~, message~, response~) =>
      match response {
        Some(r) => r
        None => {
          let effective_msg = if message.length() == 0 {
            default_status_phrase(status)
          } else {
            message
          }
          Response::error(effective_msg, status~)
        }
      }
  }
}

///|
pub impl Show for HttpError with output(self, logger) {
  match self {
    HttpError(status~, message~, ..) =>
      if message.length() == 0 {
        logger.write_string("HttpError(\{status})")
      } else {
        logger.write_string("HttpError(\{status}: \{message})")
      }
  }
}
