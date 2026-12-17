/**
 * Streaming host ops for Wasm / WasmGC workers.
 *
 * Readable streams and writer controllers are stored in the isolate-local
 * handle table (`./handles.mjs`) so MoonBit code can operate on them using
 * stable integer handles.
 */

import { allocHandle, getHandle, releaseHandle } from "./handles.mjs";
import { ok } from "./common.mjs";

const readerCache = new WeakMap();
const EMPTY_BYTES = new Uint8Array(0);

function toBytes(value) {
  if (value === null || value === undefined) return EMPTY_BYTES;
  if (value instanceof Uint8Array) return value;
  if (typeof ArrayBuffer !== "undefined" && value instanceof ArrayBuffer) {
    return new Uint8Array(value);
  }
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(value)) {
    return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  }
  if (typeof value === "string") return new TextEncoder().encode(value);
  if (Array.isArray(value)) return Uint8Array.from(value);
  return EMPTY_BYTES;
}

function concatChunks(chunks) {
  let total = 0;
  for (const chunk of chunks) total += chunk.byteLength;
  if (total === 0) return EMPTY_BYTES;
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

function getOrCreateReader(stream) {
  let reader = readerCache.get(stream);
  if (!reader) {
    reader = stream.getReader();
    readerCache.set(stream, reader);
  }
  return reader;
}

export async function dispatchStreamOp(op, meta, body, _context) {
  switch (op) {
    case "stream.create": {
      let controller;
      const readable = new ReadableStream({
        start(c) {
          controller = c;
        },
      });
      const readableHandle = allocHandle(readable);
      const writerHandle = allocHandle(controller);
      return ok({ readableHandle, writerHandle });
    }
    case "stream.write": {
      const controller = getHandle(meta.handle);
      if (!controller) {
        throw new Error(`[moonflare] stream.write: invalid handle ${meta.handle}`);
      }
      controller.enqueue(toBytes(body));
      return ok({ ok: true });
    }
    case "stream.close": {
      const controller = getHandle(meta.handle);
      if (controller && typeof controller.close === "function") {
        controller.close();
      }
      releaseHandle(meta.handle);
      return ok({ ok: true });
    }
    case "stream.abort": {
      const controller = getHandle(meta.handle);
      if (controller && typeof controller.error === "function") {
        controller.error(new Error(meta.reason || "aborted"));
      }
      releaseHandle(meta.handle);
      return ok({ ok: true });
    }
    case "stream.read": {
      const readable = getHandle(meta.handle);
      if (!readable) {
        releaseHandle(meta.handle);
        return ok({ done: true });
      }
      const reader = getOrCreateReader(readable);
      const result = await reader.read();
      if (!result || result.done) {
        readerCache.delete(readable);
        releaseHandle(meta.handle);
        return ok({ done: true });
      }
      return ok({ done: false }, toBytes(result.value));
    }
    case "stream.read_all": {
      const readable = getHandle(meta.handle);
      if (!readable) {
        releaseHandle(meta.handle);
        return ok({ ok: true }, EMPTY_BYTES);
      }
      const reader = getOrCreateReader(readable);
      const chunks = [];
      while (true) {
        const result = await reader.read();
        if (!result || result.done) break;
        chunks.push(toBytes(result.value));
      }
      readerCache.delete(readable);
      releaseHandle(meta.handle);
      return ok({ ok: true }, concatChunks(chunks));
    }
    case "stream.cancel": {
      const readable = getHandle(meta.handle);
      if (readable) {
        const reader = readerCache.get(readable);
        if (reader) {
          await reader.cancel();
          readerCache.delete(readable);
        } else if (typeof readable.cancel === "function") {
          await readable.cancel();
        }
      }
      releaseHandle(meta.handle);
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
