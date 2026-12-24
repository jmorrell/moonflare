///|
/// Handle to Cloudflare's `WorkflowStep` object (WasmGC target).
pub struct WorkflowStep {}

///|
fn workflow_step_config_json(config : WorkflowStepConfig) -> Json {
  let cm = meta_map()
  let rm = meta_map()
  let mut has_retries = false
  match config.retries_limit {
    Some(limit) => {
      rm.set("limit", Json::number(limit.to_double()))
      has_retries = true
    }
    None => ()
  }
  match config.retries_delay {
    Some(delay) => {
      rm.set("delay", Json::string(delay))
      has_retries = true
    }
    None => ()
  }
  match config.retries_backoff {
    Some(backoff) => {
      rm.set("backoff", Json::string(backoff))
      has_retries = true
    }
    None => ()
  }
  if has_retries {
    cm.set("retries", Json::object(rm))
  }
  match config.timeout {
    Some(timeout) => cm.set("timeout", Json::string(timeout))
    None => ()
  }
  Json::object(cm)
}

///|
fn encode_workflow_outcome(
  outcome : Result[Json, Error],
) -> @transport.RawResult raise Error {
  let out = meta_map()
  match outcome {
    Ok(val) => {
      out.set("result", val)
      { meta: @runtime.stringify_json(Json::object(out)), body: b"" }
    }
    Err(NonRetryableError(msg)) => {
      out.set("nonRetryableError", Json::string(msg))
      { meta: @runtime.stringify_json(Json::object(out)), body: b"" }
    }
    Err(err) => raise err
  }
}

///|
/// Run a named durable step on Cloudflare Workflows (WasmGC target).
pub async fn WorkflowStep::do_step(
  self : WorkflowStep,
  name : String,
  config? : WorkflowStepConfig,
  callback : async (WorkflowStepContext) -> Json raise Error,
) -> Json raise Error {
  let _ = self
  let callback_id = @transport.register_workflow_step_callback(async fn(
    step_name,
    step_count,
    attempt,
  ) -> @transport.RawResult raise Error {
    let ctx : WorkflowStepContext = { step_name, step_count, attempt }
    let outcome : Result[Json, Error] = try {
      Ok(callback(ctx))
    } catch {
      err => Err(err)
    }
    encode_workflow_outcome(outcome)
  })
  let m = meta_map()
  m.set("name", Json::string(name))
  m.set("callbackId", Json::number(callback_id.to_double()))
  match config {
    Some(cfg) => m.set("config", workflow_step_config_json(cfg))
    None => ()
  }
  let outcome : Result[
    @transport.TransportResponse,
    @runtime.HostError,
  ] = try {
    Ok(host_call("workflow.step_do", Json::object(m)))
  } catch {
    e => Err(e)
  }
  @transport.unregister_workflow_step_callback(callback_id)
  match outcome {
    Ok(resp) => {
      let obj = parse_meta_object(resp.meta)
      match obj.get("nonRetryableError") {
        Some(String(msg)) => raise NonRetryableError(msg)
        _ => ()
      }
      match obj.get("result") {
        Some(v) => v
        None => Json::null()
      }
    }
    Err(err) => raise err
  }
}

///|
/// Run a typed durable step and decode its result.
pub async fn[T : ToJson + @json.FromJson] WorkflowStep::do_step_as(
  self : WorkflowStep,
  name : String,
  config? : WorkflowStepConfig,
  callback : async (WorkflowStepContext) -> T raise Error,
) -> T raise Error {
  let result = self.do_step(name, config?, async fn(ctx) -> Json raise Error {
    let value = callback(ctx)
    ToJson::to_json(value)
  })
  @json.from_json(result)
}

///|
/// Sleep for a duration inside a Workflow (WasmGC target).
pub async fn WorkflowStep::sleep(
  self : WorkflowStep,
  name : String,
  duration : String,
) -> Unit raise @runtime.HostError {
  let _ = self
  let m = meta_map()
  m.set("name", Json::string(name))
  m.set("duration", Json::string(duration))
  let _ = host_call("workflow.step_sleep", Json::object(m))
  ()
}

///|
/// Sleep until an ISO timestamp inside a Workflow (WasmGC target).
pub async fn WorkflowStep::sleep_until(
  self : WorkflowStep,
  name : String,
  timestamp_iso : String,
) -> Unit raise @runtime.HostError {
  let _ = self
  let m = meta_map()
  m.set("name", Json::string(name))
  m.set("timestamp", Json::string(timestamp_iso))
  let _ = host_call("workflow.step_sleep_until", Json::object(m))
  ()
}

///|
/// Wait for a named event inside a Workflow (WasmGC target).
pub async fn WorkflowStep::wait_for_event(
  self : WorkflowStep,
  name : String,
  event_type : String,
  timeout? : String,
) -> WorkflowStepEvent raise @runtime.HostError {
  let _ = self
  let m = meta_map()
  m.set("name", Json::string(name))
  m.set("eventType", Json::string(event_type))
  match timeout {
    Some(t) => m.set("timeout", Json::string(t))
    None => ()
  }
  let resp = host_call("workflow.step_wait_for_event", Json::object(m))
  let obj = parse_meta_object(resp.meta)
  {
    payload: match obj.get("payload") {
      Some(v) => v
      None => Json::null()
    },
    timestamp: obj_get_string_or(obj, "timestamp", ""),
    event_type: obj_get_string_or(obj, "type", event_type),
  }
}

///|
/// Register a WorkflowEntrypoint `run` handler for a class name (WasmGC target).
pub fn on_workflow_run(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    WorkflowEvent,
    WorkflowStep,
  ) -> Json raise Error,
) -> Unit {
  @transport.register_raw_workflow_run(class_name, async fn(
    payload,
    task_id,
    props,
  ) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
    let root = decode_event_meta(payload.meta)
    let event_obj = match root.get("event") {
      Some(Object(obj)) => obj
      _ => Map([])
    }
    let event : WorkflowEvent = {
      payload: match event_obj.get("payload") {
        Some(v) => v
        None => Json::null()
      },
      timestamp: obj_get_string_or(event_obj, "timestamp", ""),
      instance_id: obj_get_string_or(event_obj, "instanceId", ""),
      workflow_name: obj_get_string_or(event_obj, "workflowName", ""),
    }
    let step : WorkflowStep = WorkflowStep::{ }
    let outcome : Result[Json, Error] = try {
      Ok(handler(ctx, env, event, step))
    } catch {
      err => Err(err)
    }
    encode_workflow_outcome(outcome)
  })
}
