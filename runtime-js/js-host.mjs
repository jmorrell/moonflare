/**
 * Zero-copy JS host adapter for MoonFlare workers compiled to `--target js`.
 *
 * The compiled MoonBit module exports `mf_init`, `mf_dispatch(taskId, kind)` and
 * `mf_resolve(callId, ok)` and communicates through `globalThis.__mf_*` globals
 * installed here.
 */

import { executeHostOp } from "./cf-dispatch.mjs";

function normalizeBody(body) {
  if (body === null || body === undefined) return new Uint8Array(0);
  if (body instanceof Uint8Array) return body;
  if (typeof ArrayBuffer !== "undefined" && body instanceof ArrayBuffer) {
    return new Uint8Array(body);
  }
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(body)) {
    return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  }
  if (typeof body === "string") return new TextEncoder().encode(body);
  if (Array.isArray(body)) return Uint8Array.from(body);
  return new Uint8Array(0);
}

function errorMessage(err) {
  if (err && typeof err.message === "string" && err.message.length > 0) {
    return err.message;
  }
  return String(err);
}

export function createJsEngine(moonbitModule) {
  if (!moonbitModule || typeof moonbitModule.mf_dispatch !== "function") {
    throw new Error(
      "[moonflare] createJsEngine requires a compiled MoonBit module with mf_init, mf_dispatch and mf_resolve exports",
    );
  }

  let initialized = false;
  let nextTaskId = 1;
  let activeContext = null;
  let activeTaskId = null;

  /** @type {Map<number, { resolve: Function, reject: Function, context: any, taskId: number }>} */
  const tasks = new Map();
  /** @type {Map<number, { context: any, taskId: number | null }>} */
  const calls = new Map();

  const EMPTY_BYTES = new Uint8Array(0);
  const hostObj = {
    hostCall,
    taskDone,
  };

  function ensureInit() {
    if (initialized) return;
    const prevHost = globalThis.__mf_host;
    globalThis.__mf_host = hostObj;
    try {
      if (typeof moonbitModule.mf_init === "function") {
        moonbitModule.mf_init();
      }
      initialized = true;
    } finally {
      globalThis.__mf_host = prevHost;
    }
  }

  function finishCall(callId, ok, meta, body) {
    const call = calls.get(callId);
    if (!call) return;
    calls.delete(callId);

    const prevHost = globalThis.__mf_host;
    const prevContext = activeContext;
    const prevTaskId = activeTaskId;
    globalThis.__mf_host = hostObj;
    globalThis.__mf_in_meta = typeof meta === "string" ? meta : "";
    globalThis.__mf_in_body = normalizeBody(body);
    activeContext = call.context;
    activeTaskId = call.taskId;
    try {
      moonbitModule.mf_resolve(callId, ok ? 1 : 0);
    } catch (err) {
      const task = call.taskId !== null ? tasks.get(call.taskId) : undefined;
      if (task) {
        tasks.delete(call.taskId);
        task.reject(err);
      } else {
        throw err;
      }
    } finally {
      globalThis.__mf_in_meta = "";
      globalThis.__mf_in_body = EMPTY_BYTES;
      globalThis.__mf_host = prevHost;
      activeContext = prevContext;
      activeTaskId = prevTaskId;
    }
  }

  function hostCall(callId, op, metaStr, bodyBytes) {
    const context = activeContext || {};
    const taskId = activeTaskId;
    calls.set(callId, { context, taskId });

    let operation;
    try {
      operation = executeHostOp(op, metaStr, bodyBytes, context);
    } catch (err) {
      operation = Promise.reject(err);
    }

    Promise.resolve(operation).then(
      (res) => {
        finishCall(callId, true, res && res.meta, res && res.body);
      },
      (err) => {
        finishCall(callId, false, errorMessage(err), new Uint8Array(0));
      },
    );
  }

  function taskDone(taskId, ok, meta, body) {
    const task = tasks.get(taskId);
    if (!task) return;
    tasks.delete(taskId);
    if (ok) {
      task.resolve({
        meta: typeof meta === "string" ? meta : "",
        body: normalizeBody(body),
      });
    } else {
      task.reject(
        new Error(
          typeof meta === "string" && meta.length > 0
            ? meta
            : `MoonFlare worker task ${taskId} failed`,
        ),
      );
    }
  }

  globalThis.__mf_in_meta = "";
  globalThis.__mf_in_body = EMPTY_BYTES;
  globalThis.__mf_out_meta = "";
  globalThis.__mf_out_body = EMPTY_BYTES;

  function dispatch(kind, metaStr, bodyBytes, context = {}) {
    try {
      ensureInit();
    } catch (err) {
      return Promise.reject(err);
    }

    const taskId = nextTaskId++;
    const taskContext = context || {};
    let resolveTask;
    let rejectTask;
    const promise = new Promise((resolve, reject) => {
      resolveTask = resolve;
      rejectTask = reject;
    });
    const entry = {
      resolve: resolveTask,
      reject: rejectTask,
      context: taskContext,
      taskId,
    };
    tasks.set(taskId, entry);

    const prevHost = globalThis.__mf_host;
    const prevContext = activeContext;
    const prevTaskId = activeTaskId;
    globalThis.__mf_host = hostObj;
    globalThis.__mf_in_meta = typeof metaStr === "string" ? metaStr : "";
    globalThis.__mf_in_body = normalizeBody(bodyBytes);
    activeContext = taskContext;
    activeTaskId = taskId;
    try {
      moonbitModule.mf_dispatch(taskId, kind);
    } catch (err) {
      tasks.delete(taskId);
      entry.reject(err);
    } finally {
      globalThis.__mf_in_meta = "";
      globalThis.__mf_in_body = EMPTY_BYTES;
      globalThis.__mf_host = prevHost;
      activeContext = prevContext;
      activeTaskId = prevTaskId;
    }

    return promise;
  }

  return {
    dispatch,
  };
}
