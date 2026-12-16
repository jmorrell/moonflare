/**
 * Zero-overhead native JS entrypoint adapter for MoonFlare `--target js`.
 *
 * Bridges Cloudflare Workers events (`fetch`, `scheduled`, `queue`, and
 * Durable Objects) directly to MoonBit's native JS handlers with no JSON
 * envelope, no PendingCall registry, and no host dispatcher shim.
 */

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
      const dur = (performance.now() - start).toFixed(3);
      const headers = new Headers(response.headers);
      headers.set("server-timing", `handler;dur=${dur}`);
      return new Response(
        response.status === 204 || response.status === 304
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
  };
}

export function createNativeDurableObjectClass(
  className,
  getHandlers,
  { baseClass, rpcMethods = [] } = {},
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
      return fn(this.state, request, this.env);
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
      return fn(this.state, methodName, args, this.env);
    };
  }

  return MoonFlareNativeDurableObject;
}
