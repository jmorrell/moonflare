import { ok } from "./common.mjs";

function waitUntilKey(meta) {
  const hasBg = meta.bgId !== undefined && meta.bgId !== null;
  const hasTask = meta.taskId !== undefined && meta.taskId !== null;
  if (hasBg && hasTask) return `${meta.taskId}:${meta.bgId}`;
  if (hasBg) return String(meta.bgId);
  if (hasTask) return String(meta.taskId);
  return "default";
}

export async function dispatchCoreOp(op, meta, _body, context) {
  switch (op) {
    case "env.var": {
      const env = (context && context.env) || {};
      const value = env[meta.name];
      if (value === undefined || value === null) return ok({ value: null });
      return ok({ value: typeof value === "string" ? value : String(value) });
    }
    case "ctx.wait_until":
      return ok({ ok: true });
    case "ctx.wait_until_start": {
      if (!context.waitUntilMap) context.waitUntilMap = new Map();
      const key = waitUntilKey(meta);
      let resolve;
      const promise = new Promise((r) => {
        resolve = r;
      });
      context.waitUntilMap.set(key, { resolve, promise });
      if (context.ctx && typeof context.ctx.waitUntil === "function") {
        context.ctx.waitUntil(promise);
      }
      return ok({ ok: true });
    }
    case "ctx.wait_until_end": {
      const key = waitUntilKey(meta);
      const map = context && context.waitUntilMap;
      const entry = map && typeof map.get === "function" ? map.get(key) : undefined;
      if (entry) {
        map.delete(key);
        entry.resolve();
      }
      return ok({ ok: true });
    }
    case "ctx.pass_through_on_exception": {
      if (context && context.ctx && typeof context.ctx.passThroughOnException === "function") {
        context.ctx.passThroughOnException();
      }
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
