/**
 * Cloudflare binding dispatcher for MoonFlare's unified host bridge.
 *
 * Implements every host opcode described in AGENTS.md. All operations are
 * zero-dependency and rely only on the standard Cloudflare Workers bindings
 * available on `context.env` / `context.ctx`.
 */

const textEncoder = new TextEncoder();

function emptyBody() {
  return new Uint8Array(0);
}

function normalizeBody(body) {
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

function parseMeta(metaJson, op) {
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

function ok(meta, body = emptyBody()) {
  return {
    meta: JSON.stringify(meta),
    body: normalizeBody(body),
  };
}

function getBinding(context, name, op) {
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

function toHeaders(input) {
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

function headersToArray(headers) {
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

function getDoState(context, meta, op) {
  const doId = meta.doId === undefined || meta.doId === null ? "" : String(meta.doId);
  if (context && context.doState) {
    const boundId = context.doState.id ? String(context.doState.id) : "";
    if (doId && boundId && doId !== boundId) {
      throw new Error(
        `[moonflare] Durable Object isolation violation in "${op}": requested doId "${doId}" does not match bound instance "${boundId}"`,
      );
    }
    return context.doState;
  }
  const doStates = context && context.doStates;
  const state = doStates && typeof doStates.get === "function" ? doStates.get(doId) : undefined;
  if (!state) {
    throw new Error(
      `[moonflare] No Durable Object state registered for doId "${doId}" in host op "${op}"`,
    );
  }
  return state;
}

function prepareStatement(db, sql, params) {
  if (!db || typeof db.prepare !== "function") {
    throw new Error("[moonflare] D1 binding does not implement prepare()");
  }
  const stmt = db.prepare(String(sql));
  if (Array.isArray(params) && params.length > 0) {
    return stmt.bind(...params);
  }
  return stmt;
}

function serializeD1Result(res) {
  return {
    results: res && Array.isArray(res.results) ? res.results : [],
    success: res && typeof res.success === "boolean" ? res.success : true,
    meta: res && res.meta ? res.meta : {},
  };
}

function r2Summary(obj, key) {
  return {
    found: true,
    key: obj && obj.key !== undefined ? obj.key : key,
    size: obj && obj.size !== undefined ? obj.size : 0,
    etag: obj && obj.etag !== undefined ? obj.etag : "",
    httpMetadata: (obj && obj.httpMetadata) || {},
    customMetadata: (obj && obj.customMetadata) || {},
  };
}

function r2ListObject(obj) {
  return {
    key: obj.key,
    size: obj.size !== undefined ? obj.size : 0,
    etag: obj.etag !== undefined ? obj.etag : "",
    uploaded:
      obj.uploaded instanceof Date
        ? obj.uploaded.toISOString()
        : obj.uploaded !== undefined
          ? obj.uploaded
          : null,
    httpMetadata: obj.httpMetadata || {},
    customMetadata: obj.customMetadata || {},
  };
}

function waitUntilKey(meta) {
  const hasBg = meta.bgId !== undefined && meta.bgId !== null;
  const hasTask = meta.taskId !== undefined && meta.taskId !== null;
  if (hasBg && hasTask) return `${meta.taskId}:${meta.bgId}`;
  if (hasBg) return String(meta.bgId);
  if (hasTask) return String(meta.taskId);
  return "default";
}

async function dispatchHostOp(op, meta, body, context) {
  switch (op) {
    case "env.var": {
      const env = (context && context.env) || {};
      const value = env[meta.name];
      if (value === undefined || value === null) {
        return ok({ value: null });
      }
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

    case "fetch": {
      if (!meta.url) {
        throw new Error('[moonflare] Host op "fetch" requires metadata.url');
      }
      const method = String(meta.method || "GET").toUpperCase();
      const init = {
        method,
        headers: toHeaders(meta.headers),
      };
      if (method !== "GET" && method !== "HEAD") {
        init.body = body;
      }
      const response = await globalThis.fetch(String(meta.url), init);
      const resBody = new Uint8Array(await response.arrayBuffer());
      return ok(
        {
          status: response.status,
          headers: headersToArray(response.headers),
        },
        resBody,
      );
    }

    case "kv.get": {
      const kv = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const type = meta.type || "text";
      if (type === "bytes") {
        const value = await kv.get(key, "arrayBuffer");
        if (value === null || value === undefined) return ok({ found: false });
        return ok({ found: true }, new Uint8Array(value));
      }
      if (type === "json") {
        const value = await kv.get(key, "json");
        if (value === null || value === undefined) return ok({ found: false });
        return ok({ found: true, value });
      }
      const value = await kv.get(key, "text");
      if (value === null || value === undefined) return ok({ found: false });
      return ok({ found: true, value });
    }

    case "kv.put": {
      const kv = getBinding(context, meta.binding, op);
      const options = {};
      if (meta.expirationTtl !== undefined && meta.expirationTtl !== null) {
        options.expirationTtl = meta.expirationTtl;
      }
      if (meta.expiration !== undefined && meta.expiration !== null) {
        options.expiration = meta.expiration;
      }
      if (meta.metadata !== undefined && meta.metadata !== null) {
        options.metadata = meta.metadata;
      }
      await kv.put(String(meta.key), body, options);
      return ok({ ok: true });
    }

    case "kv.delete": {
      const kv = getBinding(context, meta.binding, op);
      await kv.delete(String(meta.key));
      return ok({ ok: true });
    }

    case "kv.list": {
      const kv = getBinding(context, meta.binding, op);
      const options = {};
      if (meta.prefix !== undefined && meta.prefix !== null) options.prefix = meta.prefix;
      if (meta.limit !== undefined && meta.limit !== null) options.limit = meta.limit;
      if (meta.cursor !== undefined && meta.cursor !== null) options.cursor = meta.cursor;
      const res = await kv.list(options);
      const rawKeys = res && Array.isArray(res.keys) ? res.keys : [];
      const keys = rawKeys.map((k) => ({
        name: k.name,
        expiration: k.expiration !== undefined ? k.expiration : null,
        metadata: k.metadata !== undefined ? k.metadata : null,
      }));
      const listComplete =
        res && res.list_complete !== undefined
          ? Boolean(res.list_complete)
          : res && res.listComplete !== undefined
            ? Boolean(res.listComplete)
            : true;
      return ok({
        keys,
        list_complete: listComplete,
        cursor: res && res.cursor !== undefined ? res.cursor : null,
      });
    }

    case "d1.exec": {
      const db = getBinding(context, meta.binding, op);
      if (!db || typeof db.exec !== "function") {
        throw new Error('[moonflare] D1 binding does not implement exec()');
      }
      const res = await db.exec(String(meta.sql));
      return ok({
        count: res && res.count !== undefined ? res.count : 0,
        duration: res && res.duration !== undefined ? res.duration : 0,
      });
    }

    case "d1.all": {
      const db = getBinding(context, meta.binding, op);
      const stmt = prepareStatement(db, meta.sql, meta.params);
      const res = await stmt.all();
      return ok(serializeD1Result(res));
    }

    case "d1.first": {
      const db = getBinding(context, meta.binding, op);
      const stmt = prepareStatement(db, meta.sql, meta.params);
      const row =
        meta.column !== undefined && meta.column !== null
          ? await stmt.first(String(meta.column))
          : await stmt.first();
      if (row === null || row === undefined) return ok({ found: false });
      return ok({ found: true, result: row });
    }

    case "d1.run": {
      const db = getBinding(context, meta.binding, op);
      const stmt = prepareStatement(db, meta.sql, meta.params);
      const res = await stmt.run();
      return ok({
        success: res && typeof res.success === "boolean" ? res.success : true,
        meta: (res && res.meta) || {},
      });
    }

    case "d1.batch": {
      const db = getBinding(context, meta.binding, op);
      if (!db || typeof db.batch !== "function") {
        throw new Error('[moonflare] D1 binding does not implement batch()');
      }
      const statements = Array.isArray(meta.statements) ? meta.statements : [];
      const prepared = statements.map((s) => prepareStatement(db, s.sql, s.params));
      const res = await db.batch(prepared);
      const results = Array.isArray(res) ? res.map(serializeD1Result) : [];
      return ok({ results });
    }

    case "r2.get": {
      const bucket = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const obj = await bucket.get(key);
      if (obj === null || obj === undefined) {
        return ok({ found: false });
      }
      const resBody =
        typeof obj.arrayBuffer === "function"
          ? new Uint8Array(await obj.arrayBuffer())
          : emptyBody();
      return ok(r2Summary(obj, key), resBody);
    }

    case "r2.put": {
      const bucket = getBinding(context, meta.binding, op);
      const options = {};
      if (meta.httpMetadata !== undefined && meta.httpMetadata !== null) {
        options.httpMetadata = meta.httpMetadata;
      }
      if (meta.customMetadata !== undefined && meta.customMetadata !== null) {
        options.customMetadata = meta.customMetadata;
      }
      const res = await bucket.put(String(meta.key), body, options);
      return ok({
        key: res && res.key !== undefined ? res.key : String(meta.key),
        size: res && res.size !== undefined ? res.size : body.byteLength,
        etag: res && res.etag !== undefined ? res.etag : "",
      });
    }

    case "r2.delete": {
      const bucket = getBinding(context, meta.binding, op);
      const keys = Array.isArray(meta.keys)
        ? meta.keys.map((k) => String(k))
        : meta.key !== undefined && meta.key !== null
          ? [String(meta.key)]
          : [];
      if (keys.length === 0) return ok({ ok: true });
      await bucket.delete(keys.length === 1 ? keys[0] : keys);
      return ok({ ok: true });
    }

    case "r2.head": {
      const bucket = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const obj = await bucket.head(key);
      if (obj === null || obj === undefined) return ok({ found: false });
      return ok(r2Summary(obj, key));
    }

    case "r2.list": {
      const bucket = getBinding(context, meta.binding, op);
      const options = {};
      if (meta.prefix !== undefined && meta.prefix !== null) options.prefix = meta.prefix;
      if (meta.limit !== undefined && meta.limit !== null) options.limit = meta.limit;
      if (meta.cursor !== undefined && meta.cursor !== null) options.cursor = meta.cursor;
      if (meta.delimiter !== undefined && meta.delimiter !== null) {
        options.delimiter = meta.delimiter;
      }
      const res = await bucket.list(options);
      const objects = res && Array.isArray(res.objects) ? res.objects.map(r2ListObject) : [];
      return ok({
        objects,
        truncated: Boolean(res && res.truncated),
        cursor: res && res.cursor !== undefined ? res.cursor : null,
        delimitedPrefixes:
          res && Array.isArray(res.delimitedPrefixes) ? res.delimitedPrefixes : [],
      });
    }

    case "do.fetch": {
      const ns = getBinding(context, meta.binding, op);
      let id;
      if (meta.name !== undefined && meta.name !== null) {
        if (typeof ns.idFromName !== "function") {
          throw new Error(
            '[moonflare] Durable Object namespace does not implement idFromName()',
          );
        }
        id = ns.idFromName(String(meta.name));
      } else if (meta.id !== undefined && meta.id !== null) {
        if (typeof ns.idFromString !== "function") {
          throw new Error(
            '[moonflare] Durable Object namespace does not implement idFromString()',
          );
        }
        id = ns.idFromString(String(meta.id));
      } else {
        throw new Error('[moonflare] Host op "do.fetch" requires metadata.name or metadata.id');
      }
      const stub = ns.get(id);
      const method = String(meta.method || "GET").toUpperCase();
      const url = meta.url !== undefined && meta.url !== null ? String(meta.url) : "https://do/";
      const init = {
        method,
        headers: toHeaders(meta.headers),
      };
      if (method !== "GET" && method !== "HEAD") {
        init.body = body;
      }
      const request = new Request(url, init);
      const response = await stub.fetch(request);
      const resBody = new Uint8Array(await response.arrayBuffer());
      return ok(
        {
          status: response.status,
          headers: headersToArray(response.headers),
        },
        resBody,
      );
    }

    case "do.storage.get": {
      const state = getDoState(context, meta, op);
      const value = await state.storage.get(String(meta.key));
      if (value === undefined) return ok({ found: false });
      return ok({ found: true, value });
    }

    case "do.storage.put": {
      const state = getDoState(context, meta, op);
      await state.storage.put(String(meta.key), meta.value);
      return ok({ ok: true });
    }

    case "do.storage.delete": {
      const state = getDoState(context, meta, op);
      const deleted = await state.storage.delete(String(meta.key));
      return ok({ deleted: deleted === undefined ? true : Boolean(deleted) });
    }

    case "do.storage.list": {
      const state = getDoState(context, meta, op);
      const options = {};
      if (meta.prefix !== undefined && meta.prefix !== null) options.prefix = meta.prefix;
      if (meta.limit !== undefined && meta.limit !== null) options.limit = meta.limit;
      const res = await state.storage.list(options);
      let entries;
      if (res instanceof Map) {
        entries = Array.from(res.entries());
      } else if (res && typeof res.entries === "function") {
        entries = Array.from(res.entries());
      } else if (res && typeof res === "object") {
        entries = Object.entries(res);
      } else {
        entries = [];
      }
      return ok({ entries });
    }

    case "do.storage.set_alarm": {
      const state = getDoState(context, meta, op);
      await state.storage.setAlarm(meta.scheduledTime);
      return ok({ ok: true });
    }

    case "do.storage.get_alarm": {
      const state = getDoState(context, meta, op);
      const alarm = await state.storage.getAlarm();
      return ok({ alarm: alarm === undefined ? null : alarm });
    }

    case "do.storage.delete_alarm": {
      const state = getDoState(context, meta, op);
      await state.storage.deleteAlarm();
      return ok({ ok: true });
    }

    case "queue.send": {
      const queue = getBinding(context, meta.binding, op);
      if (!queue || typeof queue.send !== "function") {
        throw new Error('[moonflare] Queue binding does not implement send()');
      }
      const options = {};
      if (meta.contentType !== undefined && meta.contentType !== null) {
        options.contentType = meta.contentType;
      }
      if (meta.delaySeconds !== undefined && meta.delaySeconds !== null) {
        options.delaySeconds = meta.delaySeconds;
      }
      if (Object.keys(options).length > 0) {
        await queue.send(meta.body, options);
      } else {
        await queue.send(meta.body);
      }
      return ok({ ok: true });
    }

    case "queue.send_batch": {
      const queue = getBinding(context, meta.binding, op);
      if (!queue || typeof queue.sendBatch !== "function") {
        throw new Error('[moonflare] Queue binding does not implement sendBatch()');
      }
      const messages = (Array.isArray(meta.messages) ? meta.messages : []).map((m) => {
        const msg = { body: m && m.body };
        if (m && m.contentType !== undefined && m.contentType !== null) {
          msg.contentType = m.contentType;
        }
        if (m && m.delaySeconds !== undefined && m.delaySeconds !== null) {
          msg.delaySeconds = m.delaySeconds;
        }
        return msg;
      });
      await queue.sendBatch(messages);
      return ok({ ok: true });
    }

    default:
      throw new Error(`[moonflare] Unknown host op "${op}"`);
  }
}

/**
 * Execute a single host operation coming from a compiled MoonBit worker.
 *
 * @param {string} op
 * @param {string} metaJson
 * @param {Uint8Array} bodyBytes
 * @param {{ env?: Record<string, any>, ctx?: any, doStates?: Map<string, any>, waitUntilMap?: Map<string, any> }} context
 * @returns {Promise<{ meta: string, body: Uint8Array }>}
 */
export async function executeHostOp(op, metaJson, bodyBytes, context = {}) {
  try {
    const meta = parseMeta(metaJson, op);
    const body = normalizeBody(bodyBytes);
    return await dispatchHostOp(op, meta, body, context || {});
  } catch (err) {
    const message = err && err.message ? err.message : String(err);
    if (message.startsWith("[moonflare]")) throw err;
    const wrapped = new Error(`[moonflare] Host op "${op}" failed: ${message}`);
    if (err && err.stack) wrapped.cause = err;
    throw wrapped;
  }
}
