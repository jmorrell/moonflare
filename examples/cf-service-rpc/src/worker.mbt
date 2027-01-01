///|
/// Strongly-typed RPC request payload marshalled across the `WorkerEntrypoint`
/// service binding boundary via `#derive(ToJson, FromJson)`.
#derive(ToJson, FromJson, Eq)
pub(all) struct CalcInput {
  op : String
  a : Int
  b : Int
}

///|
/// Strongly-typed RPC response payload returned by `MathService::compute`.
#derive(ToJson, FromJson, Eq)
pub(all) struct CalcResult {
  op : String
  value : Int
  label : String
}

///|
/// Named `WorkerEntrypoint` exported as `MathService` in `cloudflare.config.ts`.
pub struct MathService {
  ctx : @workers.ExecutionContext
}

///|
pub impl @workers.WorkerEntrypoint for MathService

///|
pub fn MathService::init(
  ctx : @workers.ExecutionContext,
  _env : AppEnv,
) -> MathService {
  { ctx, }
}

///|
/// Workers RPC method: add two 32-bit integers.
pub fn MathService::add(self : MathService, a : Int, b : Int) -> Int {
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
fn json_error(message : String, status~ : Int = 400) -> @http.Response {
  @http.Response::json({ "error": message }, status~)
}

///|
fn query_int_strict(req : @http.Request, key : String, default_val : Int) -> Int? {
  match req.query(key) {
    None => Some(default_val)
    Some(raw) => @workers.parse_int(raw)
  }
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  match (req.http_method, req.url.pathname) {
    (Get, "/add") => {
      let a = match query_int_strict(req, "a", 0) {
        Some(v) => v
        None => return json_error("invalid integer query parameter: a")
      }
      let b = match query_int_strict(req, "b", 0) {
        Some(v) => v
        None => return json_error("invalid integer query parameter: b")
      }
      let sum = env.math().add(a, b) catch {
        _ => return json_error("MathService RPC failed", status=502)
      }
      @http.Response::json({ "a": a, "b": b, "sum": sum })
    }
    (Post, "/compute") => {
      let input : CalcInput = req.json_as() catch {
        err => return json_error("invalid CalcInput payload: \{err}")
      }
      let res = env.math().compute(input) catch {
        @workers.CfError::CfError(msg, ..) =>
          match msg.split_once("CALC_BAD_INPUT: ") {
            Some((_, detail)) => return json_error(detail.to_owned(), status=400)
            None => return json_error("MathService RPC failed", status=502)
          }
        _ => return json_error("MathService RPC failed", status=502)
      }
      @http.Response::json_value(res)
    }
    (Get, "/") =>
      @http.Response::text(
        "MoonFlare WorkerEntrypoint RPC demo",
        status=200,
      )
    _ => @http.Response::not_found()
  }
}
