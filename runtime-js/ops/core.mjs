import { ok } from "./common.mjs";

/**
 * Settle and clear every pending `wait_until` entry in a `waitUntilMap` so no
 * `ctx.waitUntil(promise)` ever hangs (e.g. during Wasm trap recovery).
 */
export function settleAllWaitUntil(waitUntilMap) {
  if (!waitUntilMap || typeof waitUntilMap.size !== "number") return;
  const entries = Array.from(waitUntilMap.values());
  waitUntilMap.clear();
  for (const entry of entries) {
    if (entry && typeof entry.resolve === "function") {
      try {
        entry.resolve();
      } catch {
        // ignore
      }
    }
  }
}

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
