import { ok } from "./common.mjs";
import {
  allocHandle,
  getHandle,
  getHandleEntry,
  persistHandle,
  releaseHandle,
  releaseObjectHandle,
} from "./handles.mjs";

function requireHandle(meta, op) {
  const ws = getHandle(meta.handle, "websocket");
  if (!ws) {
    throw new Error(
      `[moonflare] Unknown WebSocket handle "${meta.handle}" in host op "${op}"`,
    );
  }
  return ws;
}

export async function dispatchWebSocketOp(op, meta, body, context) {
  switch (op) {
    case "ws.pair": {
      const pair = new WebSocketPair();
      return ok({
        clientHandle: allocHandle(pair[0], {
          kind: "websocket",
          scope: context?.handleScope,
        }),
        serverHandle: allocHandle(pair[1], {
          kind: "websocket",
          scope: context?.handleScope,
        }),
      });
    }
    case "ws.accept": {
      const ws = requireHandle(meta, op);
      ws.accept();
      persistHandle(meta.handle);
      // Non-hibernating accepted sockets are not tracked by Durable Object
      // hibernation, so release their persistent handle when the socket
      // closes or errors instead of leaking it forever.
      if (typeof ws.addEventListener === "function") {
        let released = false;
        const releaseOnce = () => {
          if (released) return;
          released = true;
          releaseHandle(meta.handle);
        };
        ws.addEventListener("close", releaseOnce);
        ws.addEventListener("error", releaseOnce);
      }
      return ok({ ok: true });
    }
    case "ws.send_text": {
      const ws = requireHandle(meta, op);
      ws.send(String(meta.text ?? ""));
      return ok({ ok: true });
    }
    case "ws.send_bytes": {
      const ws = requireHandle(meta, op);
      ws.send(body);
      return ok({ ok: true });
    }
    case "ws.close": {
      const ws = requireHandle(meta, op);
      let shouldRelease = true;
      try {
        ws.close(meta.code ?? 1000, meta.reason ?? "");
      } catch (err) {
        // ws.close() throws (e.g. RangeError for an invalid close code) while
        // leaving the socket open. Only release the handle if the socket
        // actually entered CLOSING/CLOSED.
        shouldRelease = ws.readyState !== undefined && ws.readyState >= 2;
        if (!shouldRelease) {
          throw err;
        }
      }
      if (shouldRelease) {
        // Respect transient reference counting (e.g. concurrent webSocketMessage)
        // by decrementing the object's refcount on persistent handles instead of
        // forcibly deleting them while an in-flight handler still holds a ref.
        const entry = getHandleEntry(meta.handle);
        if (entry && entry.persistent) {
          releaseObjectHandle(ws);
        } else {
          releaseHandle(meta.handle, "websocket");
        }
      }
      return ok({ ok: true });
    }
    case "ws.serialize_attachment": {
      const ws = requireHandle(meta, op);
      ws.serializeAttachment(meta.value);
      return ok({ ok: true });
    }
    case "ws.deserialize_attachment": {
      const ws = requireHandle(meta, op);
      const value = ws.deserializeAttachment();
      return ok({
        found: value !== undefined && value !== null,
        value: value ?? null,
      });
    }
    default:
      return undefined;
  }
}
