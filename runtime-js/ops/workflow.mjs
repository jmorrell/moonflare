import { ok } from "./common.mjs";

function getWorkflowStep(context, op) {
  const step = context && context.workflowStep;
  if (!step) {
    throw new Error(
      `[moonflare] Missing workflow step handle for host op "${op}"`,
    );
  }
  return step;
}

function parseResultMeta(result) {
  if (!result || typeof result.meta !== "string" || result.meta.length === 0) {
    return {};
  }
  return JSON.parse(result.meta);
}

export async function dispatchWorkflowOp(op, meta, body, context) {
  void body;
  switch (op) {
    case "workflow.step_do": {
      const step = getWorkflowStep(context, op);
      if (typeof step.do !== "function") {
        throw new Error(
          '[moonflare] Workflow step does not implement do()',
        );
      }
      const name = String(meta.name || "");
      let config;
      if (meta.config && typeof meta.config === "object") {
        const cfg = {};
        const rawRetries = meta.config.retries;
        if (rawRetries && typeof rawRetries === "object") {
          const retries = {};
          if (rawRetries.limit !== undefined && rawRetries.limit !== null) {
            retries.limit = rawRetries.limit;
          }
          if (rawRetries.delay !== undefined && rawRetries.delay !== null) {
            retries.delay = rawRetries.delay;
          }
          if (rawRetries.backoff !== undefined && rawRetries.backoff !== null) {
            retries.backoff = rawRetries.backoff;
          }
          if (Object.keys(retries).length > 0) cfg.retries = retries;
        }
        if (meta.config.timeout !== undefined && meta.config.timeout !== null) {
          cfg.timeout = meta.config.timeout;
        }
        if (Object.keys(cfg).length > 0) config = cfg;
      }
      const callbackId = meta.callbackId;
      const run = async (stepCtx) => {
        const cbMeta = JSON.stringify({
          callbackId,
          stepName: stepCtx?.step?.name ?? name,
          stepCount: stepCtx?.step?.count ?? 0,
          attempt: stepCtx?.attempt ?? 1,
        });
        const res = await context.engine.dispatch(
          14,
          cbMeta,
          new Uint8Array(0),
          context,
        );
        const parsed = parseResultMeta(res);
        return Object.prototype.hasOwnProperty.call(parsed, "result")
          ? parsed.result
          : null;
      };
      const result = config
        ? await step.do(name, config, run)
        : await step.do(name, run);
      return ok({ result: result === undefined ? null : result });
    }
    case "workflow.step_sleep": {
      const step = getWorkflowStep(context, op);
      if (typeof step.sleep !== "function") {
        throw new Error(
          "[moonflare] Workflow step does not implement sleep()",
        );
      }
      await step.sleep(String(meta.name || ""), String(meta.duration || ""));
      return ok({});
    }
    case "workflow.step_sleep_until": {
      const step = getWorkflowStep(context, op);
      if (typeof step.sleepUntil !== "function") {
        throw new Error(
          "[moonflare] Workflow step does not implement sleepUntil()",
        );
      }
      await step.sleepUntil(
        String(meta.name || ""),
        new Date(String(meta.timestamp || "")),
      );
      return ok({});
    }
    case "workflow.step_wait_for_event": {
      const step = getWorkflowStep(context, op);
      if (typeof step.waitForEvent !== "function") {
        throw new Error(
          "[moonflare] Workflow step does not implement waitForEvent()",
        );
      }
      const eventType = String(meta.eventType || "");
      const options = { type: eventType };
      if (meta.timeout) options.timeout = String(meta.timeout);
      const ev = await step.waitForEvent(String(meta.name || ""), options);
      return ok({
        payload: ev && ev.payload !== undefined ? ev.payload : null,
        timestamp:
          ev && ev.timestamp instanceof Date
            ? ev.timestamp.toISOString()
            : String(ev && ev.timestamp != null ? ev.timestamp : ""),
        type: String(ev && ev.type != null ? ev.type : eventType),
      });
    }
    default:
      return undefined;
  }
}
