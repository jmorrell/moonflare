/**
 * Isolate-local integer handle table for stateful V8/Cloudflare objects
 * (ReadableStream, WritableStream, WebSocket, Socket, etc.) bridged to
 * Wasm / WasmGC workers.
 *
 * Handles carry optional `kind` / `persistent` / `owner` metadata. Persistent
 * objects (WebSockets, active stream writers) are deduplicated via a WeakMap so
 * the same underlying object always maps to the same handle id. Non-persistent
 * handles allocated inside a dispatch scope are recorded and released together
 * so unread request bodies and abandoned streams never leak.
 */

let nextId = 1;
const MAX_HANDLE = 0x7ffffff0;

// id -> { value, kind, persistent, owner, onRelease }
const table = new Map();

// object -> id, only for persistent handles (WeakMap so entries drop on GC)
const objectToId = new WeakMap();

// Stack of per-dispatch scopes (each a Set of non-persistent handle ids).
const activeScopes = [];

function canWeakRef(value) {
  return (
    (typeof value === "object" && value !== null) || typeof value === "function"
  );
}

/**
 * Allocate a free handle id, wrapping at MAX_HANDLE and throwing if the table
 * is completely full.
 */
function allocId() {
  let id = nextId;
  for (let scanned = 0; scanned < MAX_HANDLE; scanned++) {
    if (!table.has(id)) {
      nextId = id >= MAX_HANDLE ? 1 : id + 1;
      return id;
    }
    id = id >= MAX_HANDLE ? 1 : id + 1;
  }
  throw new Error("[moonflare] handle table exhausted");
}

/**
 * Allocate a handle for `value`. Returns 0 for null/undefined.
 *
 * @param {any} value
 * @param {{ kind?: string, persistent?: boolean, owner?: any, scope?: Set<number>, onRelease?: (value: any) => void }} meta
 */
export function allocHandle(value, meta = {}) {
  if (value === null || value === undefined) return 0;
  const { kind, persistent = false, owner, scope: explicitScope, onRelease } = meta;
  if (persistent && canWeakRef(value)) {
    const existing = objectToId.get(value);
    if (existing !== undefined && table.has(existing)) return existing;
  }
  const id = allocId();
  table.set(id, { value, kind, persistent: !!persistent, owner, onRelease });
  if (persistent && canWeakRef(value)) {
    objectToId.set(value, id);
  }
  if (!persistent) {
    const scope = explicitScope || activeScopes[activeScopes.length - 1];
    if (scope) scope.add(id);
  }
  return id;
}

/**
 * Promote an existing handle to persistent so dispatch scope cleanup does not
 * release it and future `getOrAllocHandle` calls deduplicate to the same id.
 */
export function persistHandle(id) {
  const num = Number(id);
  const entry = table.get(num);
  if (!entry) return false;
  entry.persistent = true;
  if (canWeakRef(entry.value)) {
    objectToId.set(entry.value, num);
  }
  return true;
}

/**
 * Return the existing handle for a persistent object, or allocate a new
 * persistent handle if one does not already exist.
 */
export function getOrAllocHandle(value, meta = {}) {
  if (value === null || value === undefined) return 0;
  if (canWeakRef(value)) {
    const existing = objectToId.get(value);
    if (existing !== undefined && table.has(existing)) return existing;
  }
  return allocHandle(value, { ...meta, persistent: true });
}

/**
 * Release the persistent handle associated with `value` (if any).
 */
export function releaseHandleForObject(value) {
  if (value === null || value === undefined) return;
  if (!canWeakRef(value)) return;
  const id = objectToId.get(value);
  if (id === undefined) return;
  objectToId.delete(value);
  table.delete(id);
}

/**
 * Look up a handle's value, optionally validating its `kind`.
 */
export function getHandle(id, expectedKind) {
  const entry = table.get(Number(id));
  if (!entry) return undefined;
  if (expectedKind !== undefined && entry.kind !== expectedKind) {
    return undefined;
  }
  return entry.value;
}

export function hasHandle(id) {
  return table.has(Number(id));
}

/**
 * Look up and remove a handle, optionally validating its `kind`.
 */
export function takeHandle(id, expectedKind) {
  const num = Number(id);
  const entry = table.get(num);
  if (!entry) return undefined;
  if (expectedKind !== undefined && entry.kind !== expectedKind) {
    return undefined;
  }
  table.delete(num);
  const value = entry.value;
  if (entry.persistent && canWeakRef(value) && objectToId.get(value) === num) {
    objectToId.delete(value);
  }
  return value;
}

/**
 * Release a handle by id (no-op if absent).
 */
export function releaseHandle(id) {
  const num = Number(id);
  const entry = table.get(num);
  if (entry) {
    const value = entry.value;
    if (
      entry.persistent &&
      canWeakRef(value) &&
      objectToId.get(value) === num
    ) {
      objectToId.delete(value);
    }
  }
  table.delete(num);
}

/**
 * Open a new dispatch scope. Non-persistent handles allocated while this scope
 * is active are recorded and released by `endHandleScope`.
 */
export function beginHandleScope() {
  const scope = new Set();
  activeScopes.push(scope);
  return scope;
}

/**
 * Close a dispatch scope, releasing every still-live non-persistent handle
 * allocated during it.
 */
export function endHandleScope(scope) {
  const idx = activeScopes.lastIndexOf(scope);
  if (idx !== -1) activeScopes.splice(idx, 1);
  for (const id of scope) {
    const entry = table.get(id);
    if (entry && !entry.persistent) {
      table.delete(id);
      const value = entry.value;
      if (canWeakRef(value) && objectToId.get(value) === id) {
        objectToId.delete(value);
      }
      if (typeof entry.onRelease === "function") {
        try {
          entry.onRelease(value);
        } catch {
          // ignore cleanup errors during scope teardown
        }
      }
    }
  }
  scope.clear();
}

/**
 * Run `fn` inside a fresh handle scope, always closing it on completion or
 * error.
 */
export async function runWithHandleScope(fn) {
  const scope = beginHandleScope();
  try {
    return await fn();
  } finally {
    endHandleScope(scope);
  }
}

/**
 * Number of live handles (useful for leak assertions in tests).
 */
export function handleCount() {
  return table.size;
}
