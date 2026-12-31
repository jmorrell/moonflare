///|
/// Decode the request body as typed JSON using `@json.FromJson`.
pub async fn[T : @json.FromJson] Request::json_as(
  self : Request,
) -> T raise Error {
  let parsed = self.json()
  @json.from_json(parsed)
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
