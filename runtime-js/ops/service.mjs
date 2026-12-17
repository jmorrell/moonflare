import { getBinding, headersToArray, ok, toHeaders } from "./common.mjs";

export async function dispatchServiceOp(op, meta, body, context) {
  switch (op) {
    case "service.fetch": {
      const svc = getBinding(context, meta.binding, op);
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
      const svc = getBinding(context, meta.binding, op);
      const methodName = String(meta.method || "");
      if (typeof svc[methodName] !== "function") {
        throw new Error(
          `[moonflare] Service binding has no RPC method "${methodName}"`,
        );
      }
      const args = Array.isArray(meta.args) ? meta.args : [];
      // IMPORTANT: invoke directly through the binding property. Workerd RPC
      // stubs are Proxies, so extracting the function and calling `.apply`
      // breaks `this`/proxy semantics.
      const result = await svc[methodName](...args);
      return ok({ result: result === undefined ? null : result });
    }
    default:
      return undefined;
  }
}
