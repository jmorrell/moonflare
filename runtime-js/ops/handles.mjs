/**
 * Isolate-local integer handle table for stateful V8/Cloudflare objects
 * (ReadableStream, WritableStream, WebSocket, Socket, etc.) bridged to
 * Wasm / WasmGC workers.
 */

let nextId = 1;
const table = new Map();

export function allocHandle(value) {
  if (value === null || value === undefined) return 0;
  const id = nextId++;
  if (nextId > 0x7ffffff0) nextId = 1;
  while (table.has(id)) {
    // Extremely unlikely wrap-around guard
    const alt = nextId++;
    if (!table.has(alt)) {
      table.set(alt, value);
      return alt;
    }
  }
  table.set(id, value);
  return id;
}

export function getHandle(id) {
  return table.get(Number(id));
}

export function hasHandle(id) {
  return table.has(Number(id));
}

export function takeHandle(id) {
  const num = Number(id);
  const value = table.get(num);
  table.delete(num);
  return value;
}

export function releaseHandle(id) {
  table.delete(Number(id));
}
