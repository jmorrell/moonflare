import { emptyBody, normalizeBody, ok } from "./common.mjs";
import { allocHandle, getHandle, releaseHandle } from "./handles.mjs";

function getEntry(handle, op) {
  const entry = getHandle(handle, "tcp-socket");
  if (!entry) {
    throw new Error(`[moonflare] TCP socket handle ${handle} is not open in host op "${op}"`);
  }
  return entry;
}

export async function dispatchSocketsOp(op, meta, body, context) {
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
      // Attach BEFORE awaiting `opened` so an immediate remote close/error is
      // never left as an unhandled promise rejection.
      socket.closed.catch(() => {});
      await socket.opened;
      const handle = allocHandle(
        { socket, writer: null, reader: null },
        {
          kind: "tcp-socket",
          scope: context?.handleScope,
          onRelease: (entry) => {
            try {
              entry.reader?.cancel?.().catch?.(() => {});
            } catch {
              // ignore
            }
            try {
              entry.socket?.close?.().catch?.(() => {});
            } catch {
              // ignore
            }
          },
        },
      );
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
      let res;
      try {
        res = await entry.reader.read();
      } catch (err) {
        try {
          entry.reader.releaseLock();
        } catch {
          // ignore
        }
        entry.reader = null;
        throw err;
      }
      if (res.done || res.value === null || res.value === undefined) {
        // Clean EOF: release the reader lock before returning.
        try {
          entry.reader.releaseLock();
        } catch {
          // ignore release errors
        }
        entry.reader = null;
        return ok({ found: false }, emptyBody());
      }
      return ok({ found: true }, normalizeBody(res.value));
    }
    case "sockets.close": {
      const entry = getHandle(meta.handle, "tcp-socket");
      if (!entry) return ok({ ok: true });
      try {
        // Release the reader lock first (fire-and-forget) but do NOT await
        // reader.cancel(): Cloudflare's socket.close() forcibly closes both
        // stream sides, and awaiting cancel() can stall forever.
        if (entry.reader) {
          try {
            entry.reader.releaseLock();
          } catch {
            // ignore release errors
          }
          entry.reader = null;
        }
        // Propagate genuine socket.close() errors to the caller as HostError.
        await entry.socket.close();
      } finally {
        entry.reader = null;
        entry.writer = null;
        releaseHandle(meta.handle);
      }
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
