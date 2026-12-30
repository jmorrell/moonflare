import { getBinding, headersToArray, ok, toHeaders } from "./common.mjs";
import {
  allocHandle,
  getHandle,
  getOrAllocHandle,
  persistHandle,
  takeHandle,
} from "./handles.mjs";
import { cancelAndUnlockStream } from "./stream.mjs";

function createDeferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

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

function getDoNamespace(context, meta, op) {
  if (
    meta.exportName !== undefined &&
    meta.exportName !== null &&
    meta.exportName !== ""
  ) {
    const exportsObj =
      (context && context.ctx && context.ctx.exports) ||
      (globalThis.__mf_cf_workers && globalThis.__mf_cf_workers.exports);
    const ns = exportsObj ? exportsObj[String(meta.exportName)] : undefined;
    if (ns === undefined || ns === null) {
      throw new Error(
        `[moonflare] Missing Cloudflare Durable Object export "${String(meta.exportName)}" for host op "${op}"`,
      );
    }
    return ns;
  }
  return getBinding(context, meta.binding, op);
}

function getStub(ns, id, meta) {
  if (
    meta.locationHint !== undefined &&
    meta.locationHint !== null &&
    meta.locationHint !== ""
  ) {
    return ns.get(id, { locationHint: String(meta.locationHint) });
  }
  return ns.get(id);
}

const TX_ROLLBACK_SENTINEL = "__mf_tx_sync_rollback__";

function bytesToBase64(bytes) {
  if (bytes.length === 0) return "";
  let binary = "";
  const chunkSize = 0x8000;
  for (let i = 0; i < bytes.length; i += chunkSize) {
    const slice = bytes.subarray(i, Math.min(i + chunkSize, bytes.length));
    binary += String.fromCharCode.apply(null, slice);
  }
  return btoa(binary);
}

function base64ToBytes(b64) {
  if (!b64) return new Uint8Array(0);
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

function decodeSqlParam(param) {
  if (param === null || param === undefined) return null;
  if (typeof param === "object" && !Array.isArray(param) && typeof param.$t === "string") {
    switch (param.$t) {
      case "i":
        // Cloudflare workerd storage.sql.exec rejects BigInt bind params
        // ("Cannot convert a BigInt value to a number"), so decode as Number.
        return Number(param.v);
      case "r":
        return typeof param.v === "number" ? param.v : Number(param.v);
      case "s":
        return String(param.v ?? "");
      case "b":
        return base64ToBytes(String(param.v ?? ""));
      case "n":
        return null;
      default:
        return param.v ?? null;
    }
  }
  return param;
}

function encodeSqlCell(v) {
  if (v === null || v === undefined) return null;
  const t = typeof v;
  if (t === "string") return { $t: "s", v };
  if (t === "bigint") return { $t: "i", v: v.toString() };
  if (t === "number") {
    if (Number.isSafeInteger(v)) return { $t: "i", v: String(v) };
    if (Number.isFinite(v)) return { $t: "r", v };
    return { $t: "r", v: String(v) };
  }
  if (t === "boolean") return { $t: "i", v: v ? "1" : "0" };
  if (v instanceof ArrayBuffer) {
    return { $t: "b", v: bytesToBase64(new Uint8Array(v)) };
  }
  if (ArrayBuffer.isView(v)) {
    return {
      $t: "b",
      v: bytesToBase64(new Uint8Array(v.buffer, v.byteOffset, v.byteLength)),
    };
  }
  return { $t: "s", v: typeof v === "object" ? JSON.stringify(v) : String(v) };
}

export function dispatchDoSyncOp(op, meta, _body, context) {
  switch (op) {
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
    case "do.storage.sql.exec_raw": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.sql || typeof state.storage.sql.exec !== "function") {
        throw new Error(
          "[moonflare] Durable Object SQLite storage is not enabled for this class (configure storage: \"sqlite\")",
        );
      }
      const query = String(meta.query || "");
      const params = Array.isArray(meta.params) ? meta.params.map(decodeSqlParam) : [];
      const cur = state.storage.sql.exec(query, ...params);
      const rows = Array.from(cur.raw(), (row) =>
        Array.isArray(row) ? row.map(encodeSqlCell) : Array.from(row, encodeSqlCell),
      );
      return ok({
        rows,
        columnNames: Array.isArray(cur.columnNames) ? cur.columnNames : [],
        rowsRead: Number(cur.rowsRead || 0),
        rowsWritten: Number(cur.rowsWritten || 0),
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
    case "do.storage.kv.get": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.kv || typeof state.storage.kv.get !== "function") {
        throw new Error(
          "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object",
        );
      }
      const value = state.storage.kv.get(String(meta.key));
      if (value === undefined) return ok({ found: false });
      return ok({ found: true, value });
    }
    case "do.storage.kv.put": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.kv || typeof state.storage.kv.put !== "function") {
        throw new Error(
          "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object",
        );
      }
      state.storage.kv.put(String(meta.key), meta.value);
      return ok({ ok: true });
    }
    case "do.storage.kv.delete": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.kv || typeof state.storage.kv.delete !== "function") {
        throw new Error(
          "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object",
        );
      }
      const deleted = state.storage.kv.delete(String(meta.key));
      return ok({ deleted: Boolean(deleted) });
    }
    case "do.storage.kv.list": {
      const state = getDoState(context, meta, op);
      if (!state.storage || !state.storage.kv || typeof state.storage.kv.list !== "function") {
        throw new Error(
          "[moonflare] Durable Object synchronous KV (storage.kv) requires a SQLite-backed Durable Object",
        );
      }
      const options = {};
      if (meta.prefix !== undefined && meta.prefix !== null) options.prefix = meta.prefix;
      if (meta.limit !== undefined && meta.limit !== null) options.limit = meta.limit;
      const res = state.storage.kv.list(options);
      let entries;
      if (res && typeof res[Symbol.iterator] === "function") {
        entries = Array.from(res);
      } else if (res && typeof res.entries === "function") {
        entries = Array.from(res.entries());
      } else if (res && typeof res === "object") {
        entries = Object.entries(res);
      } else {
        entries = [];
      }
      return ok({ entries });
    }
    case "do.storage.transaction_sync": {
      const state = getDoState(context, meta, op);
      if (!state.storage || typeof state.storage.transactionSync !== "function") {
        throw new Error(
          "[moonflare] Durable Object storage.transactionSync requires a SQLite-backed Durable Object",
        );
      }
      if (!context || typeof context.runSyncCallback !== "function") {
        throw new Error(
          "[moonflare] Host context does not provide runSyncCallback for do.storage.transaction_sync",
        );
      }
      const cbId = Number(meta.cbId) | 0;
      let rolledBack = false;
      try {
        state.storage.transactionSync(() => {
          const rc = context.runSyncCallback(cbId);
          if (rc === 0) {
            rolledBack = true;
            throw new Error(TX_ROLLBACK_SENTINEL);
          }
        });
      } catch (err) {
        if (rolledBack && err && err.message === TX_ROLLBACK_SENTINEL) {
          return ok({ committed: false });
        }
        throw err;
      }
      return ok({ committed: true });
    }
    default:
      return undefined;
  }
}

export async function dispatchDoOp(op, meta, body, context) {
  switch (op) {
    case "do.fetch": {
      const ns = getDoNamespace(context, meta, op);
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
      const stub = getStub(ns, id, meta);
      const method = String(meta.method || "GET").toUpperCase();
      const url = meta.url !== undefined && meta.url !== null ? String(meta.url) : "https://do/";
      const init = { method, headers: toHeaders(meta.headers) };
      if (method !== "GET" && method !== "HEAD") init.body = body;
      const response = await stub.fetch(new Request(url, init));
      if (response.webSocket) {
        const wsHandle = allocHandle(response.webSocket, {
          kind: "websocket",
          scope: context?.handleScope,
        });
        return ok({
          status: response.status,
          headers: headersToArray(response.headers),
          webSocketHandle: wsHandle,
        });
      }
      const status = response.status;
      const headers = headersToArray(response.headers);
      const wantStream = meta.streamResponse === true;
      if (wantStream && response.body) {
        const streamHandle = allocHandle(response.body, {
          kind: "stream-readable",
          scope: context?.handleScope,
          onRelease: cancelAndUnlockStream,
        });
        return ok({ status, headers, streamHandle });
      }
      const resBody = new Uint8Array(await response.arrayBuffer());
      return ok({ status, headers }, resBody);
    }
    case "do.rpc": {
      const ns = getDoNamespace(context, meta, op);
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
      const stub = getStub(ns, id, meta);
      const methodName = String(meta.method || "");
      const args = Array.isArray(meta.args) ? meta.args : [];
      const result = await stub[methodName](...args);
      try {
        return ok({ result: result === undefined ? null : result });
      } finally {
        if (result != null && typeof result[Symbol.dispose] === "function") {
          try {
            result[Symbol.dispose]();
          } catch {
            // ignore dispose errors
          }
        }
      }
    }
    case "do.new_unique_id": {
      const ns = getDoNamespace(context, meta, op);
      if (typeof ns.newUniqueId !== "function") {
        throw new Error(
          "[moonflare] Durable Object namespace does not implement newUniqueId()",
        );
      }
      const id =
        meta.jurisdiction !== undefined && meta.jurisdiction !== null
          ? ns.newUniqueId({ jurisdiction: String(meta.jurisdiction) })
          : ns.newUniqueId();
      return ok({ id: String(id) });
    }
    case "do.accept_websocket": {
      const state = getDoState(context, meta, op);
      const ws = getHandle(meta.handle, "websocket");
      if (!ws) {
        throw new Error(
          `[moonflare] Unknown WebSocket handle "${meta.handle}" in host op "${op}"`,
        );
      }
      if (typeof state.acceptWebSocket !== "function") {
        throw new Error(
          "[moonflare] Durable Object state does not implement acceptWebSocket()",
        );
      }
      const tags = Array.isArray(meta.tags) ? meta.tags.map(String) : [];
      state.acceptWebSocket(ws, tags);
      persistHandle(meta.handle);
      return ok({ ok: true });
    }
    case "do.get_websockets": {
      const state = getDoState(context, meta, op);
      if (typeof state.getWebSockets !== "function") {
        throw new Error(
          "[moonflare] Durable Object state does not implement getWebSockets()",
        );
      }
      const hasTag = meta.tag !== undefined && meta.tag !== null;
      const list = hasTag
        ? state.getWebSockets(String(meta.tag))
        : state.getWebSockets();
      const handles = Array.from(list || []).map((ws) =>
        getOrAllocHandle(ws, { kind: "websocket", persistent: true }),
      );
      return ok({ handles });
    }
    case "do.get_tags": {
      const state = getDoState(context, meta, op);
      const ws = getHandle(meta.handle, "websocket");
      if (!ws) {
        throw new Error(
          `[moonflare] Unknown WebSocket handle "${meta.handle}" in host op "${op}"`,
        );
      }
      if (typeof state.getTags !== "function") {
        throw new Error(
          "[moonflare] Durable Object state does not implement getTags()",
        );
      }
      const tags = Array.from(state.getTags(ws) || []).map(String);
      return ok({ tags });
    }
    case "do.set_websocket_auto_response": {
      const state = getDoState(context, meta, op);
      if (typeof state.setWebSocketAutoResponse !== "function") {
        throw new Error(
          "[moonflare] Durable Object state does not implement setWebSocketAutoResponse()",
        );
      }
      const PairCtor =
        typeof WebSocketRequestResponsePair === "function"
          ? WebSocketRequestResponsePair
          : globalThis && globalThis.WebSocketRequestResponsePair;
      const request = String(meta.request ?? "");
      const response = String(meta.response ?? "");
      const pair =
        typeof PairCtor === "function"
          ? new PairCtor(request, response)
          : { request, response };
      state.setWebSocketAutoResponse(pair);
      return ok({ ok: true });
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
    case "do.storage.sql.exec":
    case "do.storage.sql.exec_raw":
    case "do.storage.sql.database_size":
    case "do.storage.kv.get":
    case "do.storage.kv.put":
    case "do.storage.kv.delete":
    case "do.storage.kv.list":
    case "do.storage.transaction_sync": {
      return dispatchDoSyncOp(op, meta, body, context);
    }
    case "do.block_concurrency_while_begin": {
      const state = getDoState(context, meta, op);
      const gate = createDeferred();
      const gateId = allocHandle(gate, {
        kind: "do-gate",
        scope: context?.handleScope,
        onRelease: () => {
          if (typeof gate.resolve === "function") gate.resolve();
        },
      });
      if (state && typeof state.blockConcurrencyWhile === "function") {
        if (context && typeof context.deferResolve === "function") {
          context.deferResolve((resolveBegin) => {
            let entered = false;
            const failBeforeEntry = (err) => {
              if (entered) return;
              entered = true;
              takeHandle(gateId, "do-gate");
              const msg = err && err.message ? String(err.message) : String(err ?? "blockConcurrencyWhile rejected");
              resolveBegin(false, msg, new Uint8Array(0));
            };
            try {
              const blockPromise = state.blockConcurrencyWhile(async () => {
                // Yield one microtask inside Cloudflare's blockConcurrencyWhile
                // IoContext so we never synchronously re-enter Wasm while still
                // inheriting the callback's real input-gate IoContext.
                await Promise.resolve();
                entered = true;
                resolveBegin(true, JSON.stringify({ gateId }), new Uint8Array(0));
                await gate.promise;
              });
              gate.blockPromise = blockPromise;
              blockPromise.catch(failBeforeEntry);
            } catch (err) {
              Promise.reject(err).catch(failBeforeEntry);
            }
          });
          return { __moonflareDeferred: true };
        }
        // Fallback when called directly in unit tests without wasm-engine
        // deferResolve: block until the callback starts so MoonBit's `work()`
        // still runs inside the blockConcurrencyWhile callback.
        const entered = createDeferred();
        let didEnter = false;
        try {
          const blockPromise = state.blockConcurrencyWhile(async () => {
            didEnter = true;
            entered.resolve();
            await gate.promise;
          });
          gate.blockPromise = blockPromise;
          blockPromise.catch((err) => {
            if (!didEnter) {
              takeHandle(gateId, "do-gate");
              entered.reject(err);
            }
          });
        } catch (err) {
          takeHandle(gateId, "do-gate");
          throw err;
        }
        await entered.promise;
        return ok({ gateId });
      }
      gate.resolve();
      gate.blockPromise = Promise.resolve();
      return ok({ gateId });
    }
    case "do.block_concurrency_while_end": {
      const gate = takeHandle(meta.gateId, "do-gate");
      if (gate) {
        if (typeof gate.resolve === "function") gate.resolve();
        if (gate.blockPromise && typeof gate.blockPromise.then === "function") {
          await gate.blockPromise;
        }
      }
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
