/**
 * Build-time bundle optimization helpers:
 * 1. Static opcode scanning on compiled MoonBit JS/Wasm artifacts so esbuild
 *    can tree-shake unused Cloudflare binding dispatchers from runtime-js.
 * 2. Optional Binaryen `wasm-opt -Oz` optimization with V8-safe WasmGC flags.
 */

import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

export const ALL_BINDING_GROUPS = [
  "core",
  "fetch",
  "stream",
  "websocket",
  "kv",
  "d1",
  "r2",
  "do",
  "queue",
  "service",
  "cache",
  "ai",
  "vectorize",
  "hyperdrive",
  "sockets",
  "analytics",
  "rate_limit",
  "workflow",
];

const BINDING_IMPORT_SPEC = {
  core: { fn: "dispatchCoreOp", syncFn: "dispatchCoreSyncOp", file: "ops/core.mjs" },
  fetch: { fn: "dispatchFetchOp", file: "ops/fetch.mjs" },
  stream: { fn: "dispatchStreamOp", file: "ops/stream.mjs" },
  websocket: { fn: "dispatchWebSocketOp", file: "ops/websocket.mjs" },
  kv: { fn: "dispatchKvOp", file: "ops/kv.mjs" },
  d1: { fn: "dispatchD1Op", file: "ops/d1.mjs" },
  r2: { fn: "dispatchR2Op", file: "ops/r2.mjs" },
  do: { fn: "dispatchDoOp", syncFn: "dispatchDoSyncOp", file: "ops/do.mjs" },
  queue: { fn: "dispatchQueueOp", file: "ops/queue.mjs" },
  service: { fn: "dispatchServiceOp", file: "ops/service.mjs" },
  cache: { fn: "dispatchCacheOp", file: "ops/cache.mjs" },
  ai: { fn: "dispatchAiOp", file: "ops/ai.mjs" },
  vectorize: { fn: "dispatchVectorizeOp", file: "ops/vectorize.mjs" },
  hyperdrive: { fn: "dispatchHyperdriveOp", file: "ops/hyperdrive.mjs" },
  sockets: { fn: "dispatchSocketsOp", file: "ops/sockets.mjs" },
  analytics: { fn: "dispatchAnalyticsOp", file: "ops/analytics.mjs" },
  rate_limit: { fn: "dispatchRateLimitOp", file: "ops/rate_limit.mjs" },
  workflow: { fn: "dispatchWorkflowOp", file: "ops/workflow.mjs" },
};

const WASM_OPT_FLAGS = [
  "-Oz",
  "--strip-debug",
  "--strip-producers",
  "--enable-gc",
  "--enable-reference-types",
  "--enable-multivalue",
  "--enable-bulk-memory",
  "--enable-sign-ext",
  "--enable-nontrapping-float-to-int",
  "--enable-mutable-globals",
  "--enable-tail-call",
  "--enable-exception-handling",
  "--enable-extended-const",
  "--enable-simd",
];

function containsAsciiOrUtf16LE(buf, needle) {
  if (buf.includes(Buffer.from(needle, "utf8"))) return true;
  if (buf.includes(Buffer.from(needle, "utf16le"))) return true;
  return false;
}

const WASM_MAGIC = Buffer.from([0x00, 0x61, 0x73, 0x6d]);
const WASM_GC_FETCH_IMPORT_BYTES = Buffer.from(
  "\x18wasm:js/string-constants\x05fetch",
  "utf8",
);

function readWasmImportsSafe(buf) {
  if (buf.length < 8 || !buf.subarray(0, 4).equals(WASM_MAGIC)) return [];
  try {
    return WebAssembly.Module.imports(new WebAssembly.Module(buf));
  } catch {
    return [];
  }
}

/**
 * Detect which Cloudflare binding opcode groups are referenced in a compiled
 * MoonBit `.js` or `.wasm` artifact.
 *
 * Because `moon build --release` already performs whole-program DCE on MoonBit
 * packages, unused `@bindings.*` opcode strings disappear from the compiled
 * output, letting esbuild tree-shake the corresponding JS shim handlers.
 */
export function detectUsedBindings(artifactPath, { durableObjects = [] } = {}) {
  const buf = fs.readFileSync(artifactPath);
  const wasmImports = readWasmImportsSafe(buf);
  const used = new Set(["core"]);

  const checks = [
    ["stream", ["stream.create", "stream.write", "stream.close", "stream.abort", "stream.read", "stream.read_all", "stream.cancel"]],
    ["websocket", ["ws.pair", "ws.accept", "ws.send_text", "ws.send_bytes", "ws.close", "ws.serialize_attachment", "ws.deserialize_attachment"]],
    ["kv", ["kv.get", "kv.put", "kv.delete", "kv.list"]],
    ["d1", ["d1.exec", "d1.all", "d1.first", "d1.run", "d1.batch"]],
    ["r2", ["r2.get", "r2.get_stream", "r2.put", "r2.put_stream", "r2.delete", "r2.head", "r2.list"]],
    ["do", ["do.fetch", "do.rpc", "do.new_unique_id", "do.accept_websocket", "do.get_websockets", "do.get_tags", "do.set_websocket_auto_response", "do.storage.get", "do.storage.put", "do.storage.delete", "do.storage.list", "do.storage.set_alarm", "do.storage.sql.exec", "do.storage.sql.database_size", "do.storage.kv.get", "do.storage.kv.put", "do.storage.kv.delete", "do.storage.kv.list", "do.storage.transaction_sync", "do.block_concurrency_while_begin", "do.block_concurrency_while_end"]],
    ["queue", ["queue.send", "queue.send_batch"]],
    ["service", ["service.fetch", "service.rpc"]],
    ["cache", ["cache.open", "cache.match", "cache.put", "cache.delete"]],
    ["ai", ["ai.run"]],
    ["vectorize", ["vectorize.query", "vectorize.insert", "vectorize.upsert", "vectorize.get_by_ids", "vectorize.delete_by_ids"]],
    ["hyperdrive", ["hyperdrive.config"]],
    ["sockets", ["sockets.connect", "sockets.read", "sockets.write", "sockets.close"]],
    ["analytics", ["analytics.write_data_point"]],
    ["rate_limit", ["rate_limit.limit"]],
    ["workflow", ["workflow.step_do", "workflow.step_sleep", "workflow.step_sleep_until", "workflow.step_wait_for_event"]],
    ["fetch", ["fetch"]],
  ];

  for (const [group, needles] of checks) {
    if (group === "fetch") {
      // The outbound `fetch` opcode string is literally `"fetch"`. Detect it
      // via:
      //  1. Parsed Wasm imports (`wasm:js/string-constants` `"fetch"` global,
      //     which survives `--release --target wasm-gc` + `wasm-opt -Oz` even
      //     after debug names and mangled symbols are stripped), plus a raw
      //     binary encoding fallback if the host V8 cannot compile the module.
      //  2. The mangled `bindings5fetch` symbol and quoted/null-terminated
      //     spellings (JS and linear Wasm data segments).
      // Do NOT trigger on the generic `host_call` / `mf_host` transport
      // markers — every host op carries those, so they would defeat
      // tree-shaking.
      const hasWasmFetchImport =
        wasmImports.some(
          (imp) =>
            imp.module === "wasm:js/string-constants" && imp.name === "fetch",
        ) || buf.includes(WASM_GC_FETCH_IMPORT_BYTES);
      if (
        hasWasmFetchImport ||
        containsAsciiOrUtf16LE(buf, '"fetch"') ||
        containsAsciiOrUtf16LE(buf, "fetch\0") ||
        containsAsciiOrUtf16LE(buf, "bindings/fetch") ||
        containsAsciiOrUtf16LE(buf, "bindings5fetch")
      ) {
        used.add("fetch");
      }
      continue;
    }
    for (const needle of needles) {
      if (containsAsciiOrUtf16LE(buf, needle)) {
        used.add(group);
        break;
      }
    }
  }

  if (durableObjects && durableObjects.length > 0) {
    used.add("do");
  }

  return ALL_BINDING_GROUPS.filter((g) => used.has(g));
}

/**
 * Emit ES module import + dispatcher wiring lines for the selected binding groups.
 */
export function generateDispatcherCode(runtimeJsDir, bindingGroups) {
  const groups =
    Array.isArray(bindingGroups) && bindingGroups.length > 0
      ? bindingGroups
      : ALL_BINDING_GROUPS;
  const lines = [
    `import { createHostDispatcher as __mf_createHostDispatcher } from ${JSON.stringify(
      path.join(runtimeJsDir, "ops", "common.mjs"),
    )};`,
  ];
  const fns = [];
  const syncFns = [];
  for (const g of groups) {
    const spec = BINDING_IMPORT_SPEC[g];
    if (!spec) continue;
    const local = `__mf_${spec.fn}`;
    if (spec.syncFn) {
      const localSync = `__mf_${spec.syncFn}`;
      lines.push(
        `import { ${spec.fn} as ${local}, ${spec.syncFn} as ${localSync} } from ${JSON.stringify(path.join(runtimeJsDir, spec.file))};`,
      );
      syncFns.push(localSync);
    } else {
      lines.push(
        `import { ${spec.fn} as ${local} } from ${JSON.stringify(path.join(runtimeJsDir, spec.file))};`,
      );
    }
    fns.push(local);
  }
  lines.push(
    `const __mf_hostDispatch = __mf_createHostDispatcher([${fns.join(", ")}], [${syncFns.join(", ")}]);`,
  );
  return lines;
}

/**
 * Run Binaryen `wasm-opt -Oz` on `wasmPath` in place when `wasm-opt` is
 * available on PATH. Returns `{ optimized, beforeBytes, afterBytes }`.
 */
export function optimizeWasm(wasmPath, { enabled = true } = {}) {
  const beforeBytes = fs.statSync(wasmPath).size;
  if (!enabled) {
    return { optimized: false, beforeBytes, afterBytes: beforeBytes };
  }
  const env = {
    ...process.env,
    PATH: `/opt/homebrew/bin:/usr/local/bin:${process.env.PATH || ""}`,
  };
  const tmpOut = `${wasmPath}.opt.${process.pid}.${crypto.randomBytes(6).toString("hex")}.tmp`;
  const res = spawnSync(
    "wasm-opt",
    [...WASM_OPT_FLAGS, wasmPath, "-o", tmpOut],
    { encoding: "utf8", env },
  );
  if (res.error || res.status !== 0 || !fs.existsSync(tmpOut)) {
    try {
      if (fs.existsSync(tmpOut)) fs.unlinkSync(tmpOut);
    } catch {
      // ignore
    }
    return { optimized: false, beforeBytes, afterBytes: beforeBytes };
  }
  const afterBytes = fs.statSync(tmpOut).size;
  if (afterBytes > 0 && afterBytes < beforeBytes) {
    fs.renameSync(tmpOut, wasmPath);
    return { optimized: true, beforeBytes, afterBytes };
  }
  fs.unlinkSync(tmpOut);
  return { optimized: false, beforeBytes, afterBytes: beforeBytes };
}
