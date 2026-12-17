import { headersToArray, ok, toHeaders } from "./common.mjs";
import { allocHandle } from "./handles.mjs";
import { cancelAndUnlockStream } from "./stream.mjs";

export async function dispatchFetchOp(op, meta, body, context) {
  if (op !== "fetch") return undefined;
  if (!meta.url) {
    throw new Error('[moonflare] Host op "fetch" requires metadata.url');
  }
  const method = String(meta.method || "GET").toUpperCase();
  const init = { method, headers: toHeaders(meta.headers) };
  if (method !== "GET" && method !== "HEAD") init.body = body;
  if (meta.cf !== undefined && meta.cf !== null) init.cf = meta.cf;
  if (meta.timeoutMs !== undefined && meta.timeoutMs !== null) {
    init.signal = AbortSignal.timeout(Number(meta.timeoutMs));
  }
  if (typeof meta.redirect === "string" && meta.redirect.length > 0) {
    init.redirect = meta.redirect;
  }
  const response = await globalThis.fetch(String(meta.url), init);
  const status = response.status;
  const headers = headersToArray(response.headers);
  if (meta.streamResponse === true) {
    const url =
      response.url !== undefined && response.url !== null
        ? String(response.url)
        : "";
    const redirected = Boolean(response.redirected);
    let streamHandle = 0;
    if (response.body) {
      streamHandle = allocHandle(response.body, {
        kind: "stream-readable",
        scope: context?.handleScope,
        onRelease: cancelAndUnlockStream,
      });
    }
    return ok({ status, url, redirected, headers, streamHandle });
  }
  const resBody = new Uint8Array(await response.arrayBuffer());
  return ok({ status, headers }, resBody);
}
