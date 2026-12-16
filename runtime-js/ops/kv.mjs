import { getBinding, ok } from "./common.mjs";

export async function dispatchKvOp(op, meta, body, context) {
  switch (op) {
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
    default:
      return undefined;
  }
}
