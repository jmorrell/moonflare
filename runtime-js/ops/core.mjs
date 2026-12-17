import { ok } from "./common.mjs";
import { retainHandleScope, releaseHandleScope } from "./handles.mjs";

function finishWaitUntilEntry(entry) {
  if (!entry) return;
  if (entry.scope) {
    const scope = entry.scope;
    entry.scope = null;
    try {
      releaseHandleScope(scope);
    } catch {
      // ignore
    }
  }
  if (typeof entry.resolve === "function") {
    try {
      entry.resolve();
    } catch {
      // ignore
    }
  }
}

/**
 * Settle and clear every pending `wait_until` entry in a `waitUntilMap` so no
 * `ctx.waitUntil(promise)` ever hangs (e.g. during Wasm trap recovery).
 */
export function settleAllWaitUntil(waitUntilMap) {
  if (!waitUntilMap || typeof waitUntilMap.size !== "number") return;
  const entries = Array.from(waitUntilMap.values());
  waitUntilMap.clear();
  for (const entry of entries) {
    finishWaitUntilEntry(entry);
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
    case "env.json": {
      const env = (context && context.env) || {};
      const value = env[meta.name];
      if (value === undefined || value === null) return ok({ value: null });
      return ok({ value });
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
      let scope = null;
      if (context.handleScope && !context.handleScope.closed) {
        retainHandleScope(context.handleScope);
        scope = context.handleScope;
      }
      const entry = { resolve, promise, scope };
      context.waitUntilMap.set(key, entry);
      try {
        const ctx = context && context.ctx;
        const waitUntil = ctx ? ctx.waitUntil : undefined;
        if (typeof waitUntil === "function") {
          waitUntil.call(ctx, promise);
        }
      } catch (err) {
        context.waitUntilMap.delete(key);
        finishWaitUntilEntry(entry);
        throw err;
      }
      return ok({ ok: true });
    }
    case "ctx.wait_until_end": {
      const key = waitUntilKey(meta);
      const map = context && context.waitUntilMap;
      const entry = map && typeof map.get === "function" ? map.get(key) : undefined;
      if (entry) {
        map.delete(key);
        finishWaitUntilEntry(entry);
      }
      return ok({ ok: true });
    }
    case "ctx.pass_through_on_exception": {
      if (context && context.ctx && typeof context.ctx.passThroughOnException === "function") {
        context.ctx.passThroughOnException();
      }
      return ok({ ok: true });
    }
    case "core.log": {
      const level = meta.level === "warn" ? "warn" : meta.level === "error" ? "error" : "log";
      const fn =
        typeof console[level] === "function" ? console[level].bind(console) : console.log.bind(console);
      const event = meta.event !== undefined && meta.event !== null ? meta.event : "";
      if (Object.prototype.hasOwnProperty.call(meta, "data") && meta.data !== undefined) {
        fn(event, meta.data);
      } else {
        fn(event);
      }
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
