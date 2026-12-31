/**
 * Zero-overhead native JS entrypoint adapter for MoonFlare (`--target js`).
 *
 * Bridges Cloudflare Workers events (`fetch`, `scheduled`, `queue`, `tail`,
 * `email`, Durable Objects, WorkerEntrypoint, WorkflowEntrypoint, and
 * PipelineTransformationEntrypoint) directly to MoonBit's native JS handlers.
 */

function resolveEntrypointBaseClass(baseClass) {
  if (typeof baseClass === "function") return baseClass;
  return class {
    constructor(ctx, env) {
      this.ctx = ctx;
      this.env = env;
    }
  };
}

function applyRetryableMethods(cls, className, retryable, retryableMethods) {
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

export function initNativeJsHandlers(mfInit) {
  let handlers = null;
  function getHandlers() {
    if (!handlers) {
      const sink = Object.create(null);
      const prev = globalThis.__mf_js_sink;
      globalThis.__mf_js_sink = sink;
      try {
        mfInit();
      } finally {
        if (prev === undefined) {
          delete globalThis.__mf_js_sink;
        } else {
          globalThis.__mf_js_sink = prev;
        }
      }
      handlers = sink;
    }
    return handlers;
  }
  getHandlers.__isMfHandlersGetter = true;
  return getHandlers;
}

export function createNativeJsWorker(mfInit, { addServerTiming = false } = {}) {
  const getHandlers =
    mfInit && mfInit.__isMfHandlersGetter
      ? mfInit
      : initNativeJsHandlers(mfInit);

  return {
    async fetch(request, env, ctx) {
      const h = getHandlers();
      if (!h.fetch) {
        return new Response("No fetch handler registered", { status: 500 });
      }
      if (!addServerTiming) {
        return h.fetch(request, env, ctx);
      }
      const start = performance.now();
      const response = await h.fetch(request, env, ctx);
      // Rebuilding a 101 WebSocket response drops its `webSocket` and throws in
      // workerd. Return it untouched so upgrade handshakes survive timing.
      if (!response || response.status === 101 || response.webSocket) {
        return response;
      }
      const dur = (performance.now() - start).toFixed(3);
      const headers = new Headers(response.headers);
      headers.set("server-timing", `handler;dur=${dur}`);
      return new Response(
        response.status === 204 ||
          response.status === 205 ||
          response.status === 304
          ? null
          : response.body,
        { status: response.status, headers },
      );
    },

    async scheduled(controller, env, ctx) {
      const h = getHandlers();
      if (!h.scheduled) {
        throw new Error("No scheduled handler registered");
      }
      await h.scheduled(controller, env, ctx);
    },

    async queue(batch, env, ctx) {
      const h = getHandlers();
      if (!h.queue) {
        throw new Error("No queue handler registered");
      }
      await h.queue(batch, env, ctx);
    },

    async tail(events, env, ctx) {
      const h = getHandlers();
      if (!h.tail) {
        throw new Error("No tail handler registered");
      }
      await h.tail(events, env, ctx);
    },

    async email(message, env, ctx) {
      const h = getHandlers();
      if (!h.email) {
        throw new Error("No email handler registered");
      }
      await h.email(message, env, ctx);
    },
  };
}

export function createNativeWorkerEntrypointClass(
  className,
  getHandlers,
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

  class MoonFlareNativeWorkerEntrypoint extends Base {
    constructor(ctx, env) {
      super(ctx, env);
      this.ctx = ctx;
      this.env = env;
    }
  }

  if (hasFetch) {
    MoonFlareNativeWorkerEntrypoint.prototype.fetch = async function (request) {
      const h = getHandlers();
      const fn = h.serviceFetch && h.serviceFetch[className];
      if (!fn) {
        return new Response(
          `No WorkerEntrypoint fetch handler registered for ${className}`,
          { status: 500 },
        );
      }
      return await fn(request, this.env, this.ctx);
    };
  }

  for (const methodName of rpcMethods) {
    MoonFlareNativeWorkerEntrypoint.prototype[methodName] = async function (
      ...args
    ) {
      const h = getHandlers();
      const fn = h.serviceRpc && h.serviceRpc[className];
      if (!fn) {
        throw new Error(
          `No WorkerEntrypoint RPC handler registered for ${className}.${methodName}`,
        );
      }
      return await fn(methodName, args, this.env, this.ctx);
    };
  }

  return MoonFlareNativeWorkerEntrypoint;
}

export function createNativeWorkflowEntrypointClass(
  className,
  getHandlers,
  { baseClass, NonRetryableError } = {},
) {
  if (
    typeof NonRetryableError === "function" &&
    typeof globalThis !== "undefined" &&
    !globalThis.__mf_NonRetryableError
  ) {
    globalThis.__mf_NonRetryableError = NonRetryableError;
  }
  const Base =
    typeof baseClass === "function"
      ? baseClass
      : class {
          constructor(ctx, env) {
            this.ctx = ctx;
            this.env = env;
          }
        };

  class MoonFlareNativeWorkflowEntrypoint extends Base {
    constructor(ctx, env) {
      super(ctx, env);
      this.ctx = ctx;
      this.env = env;
    }

    async run(event, step) {
      const h = getHandlers();
      const fn = h.workflowRun && h.workflowRun[className];
      if (!fn) {
        throw new Error(
          `No WorkflowEntrypoint run handler registered for ${className}`,
        );
      }
      return await fn(event, step, this.env, this.ctx);
    }
  }

  return MoonFlareNativeWorkflowEntrypoint;
}

export function createNativePipelineTransformationEntrypointClass(
  className,
  getHandlers,
  { baseClass } = {},
) {
  const Base = resolveEntrypointBaseClass(baseClass);

  class MoonFlareNativePipelineTransformationEntrypoint extends Base {
    constructor(ctx, env) {
      super(ctx, env);
      this.ctx = ctx;
      this.env = env;
    }

    async run(records, metadata) {
      const h = getHandlers();
      const fn = h.pipelineTransform && h.pipelineTransform[className];
      if (!fn) {
        throw new Error(
          `No PipelineTransformationEntrypoint run handler registered for ${className}`,
        );
      }
      return await fn(records, metadata, this.env, this.ctx);
    }
  }

  return MoonFlareNativePipelineTransformationEntrypoint;
}

export function createNativeDurableObjectClass(
  className,
  getHandlers,
  {
    baseClass,
    rpcMethods = [],
    hasWebSocket = false,
    retryable = null,
    retryableMethods = [],
  } = {},
) {
  const Base =
    typeof baseClass === "function"
      ? baseClass
      : class {
          constructor(state, env) {
            this.ctx = state;
            this.env = env;
          }
        };

  class MoonFlareNativeDurableObject extends Base {
    constructor(state, env) {
      super(state, env);
      this.state = state;
      this.ctx = state;
      this.env = env;
    }

    async fetch(request) {
      const h = getHandlers();
      const fn = h.doFetch && h.doFetch[className];
      if (!fn) {
        return new Response(
          `No Durable Object fetch handler registered for ${className}`,
          { status: 500 },
        );
      }
      return await fn(this.state, request, this.env);
    }

    async alarm() {
      const h = getHandlers();
      const fn = h.doAlarm && h.doAlarm[className];
      if (!fn) {
        throw new Error(
          `No Durable Object alarm handler registered for ${className}`,
        );
      }
      await fn(this.state, this.env);
    }
  }

  for (const methodName of rpcMethods) {
    MoonFlareNativeDurableObject.prototype[methodName] = async function (
      ...args
    ) {
      const h = getHandlers();
      const fn = h.doRpc && h.doRpc[className];
      if (!fn) {
        throw new Error(
          `No Durable Object RPC handler registered for ${className}.${methodName}`,
        );
      }
      return await fn(this.state, methodName, args, this.env);
    };
  }

  if (hasWebSocket) {
    MoonFlareNativeDurableObject.prototype.webSocketMessage = async function (
      ws,
      message,
    ) {
      const h = getHandlers();
      const fn = h.doWsMessage && h.doWsMessage[className];
      if (fn) await fn(this.state, ws, message, this.env);
    };
    MoonFlareNativeDurableObject.prototype.webSocketClose = async function (
      ws,
      code,
      reason,
      wasClean,
    ) {
      const h = getHandlers();
      const fn = h.doWsClose && h.doWsClose[className];
      if (fn) await fn(this.state, ws, code | 0, String(reason ?? ""), Boolean(wasClean), this.env);
    };
    MoonFlareNativeDurableObject.prototype.webSocketError = async function (
      ws,
      error,
    ) {
      const h = getHandlers();
      const fn = h.doWsError && h.doWsError[className];
      if (fn) {
        const msg = error && error.message ? String(error.message) : String(error ?? "");
        await fn(this.state, ws, msg, this.env);
      }
    };
  }

  applyRetryableMethods(
    MoonFlareNativeDurableObject,
    className,
    retryable,
    retryableMethods,
  );

  return MoonFlareNativeDurableObject;
}
