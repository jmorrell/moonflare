/**
 * Stage 3b: Emit `runtime-js/cf-sys-bridge.generated.mjs` — the tree-shakeable
 * ESM `"cf_sys"` import bridge consumed by MoonBit `--target wasm-gc` modules.
 */

import { GENERATED_HEADER, buildJsInvokeExpr } from "./emit-mbt.ts";
import type { Ir } from "./types.ts";

function emitBridgeEntry(
  importName: string,
  jsParams: string[],
  invokeExpr: string,
  isAsync: boolean,
): string {
  if (isAsync) {
    return `    ${JSON.stringify(importName)}(${jsParams.join(", ")}) {\n      try { return Promise.resolve(${invokeExpr}); } catch (err) { return Promise.reject(err); }\n    },`;
  }
  return `    ${JSON.stringify(importName)}(${jsParams.join(", ")}) {\n      return runSync(() => ${invokeExpr});\n    },`;
}

/** Emit `runtime-js/cf-sys-bridge.generated.mjs`. */
export function emitJsBridge(ir: Ir): string {
  const entries: string[] = [];

  for (const iface of ir.interfaces) {
    const typeName = iface.name;
    for (const prop of iface.properties) {
      entries.push(
        emitBridgeEntry(
          `${typeName}_get_${prop.jsName}`,
          ["self"],
          `self[${JSON.stringify(prop.jsName)}]`,
          prop.type.kind === "async",
        ),
      );
    }
    for (const c of iface.ctors || []) {
      entries.push(
        emitBridgeEntry(
          `${typeName}_ctor_${c.mbtName}`,
          c.params.map((p) => p.mbtName),
          buildJsInvokeExpr(`globalThis[${JSON.stringify(typeName)}]`, c, true),
          false,
        ),
      );
    }
    for (const sm of iface.staticMethods || []) {
      entries.push(
        emitBridgeEntry(
          `${typeName}_static_${sm.mbtName}`,
          sm.params.map((p) => p.mbtName),
          buildJsInvokeExpr(`globalThis[${JSON.stringify(typeName)}][${JSON.stringify(sm.jsName)}]`, sm),
          sm.returnType.kind === "async",
        ),
      );
    }
    for (const m of iface.methods) {
      entries.push(
        emitBridgeEntry(
          `${typeName}_${m.mbtName}`,
          ["self", ...m.params.map((p) => p.mbtName)],
          buildJsInvokeExpr(`self[${JSON.stringify(m.jsName)}]`, m),
          m.returnType.kind === "async",
        ),
      );
    }
  }

  for (const g of ir.globalFunctions) {
    entries.push(
      emitBridgeEntry(
        `global_${g.mbtName}`,
        g.params.map((p) => p.mbtName),
        buildJsInvokeExpr(`globalThis[${JSON.stringify(g.jsName)}]`, g),
        g.returnType.kind === "async",
      ),
    );
  }

  return `${GENERATED_HEADER}
// Tree-shakeable ESM "cf_sys" import bridge for MoonBit --target wasm-gc.

function errorMessage(err) {
  return err && typeof err.message === "string" && err.message.length > 0
    ? err.message
    : String(err);
}

export function createCfSysImports({
  getContext,
  runInContext = null,
  awaitPromise,
  resolvePromise,
  invokeCallback,
  onRegisterResolve = null,
  onRegisterInvokeCb = null,
  streamToHandle = null,
  handleToStream = null,
  retainHandleScope = null,
  releaseHandleScope = null,
  cfWorkers = null,
  cfEmail = null,
} = {}) {
  let lastError = null;
  const asyncCbSettlers = new Map();

  function retainActiveScope() {
    const ctx = typeof getContext === "function" ? getContext() : null;
    const scope = ctx && ctx.handleScope;
    if (scope && !scope.closed && typeof retainHandleScope === "function") {
      retainHandleScope(scope);
      return scope;
    }
    return null;
  }

  function releaseScope(scope) {
    if (scope && typeof releaseHandleScope === "function") {
      try {
        releaseHandleScope(scope);
      } catch {
        // ignore
      }
    }
  }

  function runSync(fn) {
    lastError = null;
    try {
      return fn();
    } catch (err) {
      lastError = errorMessage(err);
      return undefined;
    }
  }

  function getCfWorkersExport(exportName) {
    const mod = (globalThis && globalThis.__mf_cf_workers) || cfWorkers;
    if (!mod || mod[exportName] === undefined || mod[exportName] === null) {
      throw new Error(
        \`[moonflare/cf_sys] cloudflare:workers export "\${String(exportName)}" is not available\`,
      );
    }
    return mod[exportName];
  }

  function invokeScopedSync(cbId, arg) {
    const err = typeof invokeCallback === "function" ? invokeCallback(cbId, arg) : undefined;
    if (err !== null && err !== undefined) throw new Error(String(err));
  }

  function invokeScopedAsync(cbId, arg) {
    return new Promise((resolve, reject) => {
      asyncCbSettlers.set(cbId, { resolve, reject });
      try {
        const err = typeof invokeCallback === "function" ? invokeCallback(cbId, arg) : undefined;
        if (err !== null && err !== undefined) {
          asyncCbSettlers.delete(cbId);
          reject(new Error(String(err)));
        }
      } catch (e) {
        asyncCbSettlers.delete(cbId);
        reject(e);
      }
    });
  }

  return {
    // Core externref / primitive conversions
    identity(v) { return v; },
    js_undefined() { return undefined; },
    js_null() { return null; },
    is_nullish(v) { return v === null || v === undefined ? 1 : 0; },
    as_string(v) { return v === null || v === undefined ? "" : String(v); },
    as_bool(v) { return v ? 1 : 0; },
    as_double(v) { return Number(v); },
    as_int(v) { return Number(v) | 0; },
    from_string(s) { return String(s); },
    from_bool(v) { return Boolean(v); },
    from_int(v) { return Number(v) | 0; },
    from_double(v) { return Number(v); },
    bigint_from_string(s) { return BigInt(String(s)); },
    int64_to_string(v) {
      return runSync(() => {
        if (typeof v === "bigint") {
          if (v < -9223372036854775808n || v > 9223372036854775807n) {
            throw new Error(\`[cf_sys] bigint out of Int64 range: \${v.toString()}\`);
          }
          return v.toString();
        }
        if (typeof v === "number") {
          if (!Number.isFinite(v) || !Number.isInteger(v)) {
            throw new Error(\`[cf_sys] expected integer number or bigint for Int64, got \${v}\`);
          }
          const b = BigInt(v);
          if (b < -9223372036854775808n || b > 9223372036854775807n) {
            throw new Error(\`[cf_sys] number out of Int64 range: \${v}\`);
          }
          return b.toString();
        }
        throw new Error(\`[cf_sys] expected number or bigint for Int64, got \${typeof v}\`);
      });
    },
    date_from_js_value(v) {
      return runSync(() => {
        if (!(v instanceof Date)) {
          throw new Error("[cf_sys] expected Date instance for JsDate");
        }
        return v;
      });
    },
    date_from_epoch_ms(ms) { return new Date(Number(ms)); },
    date_epoch_ms(d) { return d.getTime(); },
    date_to_iso_string(d) { return Number.isNaN(d.getTime()) ? "Invalid Date" : d.toISOString(); },
    is_double_array_source(v) {
      return Array.isArray(v) || v instanceof Float32Array || v instanceof Float64Array ? 1 : 0;
    },
    object_keys(obj) {
      return obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function")
        ? Object.keys(obj)
        : [];
    },
    bytes_from_latin1(s) {
      const str = String(s);
      const out = new Uint8Array(str.length);
      for (let i = 0; i < str.length; i++) out[i] = str.charCodeAt(i) & 0xff;
      return out;
    },
    bytes_to_latin1(v) {
      return runSync(() => {
        let bytes;
        if (v instanceof Uint8Array) {
          bytes = v;
        } else if (v instanceof ArrayBuffer) {
          bytes = new Uint8Array(v);
        } else if (ArrayBuffer.isView(v)) {
          bytes = new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
        } else {
          throw new Error(
            "[cf_sys] value is not binary (expected Uint8Array, ArrayBuffer, or ArrayBufferView)",
          );
        }
        let out = "";
        for (let i = 0; i < bytes.length; i += 8192) {
          out += String.fromCharCode.apply(null, bytes.subarray(i, Math.min(i + 8192, bytes.length)));
        }
        return out;
      });
    },
    bytes_to_stream(v) {
      return runSync(() => {
        const bytes =
          v instanceof Uint8Array
            ? v
            : v instanceof ArrayBuffer
              ? new Uint8Array(v)
              : ArrayBuffer.isView(v)
                ? new Uint8Array(v.buffer, v.byteOffset, v.byteLength)
                : new Uint8Array(0);
        return new ReadableStream({
          start(controller) {
            if (bytes.length > 0) controller.enqueue(bytes);
            controller.close();
          },
        });
      });
    },
    stream_to_handle(stream) {
      const id = runSync(() => {
        if (typeof streamToHandle !== "function") {
          throw new Error("[moonflare/cf_sys] streamToHandle bridge is not available");
        }
        return streamToHandle(stream);
      });
      return id | 0;
    },
    handle_to_stream(id) {
      return runSync(() => {
        if (typeof handleToStream !== "function") {
          throw new Error("[moonflare/cf_sys] handleToStream bridge is not available");
        }
        return handleToStream(id | 0);
      });
    },
    array_new() { return []; },
    array_push(arr, v) { arr.push(v); },
    array_length(arr) { return arr && typeof arr.length === "number" ? arr.length : 0; },
    array_get(arr, index) { return arr[index]; },
    object_new() { return {}; },
    object_set(obj, key, value) {
      if (obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function")) {
        obj[key] = value;
      }
    },
    object_get(obj, key) {
      return obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function")
        ? obj[key]
        : undefined;
    },
    global_get(name) {
      return runSync(() => {
        const value = globalThis ? globalThis[name] : undefined;
        if (value === undefined || value === null) {
          throw new Error(\`[moonflare/cf_sys] global "\${String(name)}" is not available\`);
        }
        return value;
      });
    },
    json_parse(s) { return runSync(() => JSON.parse(String(s))); },
    json_stringify(v) {
      return runSync(() => {
        const s = JSON.stringify(v);
        return s === undefined ? "null" : s;
      });
    },
    has_error() { return lastError !== null ? 1 : 0; },
    take_error() {
      const msg = lastError || "";
      lastError = null;
      return msg;
    },
    env_binding(name) {
      return runSync(() => {
        const ctx = typeof getContext === "function" ? getContext() : null;
        const env = ctx && ctx.env;
        if (!env || env[name] === undefined || env[name] === null) {
          throw new Error(\`[moonflare/cf_sys] Missing env binding "\${String(name)}"\`);
        }
        return env[name];
      });
    },
    js_binding(envObj, name) {
      return runSync(() => {
        if (!envObj || typeof envObj !== "object" || envObj[name] === undefined || envObj[name] === null) {
          throw new Error(\`[moonflare/cf_sys] Missing env binding "\${String(name)}"\`);
        }
        return envObj[name];
      });
    },
    cf_workers_export(exportName) { return runSync(() => getCfWorkersExport(exportName)); },
    wait_until_promise(promise) {
      return runSync(() => {
        const waitUntil = getCfWorkersExport("waitUntil");
        const scope = retainActiveScope();
        const wrapped = Promise.resolve(promise).finally(() => releaseScope(scope));
        try {
          waitUntil(wrapped);
        } catch (err) {
          releaseScope(scope);
          throw err;
        }
        return undefined;
      });
    },
    wait_until_start(cbId) {
      return runSync(() => {
        const waitUntil = getCfWorkersExport("waitUntil");
        const savedCtx = typeof getContext === "function" ? getContext() : null;
        const scope = retainActiveScope();
        const promise = new Promise((resolve, reject) => {
          asyncCbSettlers.set(cbId, { resolve, reject, scope });
        });
        try {
          waitUntil(promise);
        } catch (err) {
          asyncCbSettlers.delete(cbId);
          releaseScope(scope);
          throw err;
        }
        Promise.resolve().then(() => {
          const start = () => {
            try {
              const err = typeof invokeCallback === "function" ? invokeCallback(cbId, undefined) : undefined;
              if (err !== null && err !== undefined) {
                const entry = asyncCbSettlers.get(cbId);
                if (entry) {
                  asyncCbSettlers.delete(cbId);
                  releaseScope(entry.scope);
                  entry.reject(new Error(String(err)));
                }
              }
            } catch (err) {
              const entry = asyncCbSettlers.get(cbId);
              if (entry) {
                asyncCbSettlers.delete(cbId);
                releaseScope(entry.scope);
                entry.reject(err);
              }
            }
          };
          if (typeof runInContext === "function") runInContext(savedCtx, start);
          else start();
        });
        return undefined;
      });
    },
    with_workers_scope_sync(exportName, arg1, arg2, arity, cbId) {
      return runSync(() => {
        const fn = getCfWorkersExport(exportName);
        if (arity === 2) fn(arg1, arg2, () => invokeScopedSync(cbId, undefined));
        else fn(arg1, () => invokeScopedSync(cbId, undefined));
        return undefined;
      });
    },
    with_workers_scope_async(exportName, arg1, arg2, arity, cbId) {
      return runSync(() => {
        const fn = getCfWorkersExport(exportName);
        return Promise.resolve(
          arity === 2
            ? fn(arg1, arg2, () => invokeScopedAsync(cbId, undefined))
            : fn(arg1, () => invokeScopedAsync(cbId, undefined)),
        );
      });
    },
    rpc_stub_new(target) {
      return runSync(() => new (getCfWorkersExport("RpcStub"))(target));
    },
    rpc_stub_dup(stub) { return runSync(() => stub.dup()); },
    rpc_dispose(target) {
      return runSync(() => {
        if (target && typeof Symbol !== "undefined" && typeof target[Symbol.dispose] === "function") {
          target[Symbol.dispose]();
        }
        return undefined;
      });
    },
    rpc_stub_call(stub, methodName, args) {
      try {
        if (!stub || typeof stub[methodName] !== "function") {
          return Promise.reject(new Error(\`[cf_sys] RpcStub method "\${String(methodName)}" is not a function\`));
        }
        return Promise.resolve(stub[methodName](...(Array.isArray(args) ? args : [])));
      } catch (err) {
        return Promise.reject(err);
      }
    },
    rpc_target_is_instance(v) {
      const mod = (globalThis && globalThis.__mf_cf_workers) || cfWorkers;
      const RpcTargetCtor = mod && mod.RpcTarget;
      return typeof RpcTargetCtor === "function" && v instanceof RpcTargetCtor ? 1 : 0;
    },
    await_promise(callId, promise) {
      if (typeof awaitPromise === "function") {
        awaitPromise(callId, promise);
        return;
      }
      Promise.resolve(promise).then(
        (val) => resolvePromise(callId, 1, val),
        (err) => resolvePromise(callId, 0, errorMessage(err)),
      );
    },
    register_resolve(fn) {
      if (typeof onRegisterResolve === "function") onRegisterResolve(fn);
    },
    register_invoke_cb(fn) {
      if (typeof onRegisterInvokeCb === "function") onRegisterInvokeCb(fn);
    },
    settle_async_cb(cbId, okFlag, errMsg) {
      const entry = asyncCbSettlers.get(cbId);
      if (!entry) return;
      asyncCbSettlers.delete(cbId);
      releaseScope(entry.scope);
      if (okFlag) entry.resolve(undefined);
      else entry.reject(new Error(String(errMsg || "cf_sys async callback error")));
    },
    tracing_enter_span_sync(self, name, cbId) {
      return runSync(() => {
        self.enterSpan(name, (span) => invokeScopedSync(cbId, span));
        return undefined;
      });
    },
    tracing_enter_span_async(self, name, cbId) {
      return runSync(() => Promise.resolve(self.enterSpan(name, (span) => invokeScopedAsync(cbId, span))));
    },
    tracing_with_active_span_sync(self, span, cbId) {
      return runSync(() => {
        self.withActiveSpan(span, () => invokeScopedSync(cbId, undefined));
        return undefined;
      });
    },
    tracing_with_active_span_async(self, span, cbId) {
      return runSync(() => Promise.resolve(self.withActiveSpan(span, () => invokeScopedAsync(cbId, undefined))));
    },
    EmailMessage_ctor_new(from, to, raw) {
      return runSync(() => {
        const mod = (globalThis && globalThis.__mf_cf_email) || cfEmail;
        const Ctor = mod && mod.EmailMessage;
        if (typeof Ctor !== "function") {
          throw new Error('[cf_sys] cloudflare:email export "EmailMessage" is not available');
        }
        return new Ctor(from, to, raw);
      });
    },

    // Generated Cloudflare binding & API methods
${entries.join("\n")}
  };
}
`;
}
