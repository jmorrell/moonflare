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
        fail("division by zero")
      } else {
        input.a / input.b
      }
    _ => fail("unknown op: \{input.op}")
  }
  {
    op: input.op,
    value,
    label: "\{input.a} \{input.op} \{input.b} = \{value}",
  }
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/add") => {
      let a = req.url.query_int("a", 0)
      let b = req.url.query_int("b", 0)
      let sum = env.math().add(a, b)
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
      let raw = req.json()
      let input : CalcInput = @json.from_json(raw)
      let res = env.math().compute(input)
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
