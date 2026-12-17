import { ok } from "./common.mjs";
import { allocHandle, getHandle } from "./handles.mjs";

function requireHandle(meta, op) {
  const ws = getHandle(meta.handle);
  if (!ws) {
    throw new Error(
      `[moonflare] Unknown WebSocket handle "${meta.handle}" in host op "${op}"`,
    );
  }
  return ws;
}

export async function dispatchWebSocketOp(op, meta, body, _context) {
  switch (op) {
    case "ws.pair": {
      const pair = new WebSocketPair();
      return ok({
        clientHandle: allocHandle(pair[0]),
        serverHandle: allocHandle(pair[1]),
      });
    }
    case "ws.accept": {
      const ws = requireHandle(meta, op);
      ws.accept();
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
      ws.close(meta.code ?? 1000, meta.reason ?? "");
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
