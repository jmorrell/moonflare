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
 *
 * Scopes are reference-counted: a streaming response retains the originating
 * dispatch scope until its paired writer finishes, so background SSE producers
 * can keep using handles (request body streams, sockets) after `fetch` returns.
 */

let nextId = 1;
const MAX_HANDLE = 0x7ffffff0;

// id -> { value, kind, persistent, owner, onRelease, refs }
const table = new Map();

// object -> id, only for persistent handles (WeakMap so entries drop on GC)
const objectToId = new WeakMap();

// Stack of per-dispatch scopes (each a ref-counted scope object).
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
 * @param {{ kind?: string, persistent?: boolean, owner?: any, scope?: object, onRelease?: (value: any) => void }} meta
 */
export function allocHandle(value, meta = {}) {
  if (value === null || value === undefined) return 0;
  const { kind, persistent = false, owner, scope: explicitScope, onRelease } = meta;
  if (persistent && canWeakRef(value)) {
    const existing = objectToId.get(value);
    if (existing !== undefined) {
      const existingEntry = table.get(existing);
      if (existingEntry && existingEntry.value === value) return existing;
    }
  }
  const scope = !persistent
    ? explicitScope || activeScopes[activeScopes.length - 1]
    : null;
  if (scope && scope.closed) {
    throw new Error(
      "[moonflare] cannot allocate a handle in a closed handle scope",
    );
  }
  const id = allocId();
  table.set(id, {
    value,
    kind,
    persistent: !!persistent,
    owner,
    onRelease,
    refs: 1,
    ownerReleased: false,
  });
  if (persistent && canWeakRef(value)) {
    objectToId.set(value, id);
  }
  if (scope) {
    scope.ids.add(id);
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
  if (canWeakRef(entry.value) && !objectToId.has(entry.value)) {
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
    if (existing !== undefined) {
      const existingEntry = table.get(existing);
      if (existingEntry && existingEntry.value === value) return existing;
    }
  }
  return allocHandle(value, { ...meta, persistent: true });
}

function decrementAndMaybeRelease(value) {
  if (!canWeakRef(value)) return;
  const id = objectToId.get(value);
  if (id === undefined) return;
  const entry = table.get(id);
  if (!entry || entry.value !== value) {
    objectToId.delete(value);
    return;
  }
  entry.refs = Math.max(0, (entry.refs || 0) - 1);
  if (entry.refs === 0) {
    releaseHandle(id);
  }
}

/**
 * Take a transient reference on a persistent object handle (e.g. while a
 * WebSocket message dispatch is in flight), so a concurrent close/error event
 * cannot recycle the id out from under it.
 */
export function retainObjectHandle(value) {
  if (!canWeakRef(value)) return;
  const id = objectToId.get(value);
  if (id === undefined) return;
  const entry = table.get(id);
  if (!entry || entry.value !== value) return;
  entry.refs = (entry.refs || 0) + 1;
}

/**
 * Drop a transient reference taken via `retainObjectHandle`, releasing the
 * handle when the last reference is gone.
 */
export function releaseObjectHandle(value) {
  decrementAndMaybeRelease(value);
}

/**
 * Release the persistent ownership reference associated with `value` (if any).
 * Idempotent: calling this both from `ws.close()` and from `webSocketClose`
 * decrements the persistent base reference at most once, so concurrent
 * `retainObjectHandle` / `releaseObjectHandle` dispatch refs are never
 * prematurely dropped.
 */
export function releaseHandleForObject(value) {
  if (!canWeakRef(value)) return;
  const id = objectToId.get(value);
  if (id === undefined) return;
  const entry = table.get(id);
  if (!entry || entry.value !== value) {
    objectToId.delete(value);
    return;
  }
  if (entry.ownerReleased) return;
  entry.ownerReleased = true;
  decrementAndMaybeRelease(value);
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

/**
 * Look up a handle's full entry (for stream pairing hooks in shim.mjs).
 */
export function getHandleEntry(id) {
  return table.get(Number(id));
}

export function hasHandle(id) {
  return table.has(Number(id));
}

/**
 * Look up and remove a handle, optionally validating its `kind`. This is an
 * ownership transfer: `onRelease` is NOT invoked.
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
 * Release a handle by id (no-op if absent). Returns false on a kind mismatch,
 * in which case the handle is left untouched.
 */
export function releaseHandle(id, expectedKind) {
  const num = Number(id);
  if (num === 0) return false;
  const entry = table.get(num);
  if (!entry) return false;
  if (expectedKind !== undefined && entry.kind !== expectedKind) {
    return false;
  }
  const value = entry.value;
  table.delete(num);
  if (entry.persistent && canWeakRef(value) && objectToId.get(value) === num) {
    objectToId.delete(value);
  }
  if (typeof entry.onRelease === "function") {
    try {
      entry.onRelease(value);
    } catch {
      // ignore cleanup errors during release
    }
  }
  return true;
}

/**
 * Create a new reference-counted dispatch scope.
 */
export function createHandleScope() {
  const scope = { ids: new Set(), refCount: 1, closed: false };
  activeScopes.push(scope);
  return scope;
}

/**
 * Open a new dispatch scope. Non-persistent handles allocated while this scope
 * is active are recorded and released by `endHandleScope`.
 */
export function beginHandleScope() {
  return createHandleScope();
}

/**
 * Keep a scope alive past the dispatch that created it (e.g. while a streaming
 * response's background producer still needs handles from that dispatch).
 */
export function retainHandleScope(scope) {
  if (!scope || scope.closed) return;
  scope.refCount++;
}

/**
 * Drop a reference on a scope, closing it (and releasing every remaining
 * non-persistent handle) when the last reference is gone.
 */
export function releaseHandleScope(scope) {
  if (!scope || scope.closed) return;
  scope.refCount--;
  if (scope.refCount > 0) return;
  scope.closed = true;
  const idx = activeScopes.lastIndexOf(scope);
  if (idx !== -1) activeScopes.splice(idx, 1);
  for (const id of Array.from(scope.ids)) {
    const entry = table.get(id);
    if (!entry || entry.persistent) continue;
    releaseHandle(id);
  }
  scope.ids.clear();
}

/**
 * Close a dispatch scope, releasing every still-live non-persistent handle
 * allocated during it.
 */
export function endHandleScope(scope) {
  releaseHandleScope(scope);
}

/**
 * Run `fn` inside a fresh handle scope, always closing it on completion or
 * error.
 */
export async function runWithHandleScope(fn) {
  const scope = createHandleScope();
  try {
    return await fn();
  } finally {
    releaseHandleScope(scope);
  }
}

/**
 * Release every handle owned by `owner` (used during Wasm trap recovery to
 * abort and release stream writers and other live handles for a dead engine).
 */
export function releaseHandlesByOwner(owner) {
  if (owner === undefined || owner === null) return;
  const ids = [];
  for (const [id, entry] of table) {
    if (entry.owner === owner) ids.push(id);
  }
  for (const id of ids) {
    releaseHandle(id);
  }
}

/**
 * Number of live handles (useful for leak assertions in tests).
 */
export function handleCount() {
  return table.size;
}
