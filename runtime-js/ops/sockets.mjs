import { emptyBody, normalizeBody, ok } from "./common.mjs";
import { allocHandle, getHandle, releaseHandle } from "./handles.mjs";

function getEntry(handle, op) {
  const entry = getHandle(handle);
  if (!entry) {
    throw new Error(`[moonflare] TCP socket handle ${handle} is not open in host op "${op}"`);
  }
  return entry;
}

export async function dispatchSocketsOp(op, meta, body) {
  switch (op) {
    case "sockets.connect": {
      const modName = "cloudflare:sockets";
      const mod = await import(/* @vite-ignore */ modName);
      const secureTransport =
        meta.secureTransport === undefined || meta.secureTransport === null
          ? ""
          : String(meta.secureTransport);
      const options = {};
      if (secureTransport !== "") options.secureTransport = secureTransport;
      if (meta.allowHalfOpen !== undefined && meta.allowHalfOpen !== null) {
        options.allowHalfOpen = Boolean(meta.allowHalfOpen);
      }
      const socket = mod.connect(
        { hostname: String(meta.hostname), port: Number(meta.port) | 0 },
        options,
      );
      await socket.opened;
      socket.closed.catch(() => {});
      const handle = allocHandle({ socket, writer: null, reader: null });
      return ok({ handle });
    }
    case "sockets.write": {
      const entry = getEntry(meta.handle, op);
      if (!entry.writer) {
        entry.writer = entry.socket.writable.getWriter();
      }
      await entry.writer.write(normalizeBody(body));
      return ok({ ok: true });
    }
    case "sockets.read": {
      const entry = getEntry(meta.handle, op);
      if (!entry.reader) {
        entry.reader = entry.socket.readable.getReader();
      }
      const res = await entry.reader.read();
      if (res.done || res.value === null || res.value === undefined) {
        // Clean EOF: release the reader lock before returning.
        try {
          entry.reader.releaseLock();
        } catch {
          // ignore release errors
        }
        return ok({ found: false }, emptyBody());
      }
      return ok({ found: true }, normalizeBody(res.value));
    }
    case "sockets.close": {
      const entry = getHandle(meta.handle);
      if (!entry) return ok({ ok: true });
      try {
        if (entry.reader) await entry.reader.cancel().catch(() => {});
      } catch {
        // ignore reader cancel errors
      }
      try {
        await entry.socket.close();
      } catch {
        // ignore socket close errors
      }
      releaseHandle(meta.handle);
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
