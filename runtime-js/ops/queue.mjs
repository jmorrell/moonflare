import { getBinding, ok } from "./common.mjs";

export async function dispatchQueueOp(op, meta, _body, context) {
  switch (op) {
    case "queue.send": {
      const queue = getBinding(context, meta.binding, op);
      if (!queue || typeof queue.send !== "function") {
        throw new Error("[moonflare] Queue binding does not implement send()");
      }
      const options = {};
      if (meta.contentType !== undefined && meta.contentType !== null) {
        options.contentType = meta.contentType;
      }
      if (meta.delaySeconds !== undefined && meta.delaySeconds !== null) {
        options.delaySeconds = meta.delaySeconds;
      }
      if (Object.keys(options).length > 0) {
        await queue.send(meta.body, options);
      } else {
        await queue.send(meta.body);
      }
      return ok({ ok: true });
    }
    case "queue.send_batch": {
      const queue = getBinding(context, meta.binding, op);
      if (!queue || typeof queue.sendBatch !== "function") {
        throw new Error("[moonflare] Queue binding does not implement sendBatch()");
      }
      const messages = (Array.isArray(meta.messages) ? meta.messages : []).map((m) => {
        const msg = { body: m && m.body };
        if (m && m.contentType !== undefined && m.contentType !== null) {
          msg.contentType = m.contentType;
        }
        if (m && m.delaySeconds !== undefined && m.delaySeconds !== null) {
          msg.delaySeconds = m.delaySeconds;
        }
        return msg;
      });
      await queue.sendBatch(messages);
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
