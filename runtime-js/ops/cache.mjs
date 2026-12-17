import { headersToArray, ok, toHeaders } from "./common.mjs";

async function getCache(name) {
  const cachesApi = globalThis.caches;
  if (!cachesApi) {
    throw new Error("[moonflare] Global caches API is not available");
  }
  if (name !== undefined && name !== null && String(name).length > 0) {
    return await cachesApi.open(String(name));
  }
  return cachesApi.default;
}

export async function dispatchCacheOp(op, meta, body) {
  switch (op) {
    case "cache.open": {
      const name = meta.name === undefined || meta.name === null ? null : String(meta.name);
      await getCache(name);
      return ok({ name });
    }
    case "cache.match": {
      const cache = await getCache(meta.name);
      const response = await cache.match(String(meta.url));
      if (response === null || response === undefined) {
        return ok({ found: false });
      }
      const resBody = new Uint8Array(await response.arrayBuffer());
      return ok(
        {
          found: true,
          status: response.status,
          headers: headersToArray(response.headers),
        },
        resBody,
      );
    }
    case "cache.put": {
      const cache = await getCache(meta.name);
      const status = meta.status === undefined || meta.status === null ? 200 : Number(meta.status) | 0;
      const headers = toHeaders(meta.headers);
      const payload =
        status === 204 || status === 205 || status === 304 ? null : body;
      await cache.put(String(meta.url), new Response(payload, { status, headers }));
      return ok({ ok: true });
    }
    case "cache.delete": {
      const cache = await getCache(meta.name);
      const deleted = await cache.delete(String(meta.url));
      return ok({ deleted: Boolean(deleted) });
    }
    default:
      return undefined;
  }
}
