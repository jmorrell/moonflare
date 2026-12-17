import { headersToArray, ok, toHeaders } from "./common.mjs";

export async function dispatchFetchOp(op, meta, body) {
  if (op !== "fetch") return undefined;
  if (!meta.url) {
    throw new Error('[moonflare] Host op "fetch" requires metadata.url');
  }
  const method = String(meta.method || "GET").toUpperCase();
  const init = { method, headers: toHeaders(meta.headers) };
  if (method !== "GET" && method !== "HEAD") init.body = body;
  if (meta.cf !== undefined && meta.cf !== null) init.cf = meta.cf;
  const response = await globalThis.fetch(String(meta.url), init);
  const resBody = new Uint8Array(await response.arrayBuffer());
  return ok(
    { status: response.status, headers: headersToArray(response.headers) },
    resBody,
  );
}
