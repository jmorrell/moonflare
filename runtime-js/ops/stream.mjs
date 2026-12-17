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
  getHandleEntry,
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

/**
 * Release a stream writer handle. Sets `entry.closed` first so the writer's
 * `onRelease` (trap-recovery abort) is skipped, then delegates lock release and
 * the `onFinish` scope hook to the handle's `onRelease`.
 */
function releaseWriterHandle(writerHandle, entry) {
  if (entry) entry.closed = true;
  releaseHandle(writerHandle, "stream-writer");
}

/**
 * Release a reader lock (if any) and the readable handle. The handle's
 * `onRelease` handles abandoning the paired writer when the stream was never
 * transferred to a Response.
 */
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
  releaseHandle(handle, "stream-readable");
}

/**
 * Cancel and unlock a ReadableStream, releasing any reader cached in
 * `readerCache` first so locked streams never silently refuse cancellation.
 */
export function cancelAndUnlockStream(readable) {
  if (!readable) return;
  const reader = readerCache.get(readable);
  if (reader) {
    try {
      reader.cancel().catch(() => {});
    } catch {
      // ignore
    }
    readerCache.delete(readable);
    try {
      reader.releaseLock();
    } catch {
      // ignore
    }
  } else if (typeof readable.cancel === "function") {
    try {
      readable.cancel().catch(() => {});
    } catch {
      // ignore
    }
  }
}

/**
 * Abandon a stream pair: cancel the readable (first cancelling any cached
 * reader), abort the writer so a backpressured `writer.write()` unblocks, and
 * release the writer handle.
 */
function abandonStream(readable, writerHandle, entry) {
  cancelAndUnlockStream(readable);
  if (!entry.closed) {
    try {
      entry.writer.abort(new Error("stream abandoned")).catch(() => {});
    } catch {
      // ignore
    }
  }
  releaseWriterHandle(writerHandle, entry);
}

/**
 * Resolve a readable handle by id, distinguishing a genuinely absent handle
 * (already exhausted -> EOF) from a kind mismatch (foreign handle -> throw).
 */
function resolveReadable(metaHandle, op) {
  const tableEntry = getHandleEntry(metaHandle);
  if (!tableEntry) return { eof: true };
  if (tableEntry.kind !== "stream-readable") {
    throw new Error(
      `[moonflare] ${op}: handle ${metaHandle} is not a stream-readable`,
    );
  }
  return { eof: false, readable: tableEntry.value };
}

function resolveWriter(metaHandle, op) {
  const tableEntry = getHandleEntry(metaHandle);
  if (!tableEntry) {
    throw new Error(`[moonflare] ${op}: invalid handle ${metaHandle}`);
  }
  if (tableEntry.kind !== "stream-writer") {
    throw new Error(
      `[moonflare] ${op}: handle ${metaHandle} is not a stream-writer`,
    );
  }
  return tableEntry.value;
}

export async function dispatchStreamOp(op, meta, body, context) {
  switch (op) {
    case "stream.create": {
      const ts = new TransformStream();
      const writer = ts.writable.getWriter();
      const owner = context && context.engine;
      const scope = context && context.handleScope;
      if (scope && scope.closed) {
        throw new Error(
          "[moonflare] cannot allocate a stream in a closed handle scope",
        );
      }
      const entry = { writer, writable: ts.writable, closed: false, owner };

      const writerHandle = allocHandle(entry, {
        kind: "stream-writer",
        persistent: true,
        owner,
        onRelease: (e) => {
          // Direct release (e.g. trap recovery): abort so a backpressured
          // `writer.write()` unblocks, then release the lock and scope hook.
          if (!e.closed) {
            try {
              e.writer.abort(new Error("stream writer released")).catch(() => {});
            } catch {
              // ignore
            }
            e.closed = true;
          }
          if (e.writer && typeof e.writer.releaseLock === "function") {
            try {
              e.writer.releaseLock();
            } catch {
              // ignore
            }
          }
          if (typeof e.onFinish === "function") {
            const finish = e.onFinish;
            e.onFinish = null;
            try {
              finish();
            } catch {
              // ignore
            }
          }
        },
      });

      let readableHandle;
      try {
        readableHandle = allocHandle(ts.readable, {
          kind: "stream-readable",
          scope,
          owner,
          onRelease: () => {
            // Readable was never transferred to a Response (e.g. handler threw
            // or abandoned the stream): cancel the readable and release the
            // paired writer.
            abandonStream(ts.readable, writerHandle, entry);
          },
        });
      } catch (err) {
        abandonStream(ts.readable, writerHandle, entry);
        throw err;
      }

      // Record the pairing so shim.mjs `makeResponse` can attach an onFinish
      // scope hook to the writer entry before transferring the readable.
      const readableEntry = getHandleEntry(readableHandle);
      if (readableEntry) {
        readableEntry.pairWriter = { writerHandle, entry };
      }

      // If the consumer cancels/disconnects, the writer's `closed` promise
      // rejects. Release the writer handle automatically so an idle SSE
      // producer never leaks it. Guarded so releaseWriterHandle is never
      // called twice (preventing recycled-id bugs).
      writer.closed.then(
        () => {},
        () => {
          if (!entry.closed) releaseWriterHandle(writerHandle, entry);
        },
      );
      return ok({ readableHandle, writerHandle });
    }
    case "stream.write": {
      const entry = resolveWriter(meta.handle, "stream.write");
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
      const entry = resolveWriter(meta.handle, "stream.close");
      try {
        if (entry.writer && typeof entry.writer.close === "function") {
          try {
            await entry.writer.close();
          } catch {
            // consumer already cancelled; ignore
          }
        }
      } finally {
        if (!entry.closed) {
          releaseWriterHandle(meta.handle, entry);
        }
      }
      return ok({ ok: true });
    }
    case "stream.abort": {
      const entry = resolveWriter(meta.handle, "stream.abort");
      try {
        if (entry.writer && typeof entry.writer.abort === "function") {
          try {
            await entry.writer.abort(new Error(meta.reason || "aborted"));
          } catch {
            // ignore
          }
        }
      } finally {
        if (!entry.closed) {
          releaseWriterHandle(meta.handle, entry);
        }
      }
      return ok({ ok: true });
    }
    case "stream.read": {
      const resolved = resolveReadable(meta.handle, "stream.read");
      if (resolved.eof) return ok({ done: true });
      const readable = resolved.readable;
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
      const resolved = resolveReadable(meta.handle, "stream.read_all");
      if (resolved.eof) return ok({ ok: true }, EMPTY_BYTES);
      const readable = resolved.readable;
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
      const entry = getHandleEntry(meta.handle);
      if (entry && entry.kind !== "stream-readable") {
        throw new Error(
          `[moonflare] stream.cancel: handle ${meta.handle} is not a stream-readable`,
        );
      }
      const readable = entry ? entry.value : undefined;
      try {
        if (readable) {
          // Initiate cancellation without awaiting indefinitely (a cloned/teed
          // stream's cancel() can stay pending until the sibling branch ends).
          cancelAndUnlockStream(readable);
        }
      } finally {
        if (readable) {
          releaseReaderHandle(readable, meta.handle);
        } else {
          releaseHandle(meta.handle, "stream-readable");
        }
      }
      return ok({ ok: true });
    }
    default:
      return undefined;
  }
}
