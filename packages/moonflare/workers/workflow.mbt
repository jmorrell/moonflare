///|
/// Handle to Cloudflare's `WorkflowStep` object.
struct WorkflowStep {
  raw : @cf_sys.JsValue
}

///|
extern "js" fn js_workflow_event_timestamp(event : @cf_sys.JsValue) -> String =
  #| (ev) => {
  #|   const ts = ev && ev.timestamp;
  #|   if (ts instanceof Date) return ts.toISOString();
  #|   return ts == null ? "" : String(ts);
  #| }

///|
extern "js" fn js_workflow_step_do(
  step : @cf_sys.JsValue,
  name : String,
  config : @cf_sys.JsValue,
  callback : (@cf_sys.JsValue) -> @cf_sys.JsValue,
) -> @cf_sys.JsValue =
  #| (step, name, config, callback) => {
  #|   try {
  #|     const fn = (stepCtx) => callback(stepCtx);
  #|     return config == null ? step.do(name, fn) : step.do(name, config, fn);
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_workflow_step_sleep(
  step : @cf_sys.JsValue,
  name : String,
  duration : String,
) -> @cf_sys.JsPromise =
  #| (step, name, duration) => {
  #|   try { return step.sleep(name, duration); } catch (err) { return Promise.reject(err); }
  #| }

///|
extern "js" fn js_workflow_step_sleep_until(
  step : @cf_sys.JsValue,
  name : String,
  timestamp_iso : String,
) -> @cf_sys.JsPromise =
  #| (step, name, timestampIso) => {
  #|   try {
  #|     const parsedMs = Date.parse(timestampIso);
  #|     if (Number.isNaN(parsedMs)) {
  #|       return Promise.reject(
  #|         new Error(`[moonflare] Invalid timestamp for WorkflowStep::sleep_until: "${timestampIso}"`),
  #|       );
  #|     }
  #|     return step.sleepUntil(name, new Date(parsedMs));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
extern "js" fn js_workflow_step_wait_for_event(
  step : @cf_sys.JsValue,
  name : String,
  event_type : String,
  timeout : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (step, name, eventType, timeout) => {
  #|   try {
  #|     const opts = { type: eventType };
  #|     if (timeout != null) opts.timeout = timeout;
  #|     return Promise.resolve(step.waitForEvent(name, opts)).then((ev) => ({
  #|       payload: ev && ev.payload !== undefined ? ev.payload : null,
  #|       timestamp: ev && ev.timestamp instanceof Date
  #|         ? ev.timestamp.toISOString()
  #|         : String(ev && ev.timestamp != null ? ev.timestamp : ""),
  #|       type: String(ev && ev.type != null ? ev.type : eventType),
  #|     }));
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
fn workflow_event_from_js(raw_event : @cf_sys.JsValue) -> WorkflowEvent {
  let raw_payload = @cf_sys.js_object_get(raw_event, "payload")
  let payload = @cf_sys.js_to_json_checked(raw_payload) catch {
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
fn workflow_step_config_to_js(config : WorkflowStepConfig) -> @cf_sys.JsValue {
  let out = @cf_sys.js_object_new()
  let retries = @cf_sys.js_object_new()
  let mut has_retries = false
  match config.retries_limit {
    Some(limit) => {
      @cf_sys.js_object_set(retries, "limit", @cf_sys.js_from_int(limit))
      has_retries = true
    }
    None => ()
  }
  match config.retries_delay {
    Some(delay) => {
      @cf_sys.js_object_set(retries, "delay", @cf_sys.js_from_string(delay))
      has_retries = true
    }
    None => ()
  }
  match config.retries_backoff {
    Some(backoff) => {
      @cf_sys.js_object_set(
        retries,
        "backoff",
        @cf_sys.js_from_string(backoff.to_string()),
      )
      has_retries = true
    }
    None => ()
  }
  if has_retries {
    @cf_sys.js_object_set(out, "retries", retries)
  }
  match config.timeout {
    Some(timeout) =>
      @cf_sys.js_object_set(out, "timeout", @cf_sys.js_from_string(timeout))
    None => ()
  }
  out
}

///|
extern "js" fn js_new_workflow_promise(
  executor : (
    (@cf_sys.JsValue) -> Unit,
    (String, Bool) -> Unit,
    (@cf_sys.JsValue) -> Unit,
  ) -> Unit,
) -> @cf_sys.JsValue =
  #| (exec) => new Promise((resolve, reject) => exec(
  #|   resolve,
  #|   (msg, nonRetryable) => {
  #|     if (nonRetryable) {
  #|       const Ctor = globalThis && globalThis.__mf_NonRetryableError;
  #|       if (typeof Ctor === "function") { reject(new Ctor(msg)); return; }
  #|       const err = new Error(msg);
  #|       err.name = "NonRetryableError";
  #|       reject(err);
  #|       return;
  #|     }
  #|     reject(new Error(msg));
  #|   },
  #|   (e) => reject(e instanceof Error ? e : new Error(String(e))),
  #| ))

///|
extern "js" fn js_workflow_classify_error(
  e : @cf_sys.JsValue,
  on_err : (String, Bool) -> Unit,
) -> Unit =
  #| (e, onErr) => {
  #|   const Ctor = globalThis && globalThis.__mf_NonRetryableError;
  #|   const rawMsg = e && e.message ? String(e.message) : String(e);
  #|   const hasPrefix = rawMsg.startsWith("NonRetryableError:");
  #|   const isNonRetryable = Boolean(
  #|     (typeof Ctor === "function" && e instanceof Ctor) ||
  #|     (e && e.name === "NonRetryableError") ||
  #|     hasPrefix,
  #|   );
  #|   onErr(hasPrefix ? rawMsg.replace(/^NonRetryableError:\s*/, "") : rawMsg, isNonRetryable);
  #| }

///|
fn run_workflow_promise(
  work : async () -> @cf_sys.JsValue raise Error,
) -> @cf_sys.JsValue {
  js_new_workflow_promise(fn(resolve, reject, reject_raw) {
    @cf_sys.run_with_reject_scope(reject_raw, fn() {
      run_async(async fn() noraise {
        try {
          let v = work()
          resolve(v)
        } catch {
          NonRetryableError(msg) => reject(msg, true)
          @cf_sys.CfError(_, ..) as err => reject_raw(err.to_js_error())
          err => reject("\{err}", false)
        }
      })
    })
  })
}

///|
async fn[T, E : Error] workflow_suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
async fn await_workflow_promise(
  p : @cf_sys.JsValue,
) -> @cf_sys.JsValue raise Error {
  workflow_suspend(fn(on_ok, on_err : (Error) -> Unit) {
    @cf_sys.promise_then_raw(p, on_ok, fn(e) {
      js_workflow_classify_error(e, fn(msg, is_non_retryable) {
        if is_non_retryable {
          on_err(NonRetryableError(msg))
        } else {
          on_err(@cf_sys.CfError::from_js(e))
        }
      })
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
    None => @cf_sys.js_undefined()
  }
  await_workflow_promise(
    js_workflow_step_do(self.raw, name, config_js, fn(js_ctx) {
      run_workflow_promise(async fn() {
        let step_obj = @cf_sys.js_object_get(js_ctx, "step")
        let step_ctx : WorkflowStepContext = {
          step_name: js_prop_str_or(step_obj, "name", name),
          step_count: js_prop_int_or(step_obj, "count", 0),
          attempt: js_prop_int_or(js_ctx, "attempt", 1),
        }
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
    @cf_sys.json_to_js_value(callback(ctx))
  })
  @cf_sys.js_to_json_checked(result)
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
    ToJson::to_json(callback(ctx))
  })
  @json.from_json(result)
}

///|
/// Run a named durable step whose callback returns `Unit`.
pub async fn WorkflowStep::do_step_unit(
  self : WorkflowStep,
  name : String,
  f : async () -> Unit raise Error,
) -> Unit raise Error {
  let _ = self.do_step_js(name, async fn(_ctx) {
    f()
    @cf_sys.js_undefined()
  })
  ()
}

///|
/// Sleep for a duration inside a Workflow.
pub async fn WorkflowStep::sleep(
  self : WorkflowStep,
  name : String,
  duration : String,
) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(js_workflow_step_sleep(self.raw, name, duration))
  ()
}

///|
/// Sleep until an ISO timestamp inside a Workflow.
pub async fn WorkflowStep::sleep_until(
  self : WorkflowStep,
  name : String,
  timestamp_iso : String,
) -> Unit raise @cf_sys.CfError {
  let _ = @cf_sys.await_promise(
    js_workflow_step_sleep_until(self.raw, name, timestamp_iso),
  )
  ()
}

///|
/// Wait for a named event inside a Workflow.
pub async fn WorkflowStep::wait_for_event(
  self : WorkflowStep,
  name : String,
  event_type : String,
  timeout? : String,
) -> WorkflowStepEvent raise @cf_sys.CfError {
  let timeout_js = match timeout {
    Some(t) => @cf_sys.js_from_string(t)
    None => @cf_sys.js_undefined()
  }
  let raw = @cf_sys.await_promise(
    js_workflow_step_wait_for_event(self.raw, name, event_type, timeout_js),
  )
  let raw_payload = @cf_sys.js_object_get(raw, "payload")
  let payload = @cf_sys.js_to_json_checked(raw_payload) catch {
    _ => Json::null()
  }
  {
    payload,
    raw_payload,
    timestamp: js_prop_str_or(raw, "timestamp", ""),
    event_type: js_prop_str_or(raw, "type", event_type),
  }
}

///|
/// Register a WorkflowEntrypoint `run` handler for a class name.
pub fn on_workflow_run(
  class_name : String,
  handler : async (ExecutionContext, Env, WorkflowEvent, WorkflowStep) -> Json raise Error,
) -> Unit {
  js_set_class_sink("workflowRun", class_name, fn(
    raw_event : @cf_sys.JsValue,
    raw_step : @cf_sys.JsValue,
    env : @cf_sys.JsValue,
    ctx : @cf_sys.JsValue,
  ) {
    run_workflow_promise(async fn() {
      let event = workflow_event_from_js(raw_event)
      let step : WorkflowStep = { raw: raw_step, }
      let result = handler(
        ExecutionContext::from_js(ctx),
        Env::from_js(env),
        event,
        step,
      )
      @cf_sys.json_to_js_value(result)
    })
  })
}
