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
pub async fn OrderWorkflow::run(
  self : OrderWorkflow,
  event : @bindings.WorkflowEvent,
  step : @bindings.WorkflowStep,
) -> Json raise Error {
  let _ = self
  let validated : @json.Json = step.do_step("validate-order", async fn(step_ctx) {
    let payload_obj = match event.payload {
      Object(obj) => obj
      _ => fail("order payload must be a JSON object")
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
  })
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
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.create(
        options=@cf_sys.WorkflowInstanceCreateOptions::new(
          id?=instance_id,
          params=payload,
        ),
      ) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let id = instance.id() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      @http.Response::json(Json::object(Map([("id", Json::string(id))])))
    }
    (@http.Method::Get, "/orders/status") => {
      let id = match req.query("id") {
        Some(v) => v
        None => return json_error("missing id query parameter")
      }
      let wf = env.order_workflow() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.get(id) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=404)
      }
      let status = instance.status() catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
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
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
      }
      let instance = wf.get(id) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=404)
      }
      let event = Json::object(
        Map([
          ("type", Json::string("order-approved")),
          ("payload", payload),
        ]),
      )
      instance.send_event(event) catch {
        @cf_sys.CfError(msg) => return json_error(msg, status=500)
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
