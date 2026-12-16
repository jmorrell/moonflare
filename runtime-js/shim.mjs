/**
 * Cloudflare Workers entrypoint and Durable Object class factories.
 *
 * These translate Cloudflare's event objects into MoonFlare's unified wire
 * protocol and hand them to either a JS or Wasm/WasmGC engine.
 */

const waitUntilMapsByEngine = new WeakMap();

function sharedWaitUntilMap(engine) {
  let map = waitUntilMapsByEngine.get(engine);
  if (!map) {
    map = new Map();
    waitUntilMapsByEngine.set(engine, map);
  }
  return map;
}

function makeContext(engine, env, ctx, extra = {}) {
  return {
    env: env || {},
    ctx: ctx || {},
    waitUntilMap: sharedWaitUntilMap(engine),
    ...extra,
  };
}

function headersToArray(headers) {
  const out = [];
  if (!headers) return out;
  if (typeof headers.entries === "function") {
    for (const [k, v] of headers.entries()) out.push([k, v]);
  } else if (typeof headers.forEach === "function") {
    headers.forEach((v, k) => out.push([String(k), String(v)]));
  } else if (Array.isArray(headers)) {
    for (const entry of headers) {
      if (entry && entry.length >= 2) out.push([String(entry[0]), String(entry[1])]);
    }
  }
  return out;
}

function arrayToHeaders(input) {
  const headers = new Headers();
  if (!input) return headers;
  if (Array.isArray(input)) {
    for (const entry of input) {
      if (!entry) continue;
      if (Array.isArray(entry)) {
        if (entry.length >= 2) headers.append(String(entry[0]), String(entry[1] ?? ""));
      } else if (typeof entry === "object") {
        for (const [k, v] of Object.entries(entry)) {
          if (v !== undefined && v !== null) headers.append(k, String(v));
        }
      }
    }
    return headers;
  }
  if (input instanceof Headers) return new Headers(input);
  if (typeof input === "object") {
    for (const [k, v] of Object.entries(input)) {
      if (v !== undefined && v !== null) headers.append(k, String(v));
    }
  }
  return headers;
}

function parseResultMeta(result) {
  if (!result || typeof result.meta !== "string" || result.meta.length === 0) {
    return {};
  }
  const parsed = JSON.parse(result.meta);
  if (!parsed || typeof parsed !== "object") {
    throw new Error("[moonflare] Worker returned non-object result metadata");
  }
  return parsed;
}

function makeResponse(result) {
  const meta = parseResultMeta(result);
  const status =
    typeof meta.status === "number" && Number.isInteger(meta.status)
      ? meta.status
      : 200;
  const headers = arrayToHeaders(meta.headers);
  const body = status === 204 || status === 304 ? null : result.body ?? null;
  return new Response(body, { status, headers });
}

async function requestBodyBytes(request) {
  if (!request || !request.body) return new Uint8Array(0);
  return new Uint8Array(await request.arrayBuffer());
}

export function createWorker({ engine, addServerTiming = false }) {
  if (!engine || typeof engine.dispatch !== "function") {
    throw new Error("[moonflare] createWorker requires an engine with dispatch()");
  }

  return {
    async fetch(request, env, ctx) {
      const started = typeof performance !== "undefined" ? performance.now() : Date.now();
      const body = await requestBodyBytes(request);
      const meta = JSON.stringify({
        method: request.method,
        url: request.url,
        headers: headersToArray(request.headers),
        cf: request.cf || {},
      });
      const result = await engine.dispatch(
        0,
        meta,
        body,
        makeContext(engine, env, ctx),
      );
      const response = makeResponse(result);
      if (addServerTiming) {
        const ended = typeof performance !== "undefined" ? performance.now() : Date.now();
        const duration = (ended - started).toFixed(2);
        response.headers.set("server-timing", `handler;dur=${duration}`);
      }
      return response;
    },

    async scheduled(event, env, ctx) {
      const meta = JSON.stringify({
        cron: event && event.cron !== undefined ? event.cron : "",
        scheduledTime:
          event && event.scheduledTime !== undefined ? event.scheduledTime : Date.now(),
      });
      const result = await engine.dispatch(
        1,
        meta,
        new Uint8Array(0),
        makeContext(engine, env, ctx),
      );
      const parsed = parseResultMeta(result);
      if (parsed && parsed.ok === false) {
        throw new Error("[moonflare] scheduled handler reported failure");
      }
    },

    async queue(batch, env, ctx) {
      const messages = (batch && Array.isArray(batch.messages) ? batch.messages : []).map(
        (msg) => ({
          id: msg.id,
          timestamp:
            msg.timestamp instanceof Date
              ? msg.timestamp.getTime()
              : msg.timestamp !== undefined
                ? msg.timestamp
                : Date.now(),
          attempts: msg.attempts !== undefined ? msg.attempts : 1,
          body: msg.body !== undefined ? msg.body : null,
        }),
      );
      const meta = JSON.stringify({
        queue: batch && batch.queue !== undefined ? batch.queue : "",
        messages,
      });
      const result = await engine.dispatch(
        2,
        meta,
        new Uint8Array(0),
        makeContext(engine, env, ctx),
      );
      const parsed = parseResultMeta(result);

      const msgById = new Map();
      const rawMessages = batch && Array.isArray(batch.messages) ? batch.messages : [];
      for (const m of rawMessages) {
        if (m && m.id !== undefined) msgById.set(m.id, m);
      }

      if (parsed.ackAll && typeof batch.ackAll === "function") {
        batch.ackAll();
      }
      if (parsed.retryAll && typeof batch.retryAll === "function") {
        batch.retryAll();
      }
      if (Array.isArray(parsed.acks)) {
        for (const id of parsed.acks) {
          const message = msgById.get(id);
          if (message && typeof message.ack === "function") {
            message.ack();
          } else if (typeof batch.ack === "function") {
            batch.ack(message || id);
          }
        }
      }
      if (Array.isArray(parsed.retries)) {
        for (const entry of parsed.retries) {
          if (!entry) continue;
          const id = typeof entry === "string" ? entry : entry.id;
          const message = msgById.get(id);
          const hasDelay =
            entry &&
            typeof entry === "object" &&
            entry.delaySeconds !== undefined &&
            entry.delaySeconds !== null;
          const retryOpts = hasDelay ? { delaySeconds: entry.delaySeconds } : undefined;
          if (message && typeof message.retry === "function") {
            if (retryOpts) message.retry(retryOpts);
            else message.retry();
          } else if (typeof batch.retry === "function") {
            if (retryOpts) batch.retry(message || id, retryOpts);
            else batch.retry(message || id);
          }
        }
      }
    },
  };
}

function durableObjectBase() {
  if (typeof globalThis !== "undefined" && typeof globalThis.DurableObject === "function") {
    return globalThis.DurableObject;
  }
  return Object;
}

export function createDurableObjectClass(
  className,
  getEngine,
  { baseClass, rpcMethods = [] } = {},
) {
  if (typeof getEngine !== "function") {
    throw new Error(
      "[moonflare] createDurableObjectClass requires a getEngine() function",
    );
  }
  const Base = typeof baseClass === "function" ? baseClass : durableObjectBase();

  class MoonFlareDurableObject extends Base {
    constructor(state, env) {
      if (Base === Object) {
        super();
      } else {
        super(state, env);
      }
      this.state = state;
      this.env = env;
      this.ctx = state;
    }

    get __moonflareDoId() {
      return this.state && this.state.id ? String(this.state.id) : "";
    }

    get __moonflareDoName() {
      const id = this.state && this.state.id;
      if (id && typeof id.name === "string") return id.name;
      if (id && id.name !== undefined && id.name !== null) return String(id.name);
      return null;
    }

    async fetch(request) {
      const engine = getEngine();
      const doId = this.__moonflareDoId;
      const doName = this.__moonflareDoName;
      const body = await requestBodyBytes(request);
      const meta = JSON.stringify({
        className,
        doId,
        doName,
        method: request.method,
        url: request.url,
        headers: headersToArray(request.headers),
      });
      const result = await engine.dispatch(
        3,
        meta,
        body,
        makeContext(engine, this.env, this.state, { doState: this.state }),
      );
      return makeResponse(result);
    }

    async alarm() {
      const engine = getEngine();
      const doId = this.__moonflareDoId;
      const doName = this.__moonflareDoName;
      const meta = JSON.stringify({
        className,
        doId,
        doName,
      });
      const result = await engine.dispatch(
        4,
        meta,
        new Uint8Array(0),
        makeContext(engine, this.env, this.state, { doState: this.state }),
      );
      const parsed = parseResultMeta(result);
      if (parsed && parsed.ok === false) {
        throw new Error("[moonflare] Durable Object alarm handler reported failure");
      }
    }
  }

  for (const methodName of rpcMethods) {
    MoonFlareDurableObject.prototype[methodName] = async function (...args) {
      const engine = getEngine();
      const doId = this.__moonflareDoId;
      const doName = this.__moonflareDoName;
      const meta = JSON.stringify({
        className,
        doId,
        doName,
        method: methodName,
        args,
      });
      const result = await engine.dispatch(
        5,
        meta,
        new Uint8Array(0),
        makeContext(engine, this.env, this.state, { doState: this.state }),
      );
      const parsed = parseResultMeta(result);
      return parsed && Object.prototype.hasOwnProperty.call(parsed, "result")
        ? parsed.result
        : null;
    };
  }

  return MoonFlareDurableObject;
}
