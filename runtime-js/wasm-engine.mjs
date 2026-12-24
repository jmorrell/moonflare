/**
 * Wasm / WasmGC host adapter (tree-shakeable core without default op handlers).
 */

import {
  allocHandle,
  getHandle,
  releaseHandlesByOwner,
  retainHandleScope,
  releaseHandleScope,
} from "./ops/handles.mjs";
import { settleAllWaitUntil } from "./ops/core.mjs";

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

function normalizeBody(body) {
  if (body === null || body === undefined) return new Uint8Array(0);
  if (body instanceof Uint8Array) return body;
  if (typeof ArrayBuffer !== "undefined" && body instanceof ArrayBuffer) {
    return new Uint8Array(body);
  }
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(body)) {
    return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  }
  if (typeof body === "string") return textEncoder.encode(body);
  if (Array.isArray(body)) return Uint8Array.from(body);
  return new Uint8Array(0);
}

function errorMessage(err) {
  if (err && typeof err.message === "string" && err.message.length > 0) {
    return err.message;
  }
  return String(err);
}

function readU32LE(bytes, offset) {
  const o = offset | 0;
  const len = bytes.length;
  const b0 = o >= 0 && o < len ? bytes[o] : 0;
  const b1 = o + 1 >= 0 && o + 1 < len ? bytes[o + 1] : 0;
  const b2 = o + 2 >= 0 && o + 2 < len ? bytes[o + 2] : 0;
  const b3 = o + 3 >= 0 && o + 3 < len ? bytes[o + 3] : 0;
  return (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)) | 0;
}

function writeU32LE(bytes, offset, value) {
  const o = offset | 0;
  const len = bytes.length;
  if (o < 0 || o >= len) return;
  const v = value >>> 0;
  bytes[o] = v & 0xff;
  if (o + 1 < len) bytes[o + 1] = (v >>> 8) & 0xff;
  if (o + 2 < len) bytes[o + 2] = (v >>> 16) & 0xff;
  if (o + 3 < len) bytes[o + 3] = (v >>> 24) & 0xff;
}

function toWasmModule(input) {
  if (input instanceof WebAssembly.Module) return input;
  try {
    if (
      input &&
      typeof input === "object" &&
      !Array.isArray(input) &&
      !ArrayBuffer.isView(input) &&
      !(input instanceof ArrayBuffer)
    ) {
      WebAssembly.Module.exports(input);
      return input;
    }
  } catch {
    // Fall through to byte compilation.
  }
  if (input instanceof ArrayBuffer) {
    return new WebAssembly.Module(new Uint8Array(input));
  }
  if (ArrayBuffer.isView(input)) {
    return new WebAssembly.Module(
      new Uint8Array(input.buffer, input.byteOffset, input.byteLength),
    );
  }
  if (Array.isArray(input)) {
    return new WebAssembly.Module(Uint8Array.from(input));
  }
  return new WebAssembly.Module(input);
}

export function createWasmEngineWith(
  wasmModule,
  hostDispatch,
  { cfSysFactory = null, cfWorkers = null, cfEmail = null } = {},
) {
  const module = toWasmModule(wasmModule);
  const EMPTY_BYTES = new Uint8Array(0);

  let initialized = false;
  let poisoned = false;
  // Monotonic generation. Bumped on every trap so in-flight host-op promises
  // from a dead instance can never resolve a call in the replacement instance.
  let generation = 0;
  let nextTaskId = 1;
  let activeContext = null;
  let activeTaskId = null;

  let registeredDispatch = null;
  let registeredResolve = null;
  let registeredSyncCallback = null;
  let registeredCfResolve = null;
  let registeredCfInvokeCb = null;

  let inMetaStr = "";
  let inMeta = null;
  let inBody = EMPTY_BYTES;
  let outMeta = EMPTY_BYTES;
  let outBody = EMPTY_BYTES;

  function ensureInMetaBytes() {
    if (inMeta === null) {
      inMeta = inMetaStr.length > 0 ? textEncoder.encode(inMetaStr) : EMPTY_BYTES;
    }
    return inMeta;
  }

  const tasks = new Map();
  const calls = new Map();
  // waitUntil maps observed from dispatch contexts, settled on trap recovery.
  // A single engine-level default map avoids allocating/retaining a new Map
  // per direct dispatch when the caller omits `context.waitUntilMap`.
  const defaultWaitUntilMap = new Map();
  const waitUntilMaps = new Set([defaultWaitUntilMap]);

  // Host-assigned task ids live strictly in 1..0x3ffffffe so they can never
  // collide with MoonBit background task ids (0x40000000..0x7ffffffe) nor
  // overflow a signed i32.
  const MAX_TASK_ID = 0x3ffffffe;

  function allocTaskId() {
    let id = nextTaskId;
    for (let scanned = 0; scanned < MAX_TASK_ID; scanned++) {
      if (!tasks.has(id)) {
        nextTaskId = id >= MAX_TASK_ID ? 1 : id + 1;
        return id;
      }
      id = id >= MAX_TASK_ID ? 1 : id + 1;
    }
    throw new Error("[moonflare] host task id space exhausted");
  }

  // The returned engine object, referenced by trap recovery for owner cleanup.
  let engine = null;

  function recoverFromTrap(err) {
    poisoned = true;
    initialized = false;
    registeredDispatch = null;
    registeredResolve = null;
    registeredSyncCallback = null;
    registeredCfResolve = null;
    registeredCfInvokeCb = null;
    generation++;
    calls.clear();
    const pending = Array.from(tasks.values());
    tasks.clear();
    for (const t of pending) {
      t.reject(err);
    }
    // Settle any pending waitUntil entries so nothing hangs.
    for (const map of waitUntilMaps) {
      settleAllWaitUntil(map);
    }
    waitUntilMaps.clear();
    waitUntilMaps.add(defaultWaitUntilMap);
    // Abort and release all live stream writers/handles owned by this engine.
    if (engine) {
      releaseHandlesByOwner(engine);
    }
  }

  function ensureInit() {
    if (poisoned) {
      instance = new WebAssembly.Instance(module, imports);
      exportsObj = instance.exports;
      if (engine) {
        engine.instance = instance;
        engine.exports = exportsObj;
      }
      initialized = false;
    }
    if (initialized) return;
    if (typeof exportsObj.mf_init === "function") {
      try {
        exportsObj.mf_init();
      } catch (err) {
        if (err instanceof WebAssembly.RuntimeError || err instanceof RangeError) {
          recoverFromTrap(err);
        } else {
          poisoned = true;
          initialized = false;
        }
        throw err;
      }
    }
    poisoned = false;
    initialized = true;
  }

  function resolveHostCall(callId, isOk, resMeta, resBody, callEntry, callGen) {
    // Ignore resolutions from a stale generation or a recycled call id.
    if (generation !== callGen || calls.get(callId) !== callEntry) return;
    calls.delete(callId);

    inMetaStr = typeof resMeta === "string" ? resMeta : "";
    inMeta = null;
    inBody = normalizeBody(resBody);

    const prevContext = activeContext;
    const prevTaskId = activeTaskId;
    activeContext = callEntry.context;
    activeTaskId = callEntry.taskId;
    try {
      const resolveFn = registeredResolve || exportsObj.mf_resolve;
      resolveFn(callId, isOk ? 1 : 0);
    } catch (err) {
      if (err instanceof WebAssembly.RuntimeError || err instanceof RangeError) {
        recoverFromTrap(err);
      } else {
        const task = callEntry.taskId !== null ? tasks.get(callEntry.taskId) : undefined;
        if (task) {
          tasks.delete(callEntry.taskId);
          task.reject(err);
        }
        // No owning task: swallow (background continuation) instead of letting
        // an unhandled rejection escape.
      }
    } finally {
      inMetaStr = "";
      inMeta = null;
      inBody = EMPTY_BYTES;
      outMeta = EMPTY_BYTES;
      outBody = EMPTY_BYTES;
      activeContext = prevContext;
      activeTaskId = prevTaskId;
    }
  }

  function dispatchHostCall(callId, op, metaStr) {
    const bodyCopy = outBody.length > 0 ? outBody.slice() : EMPTY_BYTES;

    const baseContext = activeContext || {};
    if (baseContext && typeof baseContext === "object" && !baseContext.waitUntilMap) {
      baseContext.waitUntilMap = defaultWaitUntilMap;
    }
    if (baseContext && baseContext.waitUntilMap) {
      waitUntilMaps.add(baseContext.waitUntilMap);
    }
    const taskId = activeTaskId;
    const callGen = generation;
    const callEntry = { context: baseContext, taskId, gen: callGen };
    calls.set(callId, callEntry);

    let isDeferred = false;

    // Per-call context carrying a `deferResolve` hook (used by host ops that
    // resolve inside `state.blockConcurrencyWhile`, e.g.).
    const callContext =
      baseContext && typeof baseContext === "object" ? { ...baseContext } : {};

    const resolve = (okFlag, resMeta, resBody) => {
      resolveHostCall(callId, okFlag, resMeta, resBody, callEntry, callGen);
    };

    callContext.deferResolve = (fn) => {
      isDeferred = true;
      fn(resolve);
    };

    let operation;
    try {
      operation = hostDispatch(op, metaStr, bodyCopy, callContext);
      if (
        callContext.waitUntilMap &&
        typeof callContext.waitUntilMap === "object"
      ) {
        waitUntilMaps.add(callContext.waitUntilMap);
      }
    } catch (err) {
      operation = Promise.reject(err);
    }

    Promise.resolve(operation).then(
      (res) => {
        if (isDeferred) return;
        if (res && res.__moonflareDeferred === true) return;
        try {
          resolve(true, res && res.meta, res && res.body);
        } catch {
          // swallow: resolveHostCall never throws
        }
      },
      (err) => {
        if (isDeferred) return;
        try {
          resolve(false, errorMessage(err), EMPTY_BYTES);
        } catch {
          // swallow
        }
      },
    );
  }

  function dispatchHostCallSync(op, metaStr) {
    const bodyCopy = outBody.length > 0 ? outBody.slice() : EMPTY_BYTES;
    outBody = EMPTY_BYTES;
    const baseContext = activeContext || {};
    const callContext =
      baseContext && typeof baseContext === "object" ? { ...baseContext } : {};
    callContext.runSyncCallback = (cbId) => {
      const syncCbFn = registeredSyncCallback || exportsObj.mf_run_sync_callback;
      if (typeof syncCbFn !== "function") {
        throw new Error(
          "[moonflare] Wasm module does not register or export mf_run_sync_callback",
        );
      }
      return syncCbFn(cbId);
    };
    try {
      const syncFn =
        hostDispatch && typeof hostDispatch.sync === "function"
          ? hostDispatch.sync
          : null;
      if (!syncFn) {
        throw new Error(
          `[moonflare] No synchronous host dispatcher available for "${op}"`,
        );
      }
      const res = syncFn(op, metaStr, bodyCopy, callContext);
      inMetaStr = res && typeof res.meta === "string" ? res.meta : "";
      inMeta = null;
      inBody = normalizeBody(res && res.body);
      return 1;
    } catch (err) {
      inMetaStr = errorMessage(err);
      inMeta = null;
      inBody = EMPTY_BYTES;
      return 0;
    }
  }

  function importsHostCall(callId) {
    const combined = textDecoder.decode(outMeta);
    const newline = combined.indexOf("\n");
    const op = newline === -1 ? combined : combined.slice(0, newline);
    const metaStr = newline === -1 ? "" : combined.slice(newline + 1);
    dispatchHostCall(callId, op, metaStr);
  }

  function finishTask(taskId, ok, meta) {
    const body = outBody.length > 0 ? outBody.slice() : EMPTY_BYTES;

    const task = tasks.get(taskId);
    if (!task) return;
    tasks.delete(taskId);
    if (ok) {
      task.resolve({ meta, body });
    } else {
      task.reject(
        new Error(meta && meta.length > 0 ? meta : `MoonFlare worker task ${taskId} failed`),
      );
    }
  }

  function importsTaskDone(taskId, ok) {
    finishTask(taskId, ok, textDecoder.decode(outMeta));
  }

  const imports = {
    mf: {
      in_meta_str() {
        return inMetaStr;
      },
      in_meta_len() {
        return ensureInMetaBytes().length;
      },
      in_meta_u32(offset) {
        return readU32LE(ensureInMetaBytes(), offset);
      },
      in_body_len() {
        return inBody.length;
      },
      in_body_u32(offset) {
        return readU32LE(inBody, offset);
      },
      out_meta_reset(len) {
        outMeta = new Uint8Array(len > 0 ? len : 0);
      },
      out_meta_u32(offset, val) {
        writeU32LE(outMeta, offset, val);
      },
      out_body_reset(len) {
        outBody = len > 0 ? new Uint8Array(len) : EMPTY_BYTES;
      },
      out_body_u32(offset, val) {
        writeU32LE(outBody, offset, val);
      },
      has_bulk() {
        return exportsObj && exportsObj.memory instanceof WebAssembly.Memory ? 1 : 0;
      },
      in_bulk(metaPtr, bodyPtr) {
        const mem = new Uint8Array(exportsObj.memory.buffer);
        const metaBytes = ensureInMetaBytes();
        if (metaBytes.length > 0) mem.set(metaBytes, metaPtr >>> 0);
        if (inBody.length > 0) mem.set(inBody, bodyPtr >>> 0);
      },
      in_body_bulk(bodyPtr) {
        if (inBody.length > 0) {
          new Uint8Array(exportsObj.memory.buffer).set(inBody, bodyPtr >>> 0);
        }
      },
      out_bulk(metaPtr, metaLen, bodyPtr, bodyLen) {
        const buf = exportsObj.memory.buffer;
        outMeta =
          metaLen > 0
            ? new Uint8Array(buf, metaPtr >>> 0, metaLen >>> 0).slice()
            : EMPTY_BYTES;
        outBody =
          bodyLen > 0
            ? new Uint8Array(buf, bodyPtr >>> 0, bodyLen >>> 0).slice()
            : EMPTY_BYTES;
      },
      out_body_bulk(bodyPtr, bodyLen) {
        outBody =
          bodyLen > 0
            ? new Uint8Array(exportsObj.memory.buffer, bodyPtr >>> 0, bodyLen >>> 0).slice()
            : EMPTY_BYTES;
      },
      host_call(callId) {
        importsHostCall(callId);
      },
      host_call_str(callId, op, metaStr) {
        dispatchHostCall(callId, op, metaStr);
      },
      host_call_sync_str(op, metaStr) {
        return dispatchHostCallSync(op, metaStr);
      },
      task_done(taskId, ok) {
        importsTaskDone(taskId, ok);
      },
      task_done_str(taskId, ok, metaStr) {
        finishTask(taskId, ok, metaStr);
      },
      register_dispatch(fn) {
        registeredDispatch = fn;
      },
      register_resolve(fn) {
        registeredResolve = fn;
      },
      register_sync_callback(fn) {
        registeredSyncCallback = fn;
      },
    },
  };

  if (typeof cfSysFactory === "function") {
    imports.cf_sys = cfSysFactory({
      getContext: () => activeContext,
      runInContext: (savedContext, fn) => {
        const prevContext = activeContext;
        const prevTaskId = activeTaskId;
        activeContext = savedContext;
        activeTaskId = null;
        try {
          return fn();
        } finally {
          activeContext = prevContext;
          activeTaskId = prevTaskId;
        }
      },
      retainHandleScope,
      releaseHandleScope,
      cfWorkers,
      cfEmail,
      streamToHandle: (stream) => {
        if (!stream) {
          throw new Error("[moonflare] cannot convert nullish stream to handle");
        }
        return allocHandle(stream, {
          kind: "stream-readable",
          onRelease: (s) => {
            try {
              if (s && typeof s.cancel === "function") s.cancel().catch(() => {});
            } catch {
              // ignore
            }
          },
        });
      },
      handleToStream: (id) => {
        const stream = getHandle(id);
        if (!stream) {
          throw new Error(`[moonflare] invalid stream handle ${id}`);
        }
        return stream;
      },
      onRegisterResolve: (fn) => {
        registeredCfResolve = fn;
      },
      onRegisterInvokeCb: (fn) => {
        registeredCfInvokeCb = fn;
      },
      invokeCallback: (cbId, arg) => {
        const invokeFn = registeredCfInvokeCb || exportsObj.mf_cf_sys_invoke_cb;
        if (typeof invokeFn !== "function") {
          return "cf_sys invoke callback is not registered";
        }
        return invokeFn(cbId, arg);
      },
      awaitPromise: (callId, promise) => {
        const callContext = activeContext;
        const callTaskId = activeTaskId;
        const callGen = generation;
        const settle = (okFlag, val) => {
          if (generation !== callGen) return;
          const resolveFn = registeredCfResolve || exportsObj.mf_cf_sys_resolve;
          if (typeof resolveFn !== "function") return;
          const prevContext = activeContext;
          const prevTaskId = activeTaskId;
          activeContext = callContext;
          activeTaskId = callTaskId;
          try {
            resolveFn(callId, okFlag ? 1 : 0, val);
          } catch (err) {
            if (err instanceof WebAssembly.RuntimeError || err instanceof RangeError) {
              recoverFromTrap(err);
            } else if (callTaskId !== null && tasks.has(callTaskId)) {
              const t = tasks.get(callTaskId);
              tasks.delete(callTaskId);
              t.reject(err);
            }
          } finally {
            activeContext = prevContext;
            activeTaskId = prevTaskId;
          }
        };
        Promise.resolve(promise).then(
          (val) => settle(1, val),
          (err) => settle(0, errorMessage(err)),
        );
      },
    });
  }

  let instance = new WebAssembly.Instance(module, imports);
  let exportsObj = instance.exports;

  function dispatch(kind, metaStr, bodyBytes, context = {}) {
    try {
      ensureInit();
    } catch (err) {
      return Promise.reject(err);
    }

    const dispatchFn = registeredDispatch || exportsObj.mf_dispatch;
    if (typeof dispatchFn !== "function") {
      return Promise.reject(
        new Error("[moonflare] Wasm module does not register or export mf_dispatch"),
      );
    }

    const taskId = allocTaskId();
    const taskContext = context || {};
    if (engine && !taskContext.engine) {
      taskContext.engine = engine;
    }
    if (cfWorkers && !taskContext.cfWorkers) {
      taskContext.cfWorkers = cfWorkers;
    }
    if (!taskContext.waitUntilMap) {
      taskContext.waitUntilMap = defaultWaitUntilMap;
    }
    waitUntilMaps.add(taskContext.waitUntilMap);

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

    inMetaStr = typeof metaStr === "string" ? metaStr : "";
    inMeta = null;
    inBody = normalizeBody(bodyBytes);

    const prevContext = activeContext;
    const prevTaskId = activeTaskId;
    activeContext = taskContext;
    activeTaskId = taskId;
    try {
      dispatchFn(taskId, kind);
    } catch (err) {
      if (err instanceof WebAssembly.RuntimeError || err instanceof RangeError) {
        recoverFromTrap(err);
      } else {
        tasks.delete(taskId);
        entry.reject(err);
      }
    } finally {
      inMetaStr = "";
      inMeta = null;
      inBody = EMPTY_BYTES;
      outMeta = EMPTY_BYTES;
      outBody = EMPTY_BYTES;
      activeContext = prevContext;
      activeTaskId = prevTaskId;
    }

    return promise;
  }

  engine = {
    dispatch,
    instance,
    imports,
    exports: exportsObj,
  };
  return engine;
}
