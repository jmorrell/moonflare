///|
/// Handle to Cloudflare's `WorkflowStep` object (JS target).
struct WorkflowStep {
  raw : @runtime.JsAny
}

///|
extern "js" fn js_workflow_event_timestamp(event : @runtime.JsAny) -> String =
  #| (ev) => {
  #|   const ts = ev && ev.timestamp;
  #|   if (ts instanceof Date) return ts.toISOString();
  #|   return ts == null ? "" : String(ts);
  #| }

///|
extern "js" fn js_workflow_step_do(
  step : @runtime.JsAny,
  name : String,
  config : @runtime.JsAny,
  callback : (@runtime.JsAny) -> @runtime.JsAny,
) -> @runtime.JsAny =
  #| (step, name, config, callback) => {
  #|   try {
  #|     const fn = (stepCtx) => callback(stepCtx);
  #|     if (config == null) return step.do(name, fn);
  #|     return step.do(name, config, fn);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_workflow_step_sleep(
  step : @runtime.JsAny,
  name : String,
  duration : String,
) -> @runtime.JsAny =
  #| (step, name, duration) => {
  #|   try {
  #|     return step.sleep(name, duration);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_workflow_step_sleep_until(
  step : @runtime.JsAny,
  name : String,
  timestamp_iso : String,
) -> @runtime.JsAny =
  #| (step, name, timestampIso) => {
  #|   try {
  #|     return step.sleepUntil(name, new Date(timestampIso));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_workflow_step_wait_for_event(
  step : @runtime.JsAny,
  name : String,
  event_type : String,
  timeout : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (step, name, eventType, timeout) => {
  #|   try {
  #|     const opts = { type: eventType };
  #|     if (timeout != null) opts.timeout = timeout;
  #|     return Promise.resolve(step.waitForEvent(name, opts)).then((ev) => ({
  #|       payload: ev && ev.payload !== undefined ? ev.payload : null,
  #|       timestamp:
  #|         ev && ev.timestamp instanceof Date
  #|           ? ev.timestamp.toISOString()
  #|           : String(ev && ev.timestamp != null ? ev.timestamp : ""),
  #|       type: String(ev && ev.type != null ? ev.type : eventType),
  #|     }));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
fn workflow_event_from_js(raw_event : @runtime.JsAny) -> WorkflowEvent {
  let raw_payload = @js_ffi.js_obj_prop(raw_event, "payload")
  let payload = @runtime.js_val_to_json_checked(raw_payload) catch {
    _ => Json::null()
  }
  {
    payload,
    raw_payload,
    timestamp: js_workflow_event_timestamp(raw_event),
    instance_id: js_prop_str_or(raw_event, "instanceId", ""),
    workflow_name: js_prop_str_or(raw_event, "workflowName", ""),
  }
}

///|
fn workflow_step_config_to_js(config : WorkflowStepConfig) -> @runtime.JsAny {
  let out = @js_ffi.js_obj_new()
  let retries = @js_ffi.js_obj_new()
  let mut has_retries = false
  match config.retries_limit {
    Some(limit) => {
      @js_ffi.js_obj_set(retries, "limit", @js_ffi.js_int(limit))
      has_retries = true
    }
    None => ()
  }
  match config.retries_delay {
    Some(delay) => {
      @js_ffi.js_obj_set(retries, "delay", @js_ffi.js_str(delay))
      has_retries = true
    }
    None => ()
  }
  match config.retries_backoff {
    Some(backoff) => {
      @js_ffi.js_obj_set(retries, "backoff", @js_ffi.js_str(backoff))
      has_retries = true
    }
    None => ()
  }
  if has_retries {
    @js_ffi.js_obj_set(out, "retries", retries)
  }
  match config.timeout {
    Some(timeout) => @js_ffi.js_obj_set(out, "timeout", @js_ffi.js_str(timeout))
    None => ()
  }
  out
}

///|
extern "js" fn js_new_workflow_promise(
  executor : ((@runtime.JsAny) -> Unit, (String, Bool) -> Unit) -> Unit,
) -> @runtime.JsAny =
  #| (exec) => new Promise((resolve, reject) => exec(resolve, (msg, nonRetryable) => {
  #|   if (nonRetryable) {
  #|     const Ctor = globalThis && globalThis.__mf_NonRetryableError;
  #|     if (typeof Ctor === "function") {
  #|       reject(new Ctor(msg));
  #|       return;
  #|     }
  #|     const err = new Error(msg);
  #|     err.name = "NonRetryableError";
  #|     reject(err);
  #|     return;
  #|   }
  #|   reject(new Error(msg));
  #| }))

///|
extern "js" fn js_workflow_promise_then(
  p : @runtime.JsAny,
  on_ok : (@runtime.JsAny) -> Unit,
  on_err : (String, Bool) -> Unit,
) -> Unit =
  #| (p, ok, err) => {
  #|   Promise.resolve(p).then(
  #|     (v) => ok(v),
  #|     (e) => {
  #|       const Ctor = globalThis && globalThis.__mf_NonRetryableError;
  #|       const rawMsg = e && e.message ? String(e.message) : String(e);
  #|       const hasPrefix = rawMsg.startsWith("NonRetryableError:");
  #|       const isNonRetryable = Boolean(
  #|         (typeof Ctor === "function" && e instanceof Ctor) ||
  #|         (e && e.name === "NonRetryableError") ||
  #|         hasPrefix,
  #|       );
  #|       const msg = hasPrefix
  #|         ? rawMsg.replace(/^NonRetryableError:\s*/, "")
  #|         : rawMsg;
  #|       err(msg, isNonRetryable);
  #|     },
  #|   );
  #| }

///|
fn run_workflow_promise(
  work : async () -> @runtime.JsAny raise Error,
) -> @runtime.JsAny {
  js_new_workflow_promise(fn(resolve, reject) {
    @runtime.spawn_background(async fn() {
      try {
        let v = work()
        resolve(v)
      } catch {
        NonRetryableError(msg) => reject(msg, true)
        err => reject("\{err}", false)
      }
    })
  })
}

///|
async fn[T, E : Error] workflow_suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
async fn await_workflow_promise(
  p : @runtime.JsAny,
) -> @runtime.JsAny raise Error {
  workflow_suspend(fn(on_ok, on_err : (Error) -> Unit) {
    js_workflow_promise_then(p, on_ok, fn(msg, is_non_retryable) {
      if is_non_retryable {
        on_err(NonRetryableError(msg))
      } else {
        on_err(@runtime.HostError(msg))
      }
    })
  })
}

///|
/// Run a named durable step returning an arbitrary lossless `@cf_sys.JsValue`.
pub async fn WorkflowStep::do_step_js(
  self : WorkflowStep,
  name : String,
  config? : WorkflowStepConfig,
  callback : async (WorkflowStepContext) -> @cf_sys.JsValue raise Error,
) -> @cf_sys.JsValue raise Error {
  let config_js = match config {
    Some(cfg) => workflow_step_config_to_js(cfg)
    None => @js_ffi.js_undefined()
  }
  await_workflow_promise(
    js_workflow_step_do(self.raw, name, config_js, fn(js_ctx) {
      run_workflow_promise(async fn() {
        let step_obj = @js_ffi.js_obj_prop(js_ctx, "step")
        let step_name = js_prop_str_or(step_obj, "name", name)
        let step_count = js_prop_int_or(step_obj, "count", 0)
        let attempt = js_prop_int_or(js_ctx, "attempt", 1)
        let step_ctx : WorkflowStepContext = { step_name, step_count, attempt }
        callback(step_ctx)
      })
    }),
  )
}

///|
/// Run a named durable step returning a lossless `StructuredValue`.
pub async fn WorkflowStep::do_step_structured(
  self : WorkflowStep,
  name : String,
  config? : WorkflowStepConfig,
  callback : async (WorkflowStepContext) -> StructuredValue raise Error,
) -> StructuredValue raise Error {
  let raw = self.do_step_js(name, config?, async fn(ctx) {
    callback(ctx).to_js_value()
  })
  StructuredValue::from_js_value(raw)
}

///|
/// Run a named durable step on Cloudflare Workflows.
pub async fn WorkflowStep::do_step(
  self : WorkflowStep,
  name : String,
  config? : WorkflowStepConfig,
  callback : async (WorkflowStepContext) -> Json raise Error,
) -> Json raise Error {
  let result = self.do_step_js(name, config?, async fn(ctx) {
    @runtime.json_to_js_val(callback(ctx))
  })
  @runtime.js_val_to_json_checked(result)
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
/// Sleep for a duration inside a Workflow (JS target).
pub async fn WorkflowStep::sleep(
  self : WorkflowStep,
  name : String,
  duration : String,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(js_workflow_step_sleep(self.raw, name, duration))
  ()
}

///|
/// Sleep until an ISO timestamp inside a Workflow (JS target).
pub async fn WorkflowStep::sleep_until(
  self : WorkflowStep,
  name : String,
  timestamp_iso : String,
) -> Unit raise @runtime.HostError {
  let _ = @runtime.await_js(
    js_workflow_step_sleep_until(self.raw, name, timestamp_iso),
  )
  ()
}

///|
/// Wait for a named event inside a Workflow (JS target).
pub async fn WorkflowStep::wait_for_event(
  self : WorkflowStep,
  name : String,
  event_type : String,
  timeout? : String,
) -> WorkflowStepEvent raise @runtime.HostError {
  let timeout_js = match timeout {
    Some(t) => @js_ffi.js_str(t)
    None => @js_ffi.js_undefined()
  }
  let raw = @runtime.await_js(
    js_workflow_step_wait_for_event(self.raw, name, event_type, timeout_js),
  )
  let event_type_value = js_prop_str_or(raw, "type", event_type)
  let raw_payload = @js_ffi.js_obj_prop(raw, "payload")
  let payload = @runtime.js_val_to_json_checked(raw_payload) catch {
    _ => Json::null()
  }
  {
    payload,
    raw_payload,
    timestamp: js_prop_str_or(raw, "timestamp", ""),
    event_type: event_type_value,
  }
}

///|
/// Register a WorkflowEntrypoint `run` handler for a class name.
pub fn on_workflow_run(
  class_name : String,
  handler : async (
    @runtime.ExecutionContext,
    @runtime.Env,
    WorkflowEvent,
    WorkflowStep,
  ) -> Json raise Error,
) -> Unit {
  register_js_workflow_run_raw(class_name, fn(
    raw_event,
    raw_step,
    env,
    ctx,
  ) {
    run_workflow_promise(async fn() {
      let event = workflow_event_from_js(raw_event)
      let step : WorkflowStep = { raw: raw_step }
      let result = handler(ctx, env, event, step)
      @runtime.json_to_js_val(result)
    })
  })
}
