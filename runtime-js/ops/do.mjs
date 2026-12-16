import { getBinding, headersToArray, ok, toHeaders } from "./common.mjs";

function getDoState(context, meta, op) {
  const doId = meta.doId === undefined || meta.doId === null ? "" : String(meta.doId);
  if (context && context.doState) {
    const boundId = context.doState.id ? String(context.doState.id) : "";
    if (doId && boundId && doId !== boundId) {
      throw new Error(
        `[moonflare] Durable Object isolation violation in "${op}": requested doId "${doId}" does not match bound instance "${boundId}"`,
      );
    }
    return context.doState;
  }
  const doStates = context && context.doStates;
  const state = doStates && typeof doStates.get === "function" ? doStates.get(doId) : undefined;
  if (!state) {
    throw new Error(
      `[moonflare] No Durable Object state registered for doId "${doId}" in host op "${op}"`,
    );
  }
  return state;
}

export async function dispatchDoOp(op, meta, body, context) {
  switch (op) {
    case "do.fetch": {
      const ns = getBinding(context, meta.binding, op);
      let id;
      if (meta.name !== undefined && meta.name !== null) {
        if (typeof ns.idFromName !== "function") {
          throw new Error(
            "[moonflare] Durable Object namespace does not implement idFromName()",
          );
        }
        id = ns.idFromName(String(meta.name));
      } else if (meta.id !== undefined && meta.id !== null) {
        if (typeof ns.idFromString !== "function") {
          throw new Error(
            "[moonflare] Durable Object namespace does not implement idFromString()",
          );
        }
        id = ns.idFromString(String(meta.id));
      } else {
        throw new Error('[moonflare] Host op "do.fetch" requires metadata.name or metadata.id');
      }
      const stub = ns.get(id);
      const method = String(meta.method || "GET").toUpperCase();
      const url = meta.url !== undefined && meta.url !== null ? String(meta.url) : "https://do/";
      const init = { method, headers: toHeaders(meta.headers) };
      if (method !== "GET" && method !== "HEAD") init.body = body;
      const response = await stub.fetch(new Request(url, init));
      const resBody = new Uint8Array(await response.arrayBuffer());
      return ok(
        { status: response.status, headers: headersToArray(response.headers) },
        resBody,
      );
    }
    case "do.rpc": {
      const ns = getBinding(context, meta.binding, op);
      let id;
      if (meta.name !== undefined && meta.name !== null) {
        if (typeof ns.idFromName !== "function") {
          throw new Error(
            "[moonflare] Durable Object namespace does not implement idFromName()",
          );
        }
        id = ns.idFromName(String(meta.name));
      } else if (meta.id !== undefined && meta.id !== null) {
        if (typeof ns.idFromString !== "function") {
          throw new Error(
            "[moonflare] Durable Object namespace does not implement idFromString()",
          );
        }
        id = ns.idFromString(String(meta.id));
      } else {
        throw new Error('[moonflare] Host op "do.rpc" requires metadata.name or metadata.id');
      }
      const stub = ns.get(id);
      const methodName = String(meta.method || "");
      if (typeof stub[methodName] !== "function") {
        throw new Error(
          `[moonflare] Durable Object stub has no RPC method "${methodName}"`,
        );
      }
      const args = Array.isArray(meta.args) ? meta.args : [];
      const result = await stub[methodName](...args);
      return ok({ result: result === undefined ? null : result });
    }
    case "do.storage.get": {
      const state = getDoState(context, meta, op);
      const value = await state.storage.get(String(meta.key));
      if (value === undefined) return ok({ found: false });
      return ok({ found: true, value });
    }
    case "do.storage.put": {
      const state = getDoState(context, meta, op);
      await state.storage.put(String(meta.key), meta.value);
      return ok({ ok: true });
    }
    case "do.storage.delete": {
      const state = getDoState(context, meta, op);
      const deleted = await state.storage.delete(String(meta.key));
      return ok({ deleted: deleted === undefined ? true : Boolean(deleted) });
    }
    case "do.storage.list": {
      const state = getDoState(context, meta, op);
      const options = {};
      if (meta.prefix !== undefined && meta.prefix !== null) options.prefix = meta.prefix;
      if (meta.limit !== undefined && meta.limit !== null) options.limit = meta.limit;
      const res = await state.storage.list(options);
      let entries;
      if (res instanceof Map || (res && typeof res.entries === "function")) {
        entries = Array.from(res.entries());
      } else if (res && typeof res === "object") {
        entries = Object.entries(res);
      } else {
        entries = [];
      }
      return ok({ entries });
    }
    case "do.storage.set_alarm": {
      const state = getDoState(context, meta, op);
      await state.storage.setAlarm(meta.scheduledTime);
      return ok({ ok: true });
    }
    case "do.storage.get_alarm": {
      const state = getDoState(context, meta, op);
      const alarm = await state.storage.getAlarm();
      return ok({ alarm: alarm === undefined ? null : alarm });
    }
    case "do.storage.delete_alarm": {
      const state = getDoState(context, meta, op);
      await state.storage.deleteAlarm();
      return ok({ ok: true });
    }
    case "do.storage.sql.exec": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.sql || typeof state.storage.sql.exec !== "function") {
        throw new Error(
          "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")",
        );
      }
      const query = String(meta.query || "");
      const params = Array.isArray(meta.params) ? meta.params : [];
      const cur = state.storage.sql.exec(query, ...params);
      return ok({
        rows: cur.toArray(),
        columnNames: Array.isArray(cur.columnNames) ? cur.columnNames : [],
        rowsRead: Number(cur.rowsRead || 0) | 0,
        rowsWritten: Number(cur.rowsWritten || 0) | 0,
      });
    }
    case "do.storage.sql.database_size": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.sql) {
        throw new Error(
          "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")",
        );
      }
      return ok({ databaseSize: Number(state.storage.sql.databaseSize || 0) });
    }
    default:
      return undefined;
  }
}
