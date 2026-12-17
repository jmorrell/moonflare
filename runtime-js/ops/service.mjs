import { getBinding, headersToArray, ok, toHeaders } from "./common.mjs";

function getServiceTarget(context, meta, op) {
  if (
    meta.exportName !== undefined &&
    meta.exportName !== null &&
    meta.exportName !== ""
  ) {
    const exportsObj =
      (context && context.ctx && context.ctx.exports) ||
      (globalThis.__mf_cf_workers && globalThis.__mf_cf_workers.exports);
    const target = exportsObj ? exportsObj[String(meta.exportName)] : undefined;
    if (target === undefined || target === null) {
      throw new Error(
        `[moonflare] Missing Cloudflare export "${String(meta.exportName)}" for host op "${op}"`,
      );
    }
    if (meta.props !== undefined) {
      if (typeof target !== "function") {
        throw new Error(
          `[moonflare] Cloudflare export "${String(meta.exportName)}" is not callable for props`,
        );
      }
      return target({ props: meta.props });
    }
    return target;
  }
  return getBinding(context, meta.binding, op);
}

export async function dispatchServiceOp(op, meta, body, context) {
  switch (op) {
    case "env.json": {
      const env = (context && context.env) || {};
      const value = env[meta.name];
      if (value === undefined || value === null) return ok({ value: null });
      return ok({ value });
    }
    case "service.fetch": {
      const svc = getServiceTarget(context, meta, op);
      if (!svc || typeof svc.fetch !== "function") {
        throw new Error("[moonflare] Service binding does not implement fetch()");
      }
      const method = String(meta.method || "GET").toUpperCase();
      const init = { method, headers: toHeaders(meta.headers) };
      if (method !== "GET" && method !== "HEAD") init.body = body;
      const response = await svc.fetch(String(meta.url || ""), init);
      const resBody = new Uint8Array(await response.arrayBuffer());
      return ok(
        { status: response.status, headers: headersToArray(response.headers) },
        resBody,
      );
    }
    case "service.rpc": {
      const svc = getServiceTarget(context, meta, op);
      const methodName = String(meta.method || "");
      const args = Array.isArray(meta.args) ? meta.args : [];
      // IMPORTANT: invoke directly through the binding property. Workerd RPC
      // stubs are Proxies, so extracting the function and calling `.apply`
      // breaks `this`/proxy semantics, and `typeof` always reports "function".
      const result = await svc[methodName](...args);
      try {
        return ok({ result: result === undefined ? null : result });
      } finally {
        if (result != null && typeof result[Symbol.dispose] === "function") {
          try {
            result[Symbol.dispose]();
          } catch {
            // ignore dispose errors
          }
        }
      }
    }
    default:
      return undefined;
  }
}
