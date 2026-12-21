///|
/// A Cloudflare WorkflowEntrypoint orchestrated completely in MoonBit.
pub struct OrderWorkflow {
  ctx : @runtime.ExecutionContext
  env : @runtime.Env
}

///|
pub impl @bindings.WorkflowEntrypoint for OrderWorkflow with init(ctx, env) {
  { ctx, env }
}

///|
fn object_string_or(obj : Map[String, Json], key : String, fallback : String) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => fallback
  }
}

///|
/// Test-only in-isolate attempt counter used by `worker.test.ts` (via
/// `/orders/attempts`) to assert retry counts locally. In production, workflow
/// steps and HTTP handlers may run in separate isolates — persist counters in
/// KV or a Durable Object instead.
let validate_attempts : Map[String, Int32] = Map([])

///|
fn bump_validate_attempts(instance_id : String) -> Int32 {
  let next = match validate_attempts.get(instance_id) {
    Some(n) => n + 1
    None => 1
  }
  validate_attempts.set(instance_id, next)
  next
}

///|
pub async fn OrderWorkflow::run(
  self : OrderWorkflow,
  event : @bindings.WorkflowEvent,
  step : @bindings.WorkflowStep,
) -> Json raise Error {
  let _ = self
  let top_fail_mode = match event.payload {
    Object(obj) => object_string_or(obj, "failMode", "")
    _ => ""
  }
  if top_fail_mode == "run-non-retryable" {
    raise @bindings.NonRetryableError("fatal top-level error")
  }
  if top_fail_mode == "catch-non-retryable" {
    let caught_msg : String = try {
      let _ = step.do_step(
        "validate-order",
        config=@bindings.WorkflowStepConfig::new(
          retries_limit=3,
          retries_delay="10 milliseconds",
        ),
        async fn(_step_ctx) {
          let _ = bump_validate_attempts(event.instance_id)
          raise @bindings.NonRetryableError("invalid payment method")
        },
      )
      ""
    } catch {
      @bindings.NonRetryableError(msg) => msg
      err => "unexpected: \{err}"
    }
    return Json::object(
      Map([
        ("caught", Json::boolean(true)),
        ("reason", Json::string(caught_msg)),
      ]),
    )
  }
  let validated : @json.Json = step.do_step(
    "validate-order",
    config=@bindings.WorkflowStepConfig::new(
      retries_limit=3,
      retries_delay="10 milliseconds",
    ),
    async fn(step_ctx) {
      let recorded_attempts = bump_validate_attempts(event.instance_id)
      let payload_obj = match event.payload {
        Object(obj) => obj
        _ => fail("order payload must be a JSON object")
      }
      let fail_mode = object_string_or(payload_obj, "failMode", "")
      if fail_mode == "non-retryable" {
        raise @bindings.NonRetryableError("invalid payment method")
      }
      if fail_mode == "retry-once" && recorded_attempts == 1 {
        fail("transient validation failure")
      }
      let order_id = match payload_obj.get("orderId") {
        Some(String(s)) => s
        _ => fail("order payload is missing orderId")
      }
      let amount = match payload_obj.get("amount") {
        Some(Number(n, ..)) => n
        _ => fail("order payload is missing amount")
      }
      let out : Map[String, Json] = Map([])
      out.set("orderId", Json::string(order_id))
      out.set("amount", Json::number(amount))
      out.set("attempt", Json::number(step_ctx.attempt.to_double()))
      Json::object(out)
    },
  )
  step.sleep("cooldown", "1 second")
  let approval = step.wait_for_event(
    "await-approval",
    "order-approved",
    timeout="1 minute",
  )
  let approved_by = match approval.payload {
    Object(obj) => object_string_or(obj, "approvedBy", "manager")
    _ => "manager"
  }
  let order_id = match validated {
    Object(obj) => object_string_or(obj, "orderId", "unknown")
    _ => "unknown"
  }
  step.do_step(
    "finalize-order",
    config=@bindings.WorkflowStepConfig::new(
      retries_limit=2,
      retries_delay="1 second",
    ),
    async fn(step_ctx) {
      let out : Map[String, Json] = Map([])
      out.set("orderId", Json::string(order_id))
      out.set("approvedBy", Json::string(approved_by))
      out.set("status", Json::string("completed"))
      out.set("attempt", Json::number(step_ctx.attempt.to_double()))
      Json::object(out)
    },
  )
}

///|
fn json_error(message : String, status~ : Int32 = 400) -> @http.Response {
  @http.Response::json(
    Json::object(Map([("error", Json::string(message))])),
    status~,
  )
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response {
  match (req.http_method, req.url.pathname) {
    (@http.Method::Post, "/orders") => {
      let payload = req.json() catch {
        @runtime.HostError(msg) =>
          return json_error("invalid JSON body: \{msg}")
      }
      let instance_id = match payload {
        Object(obj) =>
          match obj.get("id") {
            Some(String(s)) => Some(s)
            _ => None
          }
        _ => None
      }
      let wf = env.order_workflow() catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.create(
        options=@cf.WorkflowInstanceCreateOptions::new(
          id?=instance_id,
          params=payload,
        ),
      ) catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      let id = instance.id() catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(Json::object(Map([("id", Json::string(id))])))
    }
    (@http.Method::Get, "/orders/attempts") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let count = match validate_attempts.get(id) {
        Some(n) => n
        None => 0
      }
      @http.Response::json(
        Json::object(
          Map([
            ("id", Json::string(id)),
            ("attempts", Json::number(count.to_double())),
          ]),
        ),
      )
    }
    (@http.Method::Get, "/orders/status") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let wf = env.order_workflow() catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.get(id) catch {
        CfError(msg) => return json_error(msg, status=404)
      }
      let status = instance.status() catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(ToJson::to_json(status))
    }
    (@http.Method::Post, "/orders/approve") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let payload = req.json() catch {
        @runtime.HostError(msg) =>
          return json_error("invalid JSON body: \{msg}")
      }
      let wf = env.order_workflow() catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.get(id) catch {
        CfError(msg) => return json_error(msg, status=404)
      }
      instance.send_event_value(type_="order-approved", payload) catch {
        CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(
        Json::object(
          Map([
            ("ok", Json::boolean(true)),
            ("id", Json::string(id)),
          ]),
        ),
      )
    }
    _ => @http.Response::not_found()
  }
}
