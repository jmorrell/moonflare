/**
 * Build-time bundle optimization helpers:
 * 1. Static opcode scanning on compiled MoonBit JS/Wasm artifacts so esbuild
 *    can tree-shake unused Cloudflare binding dispatchers from runtime-js.
 * 2. Optional Binaryen `wasm-opt -Oz` optimization with V8-safe WasmGC flags.
 */

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

export const ALL_BINDING_GROUPS = ["core", "fetch", "kv", "d1", "r2", "do", "queue"];

const BINDING_IMPORT_SPEC = {
  core: { fn: "dispatchCoreOp", file: "ops/core.mjs" },
  fetch: { fn: "dispatchFetchOp", file: "ops/fetch.mjs" },
  kv: { fn: "dispatchKvOp", file: "ops/kv.mjs" },
  d1: { fn: "dispatchD1Op", file: "ops/d1.mjs" },
  r2: { fn: "dispatchR2Op", file: "ops/r2.mjs" },
  do: { fn: "dispatchDoOp", file: "ops/do.mjs" },
  queue: { fn: "dispatchQueueOp", file: "ops/queue.mjs" },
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
  const used = new Set(["core"]);

  const checks = [
    ["kv", ["kv.get", "kv.put", "kv.delete", "kv.list"]],
    ["d1", ["d1.exec", "d1.all", "d1.first", "d1.run", "d1.batch"]],
    ["r2", ["r2.get", "r2.put", "r2.delete", "r2.head", "r2.list"]],
    ["do", ["do.fetch", "do.rpc", "do.storage.get", "do.storage.put", "do.storage.delete", "do.storage.list", "do.storage.set_alarm", "do.storage.sql.exec", "do.storage.sql.database_size"]],
    ["queue", ["queue.send", "queue.send_batch"]],
    ["fetch", ['"fetch"', "fetch\0", "host_call"]],
  ];

  for (const [group, needles] of checks) {
    if (group === "fetch") {
      // Only include outbound fetch op if the literal `"fetch"` opcode or `@bindings.fetch` markers appear.
      if (
        containsAsciiOrUtf16LE(buf, '"fetch"') ||
        containsAsciiOrUtf16LE(buf, "src/bindings/fetch") ||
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
    `import { createHostDispatcher } from ${JSON.stringify(
      path.join(runtimeJsDir, "ops", "common.mjs"),
    )};`,
  ];
  const fns = [];
  for (const g of groups) {
    const spec = BINDING_IMPORT_SPEC[g];
    if (!spec) continue;
    lines.push(
      `import { ${spec.fn} } from ${JSON.stringify(path.join(runtimeJsDir, spec.file))};`,
    );
    fns.push(spec.fn);
  }
  lines.push(`const hostDispatch = createHostDispatcher([${fns.join(", ")}]);`);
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
  const tmpOut = `${wasmPath}.opt.tmp`;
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
