///|
/// A Cloudflare WorkflowEntrypoint orchestrated completely in MoonBit.
pub struct OrderWorkflow {
  ctx : @workers.ExecutionContext
  env : AppEnv
}

///|
pub impl @workers.WorkflowEntrypoint for OrderWorkflow

///|
pub fn OrderWorkflow::init(
  ctx : @workers.ExecutionContext,
  env : AppEnv,
) -> OrderWorkflow {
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
let validate_attempts : Map[String, Int] = Map([])

///|
fn bump_validate_attempts(instance_id : String) -> Int {
  let next = validate_attempts.get(instance_id).unwrap_or(0) + 1
  validate_attempts.set(instance_id, next)
  next
}

///|
pub async fn OrderWorkflow::run(
  self : OrderWorkflow,
  event : @workers.WorkflowEvent,
  step : @workers.WorkflowStep,
) -> Json raise Error {
  let _ = self
  let top_fail_mode = match event.payload {
    Object(obj) => object_string_or(obj, "failMode", "")
    _ => ""
  }
  if top_fail_mode == "run-non-retryable" {
    raise @workers.NonRetryableError("fatal top-level error")
  }
  if top_fail_mode == "catch-non-retryable" {
    let caught_msg : String = try {
      let _ = step.do_step(
        "validate-order",
        config=@workers.WorkflowStepConfig::new(
          retries_limit=3,
          retries_delay="10 milliseconds",
        ),
        (_step_ctx) => {
          let _ = bump_validate_attempts(event.instance_id)
          raise @workers.NonRetryableError("invalid payment method")
        },
      )
      ""
    } catch {
      @workers.NonRetryableError(msg) => msg
      err => "unexpected: \{err}"
    }
    return { "caught": true, "reason": caught_msg }
  }
  let validated : @json.Json = step.do_step(
    "validate-order",
    config=@workers.WorkflowStepConfig::new(
      retries_limit=3,
      retries_delay="10 milliseconds",
    ),
    (step_ctx) => {
      let recorded_attempts = bump_validate_attempts(event.instance_id)
      let payload_obj = match event.payload {
        Object(obj) => obj
        _ => fail("order payload must be a JSON object")
      }
      let fail_mode = object_string_or(payload_obj, "failMode", "")
      if fail_mode == "non-retryable" {
        raise @workers.NonRetryableError("invalid payment method")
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
      {
        "orderId": order_id,
        "amount": amount,
        "attempt": step_ctx.attempt,
      }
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
    config=@workers.WorkflowStepConfig::new(
      retries_limit=2,
      retries_delay="1 second",
    ),
    fn(step_ctx) {
      {
        "orderId": order_id,
        "approvedBy": approved_by,
        "status": "completed",
        "attempt": step_ctx.attempt,
      }
    },
  )
}

///|
fn json_error(message : String, status~ : Int = 400) -> @http.Response {
  @http.Response::json({ "error": message }, status~)
}

///|
pub async fn fetch(
  req : @http.Request,
  env : AppEnv,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  match (req.http_method, req.url.pathname) {
    (Post, "/orders") => {
      let payload = req.json() catch {
        err => return json_error("invalid JSON body: \{err}")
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
        err => return json_error(err.message(), status=500)
      }
      let instance = wf.create_value(payload, id?=instance_id) catch {
        err => return json_error(err.message(), status=500)
      }
      let id = instance.id() catch {
        err => return json_error(err.message(), status=500)
      }
      @http.Response::json({ "id": id })
    }
    (Get, "/orders/attempts") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let count = validate_attempts.get(id).unwrap_or(0)
      @http.Response::json({ "id": id, "attempts": count })
    }
    (Get, "/orders/status") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let wf = env.order_workflow() catch {
        err => return json_error(err.message(), status=500)
      }
      let instance = wf.get(id) catch {
        err => return json_error(err.message(), status=404)
      }
      let status = instance.status() catch {
        err => return json_error(err.message(), status=500)
      }
      let status_json = status.to_json() catch {
        err => return json_error(err.message(), status=500)
      }
      @http.Response::json(status_json)
    }
    (Post, "/orders/approve") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let payload = req.json() catch {
        err => return json_error("invalid JSON body: \{err}")
      }
      let wf = env.order_workflow() catch {
        err => return json_error(err.message(), status=500)
      }
      let instance = wf.get(id) catch {
        err => return json_error(err.message(), status=404)
      }
      instance.send_event_value(type_="order-approved", payload) catch {
        err => return json_error(err.message(), status=500)
      }
      @http.Response::json({ "ok": true, "id": id })
    }
    _ => @http.Response::not_found()
  }
}
