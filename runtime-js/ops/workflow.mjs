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

function getNonRetryableCtor(context) {
  const ctor =
    (context && context.NonRetryableError) ||
    (typeof globalThis !== "undefined" ? globalThis.__mf_NonRetryableError : null);
  return typeof ctor === "function" ? ctor : null;
}

export function makeNonRetryableError(message, context) {
  const Ctor = getNonRetryableCtor(context);
  if (Ctor) return new Ctor(message);
  const err = new Error(message);
  err.name = "NonRetryableError";
  return err;
}

export function isNonRetryableError(err, context) {
  if (!err) return false;
  const Ctor = getNonRetryableCtor(context);
  if (Ctor && err instanceof Ctor) return true;
  if (err.name === "NonRetryableError") return true;
  const msg = err && typeof err.message === "string" ? err.message : "";
  return msg.startsWith("NonRetryableError:");
}

export function nonRetryableErrorMessage(err) {
  const raw = err && err.message ? String(err.message) : String(err);
  return raw.startsWith("NonRetryableError:")
    ? raw.replace(/^NonRetryableError:\s*/, "")
    : raw;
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
        if (parsed && typeof parsed.nonRetryableError === "string") {
          throw makeNonRetryableError(parsed.nonRetryableError, context);
        }
        return Object.prototype.hasOwnProperty.call(parsed, "result")
          ? parsed.result
          : null;
      };
      let result;
      try {
        result = config
          ? await step.do(name, config, run)
          : await step.do(name, run);
      } catch (err) {
        if (isNonRetryableError(err, context)) {
          return ok({ nonRetryableError: nonRetryableErrorMessage(err) });
        }
        throw err;
      }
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
