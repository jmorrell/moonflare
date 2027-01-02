///|
fn strip_json_nulls(value : @json.Json) -> @json.Json {
  match value {
    Object(map) => {
      let out : Map[String, @json.Json] = Map([])
      for k, v in map {
        match v {
          Null => ()
          _ => out.set(k, strip_json_nulls(v))
        }
      }
      @json.Json::object(out)
    }
    Array(arr) => {
      let out : Array[@json.Json] = Array(capacity=arr.length())
      for item in arr {
        out.push(strip_json_nulls(item))
      }
      @json.Json::array(out)
    }
    other => other
  }
}

///|
fn[T : @json.FromJson] decode_json_text(
  raw : String,
  strip_nulls : Bool,
) -> T raise Error {
  let parsed = @cf_sys.parse_json(raw) catch {
    err =>
      raise HttpError::json(400, {
        "error": "invalid_json",
        "message": err.message(),
      })
  }
  let effective = if strip_nulls { strip_json_nulls(parsed) } else { parsed }
  @json.from_json(effective) catch {
    @json.JsonDecodeError((_, msg)) as err =>
      raise HttpError::json(400, {
        "error": "validation_error",
        "message": if msg.length() > 0 { msg } else { err.to_string() },
      })
  }
}

///|
/// Decode the request body as typed JSON using `@json.FromJson`.
pub async fn[T : @json.FromJson] Request::json_as(
  self : Request,
) -> T raise Error {
  let parsed = self.json()
  @json.from_json(parsed)
}

///|
/// Read the request body as JSON, optionally recursively stripping `Json::null()`
/// object keys, and decode it as `T`. Invalid JSON or decode failures raise a
/// `400` `HttpError::json` with `"error": "invalid_json" | "validation_error"`.
pub async fn[T : @json.FromJson] Request::json_or_400(
  self : Request,
  strip_nulls? : Bool = false,
) -> T raise Error {
  let raw = self.text()
  decode_json_text(raw, strip_nulls)
}

///|
/// Parse and decode raw UTF-8 JSON bytes as `T` (useful after HMAC webhook
/// signature verification). Optionally recursively strips `Json::null()` object
/// keys. Raises a `400` `HttpError::json` on invalid JSON or decode failure.
pub fn[T : @json.FromJson] decode_json_bytes(
  bytes : Bytes,
  strip_nulls? : Bool = false,
) -> T raise Error {
  decode_json_text(@cf_sys.decode_utf8_lossy(bytes), strip_nulls)
}

///|
/// Build a JSON response from any value implementing `ToJson`.
pub fn[T : @json.ToJson] Response::json_value(
  value : T,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  Response::json(@json.ToJson::to_json(value), status~, headers?)
}

///|
/// Asynchronously decode the response body as typed JSON using `@json.FromJson`.
pub async fn[T : @json.FromJson] Response::read_json_as(
  self : Response,
) -> T raise Error {
  @json.from_json(self.read_json())
}
