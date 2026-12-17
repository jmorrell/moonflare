///|
/// Strongly-typed RPC request payload marshalled across the `WorkerEntrypoint`
/// service binding boundary via `#derive(ToJson, FromJson)`.
#derive(ToJson, FromJson, Eq)
pub(all) struct CalcInput {
  op : String
  a : Int32
  b : Int32
}

///|
/// Strongly-typed RPC response payload returned by `MathService::compute`.
#derive(ToJson, FromJson, Eq)
pub(all) struct CalcResult {
  op : String
  value : Int32
  label : String
}

///|
/// Named `WorkerEntrypoint` exported as `MathService` in `cloudflare.config.ts`.
pub struct MathService {
  ctx : @runtime.ExecutionContext
}

///|
pub impl @bindings.WorkerEntrypoint for MathService with init(ctx, _env) {
  { ctx, }
}

///|
/// Workers RPC method: add two 32-bit integers.
pub fn MathService::add(self : MathService, a : Int32, b : Int32) -> Int32 {
  let _ = self.ctx
  a + b
}

///|
/// Workers RPC method: perform a structured arithmetic operation.
pub fn MathService::compute(
  self : MathService,
  input : CalcInput,
) -> CalcResult raise Error {
  let _ = self.ctx
  let value = match input.op {
    "add" => input.a + input.b
    "sub" => input.a - input.b
    "mul" => input.a * input.b
    "div" =>
      if input.b == 0 {
        fail("CALC_BAD_INPUT: division by zero")
      } else if input.a == -2147483648 && input.b == -1 {
        fail("CALC_BAD_INPUT: integer overflow: INT32_MIN / -1")
      } else {
        input.a / input.b
      }
    _ => fail("CALC_BAD_INPUT: unknown op: \{input.op}")
  }
  {
    op: input.op,
    value,
    label: "\{input.a} \{input.op} \{input.b} = \{value}",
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
fn query_int_strict(
  url : @http.Url,
  key : String,
  default_val : Int32,
) -> Int32? {
  match url.query_get(key) {
    None => Some(default_val)
    Some(raw) => @runtime.parse_int(raw)
  }
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/add") => {
      let a = match query_int_strict(req.url, "a", 0) {
        Some(v) => v
        None => return json_error("invalid integer query parameter: a")
      }
      let b = match query_int_strict(req.url, "b", 0) {
        Some(v) => v
        None => return json_error("invalid integer query parameter: b")
      }
      let sum = env.math().add(a, b) catch {
        _ => return json_error("MathService RPC failed", status=502)
      }
      @http.Response::json(
        Json::object(
          Map([
            ("a", Json::number(a.to_double())),
            ("b", Json::number(b.to_double())),
            ("sum", Json::number(sum.to_double())),
          ]),
        ),
      )
    }
    (@http.Method::Post, "/compute") => {
      let raw = req.json() catch {
        @runtime.HostError(msg) =>
          return json_error("invalid JSON body: \{msg}")
      }
      let input : CalcInput = @json.from_json(raw) catch {
        err => return json_error("invalid CalcInput payload: \{err}")
      }
      let res = env.math().compute(input) catch {
        @runtime.HostError(msg) =>
          match msg.split_once("CALC_BAD_INPUT: ") {
            Some((_, detail)) => return json_error(detail.to_owned(), status=400)
            None => return json_error("MathService RPC failed", status=502)
          }
        _ => return json_error("MathService RPC failed", status=502)
      }
      @http.Response::json_value(res)
    }
    (@http.Method::Get, "/") =>
      @http.Response::text(
        "MoonFlare WorkerEntrypoint RPC + standalone .mbt?wasm compute demo",
        status=200,
      )
    _ => @http.Response::not_found()
  }
}
