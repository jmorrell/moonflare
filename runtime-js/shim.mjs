/**
 * Cloudflare Workers entrypoint and Durable Object class factories.
 *
 * These translate Cloudflare's event objects into MoonFlare's unified wire
 * protocol and hand them to either a JS or Wasm/WasmGC engine.
 */

import {
  allocHandle,
  takeHandle,
  releaseHandle,
  getOrAllocHandle,
  releaseHandleForObject,
  beginHandleScope,
  endHandleScope,
  retainHandleScope,
  releaseHandleScope,
  retainObjectHandle,
  releaseObjectHandle,
  getHandleEntry,
} from "./ops/handles.mjs";
import { cancelAndUnlockStream } from "./ops/stream.mjs";
import {
  applyRetryableMethods,
  resolveEntrypointBaseClass,
  stringifyStrictJson,
} from "./ops/common.mjs";
import { makeNonRetryableError } from "./ops/workflow.mjs";

const KIND_WORKFLOW_RUN = 13;
const KIND_PIPELINE_TRANSFORM = 15;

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
    engine,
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

function isNullBodyStatus(status) {
  return status === 204 || status === 205 || status === 304;
}

function makeResponse(result, scope) {
  const meta = parseResultMeta(result);
  const status =
    typeof meta.status === "number" && Number.isInteger(meta.status)
      ? meta.status
      : 200;
  const headers = arrayToHeaders(meta.headers);
  if (meta.webSocketHandle) {
    const webSocket = takeHandle(meta.webSocketHandle, "websocket");
    if (
      !webSocket ||
      (typeof webSocket !== "object" && typeof webSocket !== "function")
    ) {
      throw new Error("[moonflare] Worker returned an invalid WebSocket handle");
    }
    return new Response(null, { status: 101, headers, webSocket });
  }
  if (meta.streamHandle) {
    const streamEntry = getHandleEntry(meta.streamHandle);
    const pairWriter = streamEntry && streamEntry.pairWriter;
    if (isNullBodyStatus(status)) {
      // 204/205/304 MUST NOT carry a body/stream. Cancel the stream (including
      // any cached reader) and abort/release its paired writer before throwing.
      const invalid = takeHandle(meta.streamHandle, "stream-readable");
      cancelAndUnlockStream(invalid);
      if (pairWriter && pairWriter.entry && !pairWriter.entry.closed) {
        try {
          pairWriter.entry.writer
            .abort(new Error(`HTTP ${status} response must not have a body`))
            .catch(() => {});
        } catch {
          // ignore
        }
        releaseHandle(pairWriter.writerHandle, "stream-writer");
      }
      throw new Error(
        `[moonflare] HTTP ${status} response must not have a stream or body`,
      );
    }
    const stream = takeHandle(meta.streamHandle, "stream-readable");
    if (
      !stream ||
      (typeof stream !== "object" && typeof stream !== "function")
    ) {
      throw new Error("[moonflare] Worker returned an invalid stream handle");
    }
    // Only retain the originating dispatch scope if the paired writer is still
    // open; if the producer already finished/aborted before makeResponse ran,
    // its onRelease has already executed and retaining here would leak `scope`.
    let retainedScope = false;
    if (pairWriter && pairWriter.entry && !pairWriter.entry.closed && scope) {
      retainHandleScope(scope);
      retainedScope = true;
      pairWriter.entry.onFinish = () => releaseHandleScope(scope);
    }
    try {
      return new Response(stream, { status, headers });
    } catch (err) {
      // Constructing the Response failed (e.g. a cached reader already locked
      // the stream). Unlock & cancel it, abort & release the paired writer, and
      // release any scope reference we retained above.
      cancelAndUnlockStream(stream);
      if (pairWriter && pairWriter.entry) {
        if (!pairWriter.entry.closed) {
          try {
            pairWriter.entry.writer
              .abort(new Error(err && err.message ? err.message : String(err)))
              .catch(() => {});
          } catch {
            // ignore
          }
          releaseHandle(pairWriter.writerHandle, "stream-writer");
        } else if (retainedScope && typeof pairWriter.entry.onFinish === "function") {
          const finish = pairWriter.entry.onFinish;
          pairWriter.entry.onFinish = null;
          finish();
        }
      } else if (retainedScope) {
        releaseHandleScope(scope);
      }
      throw err;
    }
  }
  const body = isNullBodyStatus(status) ? null : result.body ?? null;
  return new Response(body, { status, headers });
}

async function requestBodyBytes(request) {
  if (!request || !request.body) return new Uint8Array(0);
  return new Uint8Array(await request.arrayBuffer());
}

export function createWorker({
  engine,
  addServerTiming = false,
  streamRequestBody = false,
}) {
  if (!engine || typeof engine.dispatch !== "function") {
    throw new Error("[moonflare] createWorker requires an engine with dispatch()");
  }

  return {
    async fetch(request, env, ctx) {
      const scope = beginHandleScope();
      try {
        const started = typeof performance !== "undefined" ? performance.now() : Date.now();
        let body;
        let bodyStreamHandle = 0;
        if (streamRequestBody && request && request.body) {
          body = new Uint8Array(0);
          bodyStreamHandle = allocHandle(request.body, {
            kind: "stream-readable",
            scope,
            onRelease: cancelAndUnlockStream,
          });
        } else {
          body = await requestBodyBytes(request);
        }
        const meta = JSON.stringify({
          method: request.method,
          url: request.url,
          headers: headersToArray(request.headers),
          cf: request.cf || {},
          ...(bodyStreamHandle ? { bodyStreamHandle } : {}),
        });
        const result = await engine.dispatch(
          0,
          meta,
          body,
          makeContext(engine, env, ctx, { handleScope: scope }),
        );
        const response = makeResponse(result, scope);
        if (addServerTiming && !(response.status === 101 || response.webSocket)) {
          const ended = typeof performance !== "undefined" ? performance.now() : Date.now();
          const duration = (ended - started).toFixed(2);
          response.headers.set("server-timing", `handler;dur=${duration}`);
        }
        return response;
      } finally {
        endHandleScope(scope);
      }
    },

    async scheduled(event, env, ctx) {
      const scope = beginHandleScope();
      try {
        const meta = JSON.stringify({
          cron: event && event.cron !== undefined ? event.cron : "",
          scheduledTime:
            event && event.scheduledTime !== undefined ? event.scheduledTime : Date.now(),
        });
        const result = await engine.dispatch(
          1,
          meta,
          new Uint8Array(0),
          makeContext(engine, env, ctx, { handleScope: scope }),
        );
        const parsed = parseResultMeta(result);
        if (parsed && parsed.ok === false) {
          throw new Error("[moonflare] scheduled handler reported failure");
        }
      } finally {
        endHandleScope(scope);
      }
    },

    async queue(batch, env, ctx) {
      const scope = beginHandleScope();
      try {
        const binaryChunks = [];
        let binaryOffset = 0;
        const messages = (batch && Array.isArray(batch.messages) ? batch.messages : []).map(
          (msg) => {
            const base = {
              id: msg.id,
              timestamp:
                msg.timestamp instanceof Date
                  ? msg.timestamp.getTime()
                  : msg.timestamp !== undefined
                    ? msg.timestamp
                    : Date.now(),
              attempts: msg.attempts !== undefined ? msg.attempts : 1,
            };
            const rawBody = msg.body;
            let bin = null;
            if (rawBody instanceof Uint8Array) {
              bin = rawBody;
            } else if (rawBody instanceof ArrayBuffer) {
              bin = new Uint8Array(rawBody);
            } else if (ArrayBuffer.isView(rawBody)) {
              bin = new Uint8Array(rawBody.buffer, rawBody.byteOffset, rawBody.byteLength);
            }
            if (bin !== null) {
              const bodyOffset = binaryOffset;
              const bodyLength = bin.byteLength;
              binaryChunks.push(bin);
              binaryOffset += bodyLength;
              return {
                ...base,
                body: null,
                bodyOffset,
                bodyLength,
              };
            }
            return {
              ...base,
              body: rawBody !== undefined ? rawBody : null,
            };
          },
        );
        let dispatchBody;
        if (binaryOffset === 0) {
          dispatchBody = new Uint8Array(0);
        } else if (binaryChunks.length === 1) {
          const single = binaryChunks[0];
          dispatchBody =
            single.byteOffset === 0 && single.byteLength === single.buffer.byteLength
              ? single
              : new Uint8Array(single);
        } else {
          dispatchBody = new Uint8Array(binaryOffset);
          let pos = 0;
          for (const chunk of binaryChunks) {
            dispatchBody.set(chunk, pos);
            pos += chunk.byteLength;
          }
        }
        const meta = JSON.stringify({
          queue: batch && batch.queue !== undefined ? batch.queue : "",
          messages,
        });
        const result = await engine.dispatch(
          2,
          meta,
          dispatchBody,
          makeContext(engine, env, ctx, { handleScope: scope }),
        );
        const parsed = parseResultMeta(result);

        const msgById = new Map();
        const rawMessages = batch && Array.isArray(batch.messages) ? batch.messages : [];
        for (const m of rawMessages) {
          if (m && m.id !== undefined) msgById.set(String(m.id), m);
        }

        // Execute batch-level and per-message actions sequentially in identical
        // order to `queue_js.mbt` (`ackAll`, `retryAll`, `acks`, `retries`).
        if (parsed.ackAll && typeof batch.ackAll === "function") {
          batch.ackAll();
        }
        if (parsed.retryAll && typeof batch.retryAll === "function") {
          batch.retryAll();
        }
        if (Array.isArray(parsed.acks)) {
          for (const id of parsed.acks) {
            const message = msgById.get(String(id));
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
            const message = msgById.get(String(id));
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
      } finally {
        endHandleScope(scope);
      }
    },

    async tail(events, env, ctx) {
      const scope = beginHandleScope();
      try {
        const meta = JSON.stringify({
          events: Array.isArray(events) ? events : [],
        });
        await engine.dispatch(
          9,
          meta,
          new Uint8Array(0),
          makeContext(engine, env, ctx, { handleScope: scope }),
        );
      } finally {
        endHandleScope(scope);
      }
    },

    async email(message, env, ctx) {
      const scope = beginHandleScope();
      try {
        const rawBytes =
          message && message.raw
            ? new Uint8Array(await new Response(message.raw).arrayBuffer())
            : new Uint8Array(0);
        const meta = JSON.stringify({
          from: message && message.from ? String(message.from) : "",
          to: message && message.to ? String(message.to) : "",
          headers: headersToArray(message && message.headers),
          rawSize: message && typeof message.rawSize === "number" ? message.rawSize : rawBytes.byteLength,
        });
        const result = await engine.dispatch(
          10,
          meta,
          rawBytes,
          makeContext(engine, env, ctx, { handleScope: scope }),
        );
        const parsed = parseResultMeta(result);
        if (parsed && parsed.reject && typeof message.setReject === "function") {
          message.setReject(String(parsed.reject));
        }
        if (parsed && parsed.forward && typeof message.forward === "function") {
          await message.forward(String(parsed.forward));
        }
      } finally {
        endHandleScope(scope);
      }
    },
  };
}

export function createWorkerEntrypointClass(
  className,
  getEngine,
  { baseClass, rpcMethods = [], hasFetch = false } = {},
) {
  const Base =
    typeof baseClass === "function"
      ? baseClass
      : class {
          constructor(ctx, env) {
            this.ctx = ctx;
            this.env = env;
          }
        };

  class MoonFlareWorkerEntrypoint extends Base {
    constructor(ctx, env) {
      super(ctx, env);
      this.ctx = ctx;
      this.env = env;
    }
  }

  if (hasFetch) {
    MoonFlareWorkerEntrypoint.prototype.fetch = async function (request) {
      const engine = getEngine();
      const scope = beginHandleScope();
      try {
        const body = await requestBodyBytes(request);
        const props =
          this.ctx && this.ctx.props !== undefined ? this.ctx.props : undefined;
        const meta = JSON.stringify({
          className,
          method: request.method,
          url: request.url,
          headers: headersToArray(request.headers),
          cf: request.cf || {},
          ...(props !== undefined ? { props } : {}),
        });
        const result = await engine.dispatch(
          12,
          meta,
          body,
          makeContext(engine, this.env, this.ctx, { handleScope: scope }),
        );
        return makeResponse(result, scope);
      } finally {
        endHandleScope(scope);
      }
    };
  }

  for (const methodName of rpcMethods) {
    MoonFlareWorkerEntrypoint.prototype[methodName] = async function (...args) {
      const engine = getEngine();
      const scope = beginHandleScope();
      try {
        const props =
          this.ctx && this.ctx.props !== undefined ? this.ctx.props : undefined;
        const meta = stringifyStrictJson({
          className,
          method: methodName,
          args,
          ...(props !== undefined ? { props } : {}),
        });
        const result = await engine.dispatch(
          11,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.ctx, { handleScope: scope }),
        );
        const parsed = parseResultMeta(result);
        return parsed && Object.prototype.hasOwnProperty.call(parsed, "result")
          ? parsed.result
          : null;
      } finally {
        endHandleScope(scope);
      }
    };
  }

  return MoonFlareWorkerEntrypoint;
}

export function createWorkflowEntrypointClass(
  className,
  getEngine,
  { baseClass, NonRetryableError } = {},
) {
  if (typeof getEngine !== "function") {
    throw new Error(
      "[moonflare] createWorkflowEntrypointClass requires a getEngine() function",
    );
  }
  const Base = resolveEntrypointBaseClass(baseClass);

  class MoonFlareWorkflowEntrypoint extends Base {
    constructor(ctx, env) {
      super(ctx, env);
      this.ctx = ctx;
      this.env = env;
    }

    async run(event, step) {
      const engine = getEngine();
      const scope = beginHandleScope();
      try {
        const ev = event || {};
        const payload = ev.payload === undefined ? null : ev.payload;
        const timestamp =
          ev.timestamp instanceof Date
            ? ev.timestamp.toISOString()
            : ev.timestamp !== undefined && ev.timestamp !== null
              ? String(ev.timestamp)
              : "";
        const instanceId =
          ev.instanceId !== undefined && ev.instanceId !== null
            ? String(ev.instanceId)
            : "";
        const workflowName =
          ev.workflowName !== undefined && ev.workflowName !== null
            ? String(ev.workflowName)
            : "";
        const meta = stringifyStrictJson({
          className,
          event: { payload, timestamp, instanceId, workflowName },
        });
        const result = await engine.dispatch(
          KIND_WORKFLOW_RUN,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.ctx, {
            handleScope: scope,
            workflowStep: step,
            NonRetryableError,
          }),
        );
        const parsed = parseResultMeta(result);
        if (parsed && typeof parsed.nonRetryableError === "string") {
          throw makeNonRetryableError(parsed.nonRetryableError, {
            NonRetryableError,
          });
        }
        return parsed && Object.prototype.hasOwnProperty.call(parsed, "result")
          ? parsed.result
          : null;
      } finally {
        endHandleScope(scope);
      }
    }
  }

  return MoonFlareWorkflowEntrypoint;
}

export function createPipelineTransformationEntrypointClass(
  className,
  getEngine,
  { baseClass } = {},
) {
  if (typeof getEngine !== "function") {
    throw new Error(
      "[moonflare] createPipelineTransformationEntrypointClass requires a getEngine() function",
    );
  }
  const Base = resolveEntrypointBaseClass(baseClass);

  class MoonFlarePipelineTransformationEntrypoint extends Base {
    constructor(ctx, env) {
      super(ctx, env);
      this.ctx = ctx;
      this.env = env;
    }

    async run(records, metadata) {
      const engine = getEngine();
      const scope = beginHandleScope();
      try {
        const md = metadata || {};
        const meta = stringifyStrictJson({
          className,
          records: Array.isArray(records) ? records : [],
          metadata: {
            pipelineId:
              md.pipelineId !== undefined && md.pipelineId !== null
                ? String(md.pipelineId)
                : "",
            pipelineName:
              md.pipelineName !== undefined && md.pipelineName !== null
                ? String(md.pipelineName)
                : "",
          },
        });
        const result = await engine.dispatch(
          KIND_PIPELINE_TRANSFORM,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.ctx, { handleScope: scope }),
        );
        const parsed = parseResultMeta(result);
        return parsed && Array.isArray(parsed.records) ? parsed.records : [];
      } finally {
        endHandleScope(scope);
      }
    }
  }

  return MoonFlarePipelineTransformationEntrypoint;
}

function durableObjectBase() {
  if (typeof globalThis !== "undefined" && typeof globalThis.DurableObject === "function") {
    return globalThis.DurableObject;
  }
  return Object;
}

let nextDoIncarnation = 1;

export function createDurableObjectClass(
  className,
  getEngine,
  {
    baseClass,
    rpcMethods = [],
    hasWebSocket = false,
    retryable = null,
    retryableMethods = [],
  } = {},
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
      const inc = nextDoIncarnation;
      nextDoIncarnation = inc >= 0x7ffffff0 ? 1 : inc + 1;
      this.__moonflareIncarnation = inc;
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
      const scope = beginHandleScope();
      try {
        const body = await requestBodyBytes(request);
        const meta = JSON.stringify({
          className,
          doId,
          doName,
          incarnation: this.__moonflareIncarnation,
          method: request.method,
          url: request.url,
          headers: headersToArray(request.headers),
        });
        const result = await engine.dispatch(
          3,
          meta,
          body,
          makeContext(engine, this.env, this.state, {
            doState: this.state,
            handleScope: scope,
          }),
        );
        return makeResponse(result, scope);
      } finally {
        endHandleScope(scope);
      }
    }

    async alarm() {
      const engine = getEngine();
      const doId = this.__moonflareDoId;
      const doName = this.__moonflareDoName;
      const scope = beginHandleScope();
      try {
        const meta = JSON.stringify({
          className,
          doId,
          doName,
          incarnation: this.__moonflareIncarnation,
        });
        const result = await engine.dispatch(
          4,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.state, {
            doState: this.state,
            handleScope: scope,
          }),
        );
        const parsed = parseResultMeta(result);
        if (parsed && parsed.ok === false) {
          throw new Error("[moonflare] Durable Object alarm handler reported failure");
        }
      } finally {
        endHandleScope(scope);
      }
    }
  }

  for (const methodName of rpcMethods) {
    MoonFlareDurableObject.prototype[methodName] = async function (...args) {
      const engine = getEngine();
      const doId = this.__moonflareDoId;
      const doName = this.__moonflareDoName;
      const scope = beginHandleScope();
      try {
        const meta = stringifyStrictJson({
          className,
          doId,
          doName,
          incarnation: this.__moonflareIncarnation,
          method: methodName,
          args,
        });
        const result = await engine.dispatch(
          5,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.state, {
            doState: this.state,
            handleScope: scope,
          }),
        );
        const parsed = parseResultMeta(result);
        return parsed && Object.prototype.hasOwnProperty.call(parsed, "result")
          ? parsed.result
          : null;
      } finally {
        endHandleScope(scope);
      }
    };
  }

  if (hasWebSocket) {
    MoonFlareDurableObject.prototype.webSocketMessage = async function (
      ws,
      message,
    ) {
      const engine = getEngine();
      const wsHandle = getOrAllocHandle(ws, {
        kind: "websocket",
        persistent: true,
      });
      retainObjectHandle(ws);
      const scope = beginHandleScope();
      try {
        const isBinary = typeof message !== "string";
        const body = isBinary
          ? message instanceof ArrayBuffer
            ? new Uint8Array(message)
            : new Uint8Array(message.buffer, message.byteOffset, message.byteLength)
          : new TextEncoder().encode(message);
        const meta = JSON.stringify({
          className,
          doId: this.__moonflareDoId,
          doName: this.__moonflareDoName,
          incarnation: this.__moonflareIncarnation,
          wsHandle,
          isBinary,
        });
        await engine.dispatch(
          6,
          meta,
          body,
          makeContext(engine, this.env, this.state, {
            doState: this.state,
            handleScope: scope,
          }),
        );
      } finally {
        endHandleScope(scope);
        releaseObjectHandle(ws);
      }
    };

    MoonFlareDurableObject.prototype.webSocketClose = async function (
      ws,
      code,
      reason,
      wasClean,
    ) {
      const engine = getEngine();
      const wsHandle = getOrAllocHandle(ws, {
        kind: "websocket",
        persistent: true,
      });
      retainObjectHandle(ws);
      const scope = beginHandleScope();
      try {
        const meta = JSON.stringify({
          className,
          doId: this.__moonflareDoId,
          doName: this.__moonflareDoName,
          incarnation: this.__moonflareIncarnation,
          wsHandle,
          code: code | 0,
          reason: String(reason ?? ""),
          wasClean: Boolean(wasClean),
        });
        await engine.dispatch(
          7,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.state, {
            doState: this.state,
            handleScope: scope,
          }),
        );
      } finally {
        endHandleScope(scope);
        releaseObjectHandle(ws);
        releaseHandleForObject(ws);
      }
    };

    MoonFlareDurableObject.prototype.webSocketError = async function (
      ws,
      error,
    ) {
      const engine = getEngine();
      const wsHandle = getOrAllocHandle(ws, {
        kind: "websocket",
        persistent: true,
      });
      retainObjectHandle(ws);
      const scope = beginHandleScope();
      try {
        const meta = JSON.stringify({
          className,
          doId: this.__moonflareDoId,
          doName: this.__moonflareDoName,
          incarnation: this.__moonflareIncarnation,
          wsHandle,
          error: error && error.message ? String(error.message) : String(error ?? ""),
        });
        await engine.dispatch(
          8,
          meta,
          new Uint8Array(0),
          makeContext(engine, this.env, this.state, {
            doState: this.state,
            handleScope: scope,
          }),
        );
      } finally {
        endHandleScope(scope);
        releaseObjectHandle(ws);
        releaseHandleForObject(ws);
      }
    };
  }

  applyRetryableMethods(
    MoonFlareDurableObject,
    className,
    retryable,
    retryableMethods,
  );

  return MoonFlareDurableObject;
}
