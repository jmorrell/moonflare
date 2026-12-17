/**
 * Streaming host ops for Wasm / WasmGC workers.
 *
 * Readable streams and writer handles are stored in the isolate-local handle
 * table (`./handles.mjs`) so MoonBit code can operate on them using stable
 * integer handles. Streams are backed by a real `TransformStream` matching the
 * JS target, giving true backpressure, cancellation, and failure propagation.
 */

import {
  allocHandle,
  getHandle,
  releaseHandle,
} from "./handles.mjs";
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

function releaseWriterHandle(writerHandle, entry) {
  if (entry && entry.writer && typeof entry.writer.releaseLock === "function") {
    try {
      entry.writer.releaseLock();
    } catch {
      // ignore release errors on already-unlocked writers
    }
  }
  if (entry) entry.closed = true;
  releaseHandle(writerHandle);
}

function releaseReaderHandle(readable, handle) {
  const reader = readerCache.get(readable);
  if (reader) {
    try {
      reader.releaseLock();
    } catch {
      // ignore
    }
    readerCache.delete(readable);
  }
  releaseHandle(handle);
}

export async function dispatchStreamOp(op, meta, body, context) {
  switch (op) {
    case "stream.create": {
      const ts = new TransformStream();
      const writer = ts.writable.getWriter();
      const entry = { writer, writable: ts.writable, closed: false };
      const writerHandle = allocHandle(entry, {
        kind: "stream-writer",
        persistent: true,
      });
      const readableHandle = allocHandle(ts.readable, {
        kind: "stream-readable",
        scope: context?.handleScope,
        onRelease: () => {
          // Readable was never transferred to a Response (e.g. handler threw
          // or abandoned the stream): abort and release the paired writer too.
          if (!entry.closed) {
            try {
              entry.writer.abort(new Error("stream abandoned")).catch(() => {});
            } catch {
              // ignore
            }
            releaseWriterHandle(writerHandle, entry);
          }
        },
      });
      // If the consumer cancels/disconnects, the writer's `closed` promise
      // rejects. Release the writer handle automatically so an idle SSE
      // producer never leaks it.
      writer.closed.catch(() => {
        releaseWriterHandle(writerHandle, entry);
      });
      return ok({ readableHandle, writerHandle });
    }
    case "stream.write": {
      const entry = getHandle(meta.handle, "stream-writer");
      if (!entry) {
        throw new Error(
          `[moonflare] stream.write: invalid handle ${meta.handle}`,
        );
      }
      try {
        await entry.writer.write(toBytes(body));
        return ok({ ok: true });
      } catch (err) {
        // Consumer cancelled — clean up and surface the error so the MoonBit
        // producer stops cleanly.
        releaseWriterHandle(meta.handle, entry);
        throw err;
      }
    }
    case "stream.close": {
      const entry = getHandle(meta.handle, "stream-writer");
      try {
        if (entry && entry.writer && typeof entry.writer.close === "function") {
          try {
            await entry.writer.close();
          } catch {
            // consumer already cancelled; ignore
          }
        }
      } finally {
        releaseWriterHandle(meta.handle, entry);
      }
      return ok({ ok: true });
    }
    case "stream.abort": {
      const entry = getHandle(meta.handle, "stream-writer");
      try {
        if (entry && entry.writer && typeof entry.writer.abort === "function") {
          try {
            await entry.writer.abort(new Error(meta.reason || "aborted"));
          } catch {
            // ignore
          }
        }
      } finally {
        releaseWriterHandle(meta.handle, entry);
      }
      return ok({ ok: true });
    }
    case "stream.read": {
      const readable = getHandle(meta.handle, "stream-readable");
      if (!readable) {
        releaseHandle(meta.handle);
        return ok({ done: true });
      }
      const reader = getOrCreateReader(readable);
      let result;
      try {
        result = await reader.read();
      } catch (err) {
        // Cancellation or error — release reader lock and handle.
        releaseReaderHandle(readable, meta.handle);
        throw err;
      }
      if (!result || result.done) {
        releaseReaderHandle(readable, meta.handle);
        return ok({ done: true });
      }
      return ok({ done: false }, toBytes(result.value));
    }
    case "stream.read_all": {
      const readable = getHandle(meta.handle, "stream-readable");
      if (!readable) {
        releaseHandle(meta.handle);
        return ok({ ok: true }, EMPTY_BYTES);
      }
      const reader = getOrCreateReader(readable);
      const chunks = [];
      try {
        while (true) {
          const result = await reader.read();
          if (!result || result.done) break;
          chunks.push(toBytes(result.value));
        }
      } finally {
        releaseReaderHandle(readable, meta.handle);
      }
      return ok({ ok: true }, concatChunks(chunks));
    }
    case "stream.cancel": {
      const readable = getHandle(meta.handle, "stream-readable");
      try {
        if (readable) {
          const reader = readerCache.get(readable);
          if (reader) {
            try {
              await reader.cancel();
            } catch {
              // ignore
            }
          } else if (typeof readable.cancel === "function") {
            try {
              await readable.cancel();
            } catch {
              // ignore
            }
          }
        }
      } finally {
        if (readable) {
          releaseReaderHandle(readable, meta.handle);
        } else {
          releaseHandle(meta.handle);
        }
      }
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
