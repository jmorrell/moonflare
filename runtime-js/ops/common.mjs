const textEncoder = new TextEncoder();

export function emptyBody() {
  return new Uint8Array(0);
}

export function normalizeBody(body) {
  if (body === null || body === undefined) return emptyBody();
  if (body instanceof Uint8Array) return body;
  if (typeof ArrayBuffer !== "undefined" && body instanceof ArrayBuffer) {
    return new Uint8Array(body);
  }
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(body)) {
    return new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
  }
  if (typeof body === "string") return textEncoder.encode(body);
  if (Array.isArray(body)) return Uint8Array.from(body);
  return emptyBody();
}

export function parseMeta(metaJson, op) {
  if (metaJson === null || metaJson === undefined || metaJson === "") return {};
  if (typeof metaJson === "object") return metaJson;
  try {
    const parsed = JSON.parse(metaJson);
    return parsed && typeof parsed === "object" ? parsed : {};
  } catch (err) {
    throw new Error(
      `[moonflare] Invalid JSON metadata for host op "${op}": ${
        err && err.message ? err.message : String(err)
      }`,
    );
  }
}

function getObjectTag(v) {
  try {
    return Object.prototype.toString.call(v);
  } catch {
    return "";
  }
}

export function describeValueType(v) {
  if (v === null) return "null";
  if (v === undefined) return "undefined";
  if (typeof v !== "object") return typeof v;
  try {
    if (
      v.constructor &&
      typeof v.constructor.name === "string" &&
      v.constructor.name.length > 0
    ) {
      return v.constructor.name;
    }
  } catch {
    // ignore
  }
  const tag = getObjectTag(v);
  if (tag.startsWith("[object ") && tag.endsWith("]")) {
    return tag.slice(8, -1);
  }
  return "Object";
}

export function isArrayBufferValue(v) {
  if (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) return true;
  if (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer) {
    return true;
  }
  const tag = getObjectTag(v);
  return tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]";
}

export function isDateValue(v) {
  if (v instanceof Date) return true;
  return (
    getObjectTag(v) === "[object Date]" &&
    typeof v.getTime === "function" &&
    typeof v.toISOString === "function"
  );
}

export function isMapValue(v) {
  if (v instanceof Map) return true;
  return getObjectTag(v) === "[object Map]";
}

export function isSetValue(v) {
  if (v instanceof Set) return true;
  return getObjectTag(v) === "[object Set]";
}

export function assertStrictJsonValue(v) {
  if (v === null || v === undefined) return;
  const t = typeof v;
  if (t === "boolean" || t === "number" || t === "string") return;
  if (t === "bigint") {
    throw new Error(
      "[moonflare] Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead",
    );
  }
  if (t !== "object") return;
  if (Array.isArray(v)) return;
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
    throw new Error(
      `[moonflare] Cannot convert binary value (${describeValueType(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`,
    );
  }
  if (v instanceof Date) return;
  if (
    (typeof ArrayBuffer !== "undefined" && v instanceof ArrayBuffer) ||
    (typeof SharedArrayBuffer !== "undefined" && v instanceof SharedArrayBuffer)
  ) {
    throw new Error(
      `[moonflare] Cannot convert binary value (${describeValueType(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`,
    );
  }
  if (v instanceof Map) {
    throw new Error(
      "[moonflare] Cannot convert Map value to Json; use get_structured() instead",
    );
  }
  if (v instanceof Set) {
    throw new Error(
      "[moonflare] Cannot convert Set value to Json; use get_structured() instead",
    );
  }
  let isPlain = false;
  try {
    isPlain = v.constructor === Object || Object.getPrototypeOf(v) === null;
  } catch {
    // ignore
  }
  if (isPlain) return;
  const tag = getObjectTag(v);
  if (tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]") {
    throw new Error(
      `[moonflare] Cannot convert binary value (${describeValueType(v)}) to Json; use get_bytes(), get_structured(), or SqlStorage::exec_raw() instead`,
    );
  }
  if (tag === "[object Map]") {
    throw new Error(
      "[moonflare] Cannot convert Map value to Json; use get_structured() instead",
    );
  }
  if (tag === "[object Set]") {
    throw new Error(
      "[moonflare] Cannot convert Set value to Json; use get_structured() instead",
    );
  }
  if (tag === "[object BigInt]") {
    throw new Error(
      "[moonflare] Cannot convert BigInt value to Json; use get_structured() or SqlStorage::exec_raw() instead",
    );
  }
}

export function stringifyStrictJson(value) {
  return JSON.stringify(value, function (key, val) {
    const raw = this[key];
    assertStrictJsonValue(raw);
    if (val !== raw) {
      assertStrictJsonValue(val);
    }
    return val;
  });
}

export function ok(meta, body = emptyBody()) {
  return {
    meta: stringifyStrictJson(meta),
    body: normalizeBody(body),
  };
}

export function getBinding(context, name, op) {
  if (name === null || name === undefined || name === "") {
    throw new Error(`[moonflare] Host op "${op}" requires a binding name`);
  }
  const env = context && context.env;
  if (!env || env[name] === undefined || env[name] === null) {
    throw new Error(
      `[moonflare] Missing binding "${String(name)}" for host op "${op}"`,
    );
  }
  return env[name];
}

export function toHeaders(input) {
  const headers = new Headers();
  if (!input) return headers;
  if (Array.isArray(input)) {
    for (const entry of input) {
      if (!entry) continue;
      if (Array.isArray(entry)) {
        headers.append(String(entry[0]), String(entry[1] ?? ""));
      } else if (typeof entry === "object") {
        for (const [k, v] of Object.entries(entry)) {
          if (v !== undefined && v !== null) headers.append(k, String(v));
        }
      }
    }
    return headers;
  }
  if (typeof Headers !== "undefined" && input instanceof Headers) {
    return new Headers(input);
  }
  if (typeof input === "object") {
    for (const [k, v] of Object.entries(input)) {
      if (v !== undefined && v !== null) headers.append(k, String(v));
    }
  }
  return headers;
}

export function headersToArray(headers) {
  const out = [];
  if (!headers) return out;
  if (Array.isArray(headers)) {
    for (const entry of headers) {
      if (entry && entry.length >= 2) {
        out.push([String(entry[0]), String(entry[1])]);
      }
    }
    return out;
  }
  if (typeof headers.entries === "function") {
    for (const [k, v] of headers.entries()) out.push([k, String(v)]);
    return out;
  }
  if (typeof headers.forEach === "function") {
    headers.forEach((v, k) => out.push([String(k), String(v)]));
  }
  return out;
}

export function createHostDispatcher(handlers, syncHandlers = []) {
  async function executeHostOp(op, metaJson, bodyBytes, context = {}) {
    try {
      const meta = parseMeta(metaJson, op);
      const body = normalizeBody(bodyBytes);
      for (let i = 0; i < handlers.length; i++) {
        const res = await handlers[i](op, meta, body, context);
        if (res !== undefined) return res;
      }
      throw new Error(`[moonflare] Unknown host op "${op}"`);
    } catch (err) {
      if (err instanceof Error && err.message.startsWith("[moonflare]")) {
        throw err;
      }
      throw new Error(
        `[moonflare] Host op "${op}" failed: ${
          err && err.message ? err.message : String(err)
        }`,
      );
    }
  }
  executeHostOp.sync = function executeHostOpSync(op, metaJson, bodyBytes, context = {}) {
    try {
      const meta = parseMeta(metaJson, op);
      const body = normalizeBody(bodyBytes);
      for (let i = 0; i < syncHandlers.length; i++) {
        const res = syncHandlers[i](op, meta, body, context);
        if (res !== undefined) return res;
      }
      throw new Error(`[moonflare] Unknown synchronous host op "${op}"`);
    } catch (err) {
      if (err instanceof Error && err.message.startsWith("[moonflare]")) {
        throw err;
      }
      throw new Error(
        `[moonflare] Synchronous host op "${op}" failed: ${
          err && err.message ? err.message : String(err)
        }`,
      );
    }
  };
  return executeHostOp;
}

export function resolveEntrypointBaseClass(baseClass) {
  if (typeof baseClass === "function") return baseClass;
  return class {
    constructor(ctx, env) {
      this.ctx = ctx;
      this.env = env;
    }
  };
}

export function applyRetryableMethods(cls, className, retryable, retryableMethods) {
  if (!Array.isArray(retryableMethods) || retryableMethods.length === 0) return;
  if (typeof retryable !== "function") {
    throw new Error(
      `[moonflare] Durable Object "${className}" declared retryableMethods (${retryableMethods.join(", ")}) but retryable() from "cloudflare:durable-objects" was not provided`,
    );
  }
  const fns = retryableMethods.map((methodName) => {
    const fn = cls.prototype[methodName];
    if (typeof fn !== "function") {
      throw new Error(
        `[moonflare] Durable Object "${className}" cannot mark unknown method "${methodName}" as retryable`,
      );
    }
    return fn;
  });
  retryable(...fns);
}
