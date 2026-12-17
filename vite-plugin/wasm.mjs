/**
 * `moonflare/vite/wasm` — dedicated Wasm/WasmGC MoonFlare Vite plugin.
 *
 * Compiles MoonBit `.mbt` Cloudflare Workers to `--target wasm-gc` (default) or
 * `--target wasm`, optimizes with Binaryen `wasm-opt -Oz`, tree-shakes host
 * dispatchers, and emits the Wasm engine + shim entrypoint from `runtime-js`.
 *
 * Also supports standalone `?wasm` compute imports: importing
 * `"./compute.mbt?wasm"` from JS/TS compiles that package to Wasm and returns
 * an ES module that instantiates the `.wasm?module` and re-exports its exports.
 */

import fs from "node:fs";
import path from "node:path";
import { loadCloudflareWorkerConfig } from "./config-loader.mjs";
import {
  JS_RESERVED_WORDS,
  RUNTIME_JS_DIR,
  applyServerWatchConfig,
  buildClassSpecs,
  compileMoonbitPackage,
  findBuildRoot,
  findCloudflareConfig,
  findDirUp,
  isWrapperGeneratedPath,
  listMoonbitSources,
  resolveWasmTarget,
  validateJsIdentifiers,
  withModuleBuildLock,
} from "./shared.mjs";
import { generateMoonflareTypes } from "./codegen.mjs";
import { validateCloudflareDurableObjectExports } from "./durable-objects.mjs";
import { detectUsedBindings, generateDispatcherCode } from "./optimize.mjs";

const JS_STRING_BUILTIN_OPTIONS = {
  builtins: ["js-string"],
  importedStringConstants: "wasm:js/string-constants",
};

/**
 * The 13 valid `wasm:js-string` builtin function names per the WebAssembly
 * JS String Builtins specification.
 */
export const VALID_JS_STRING_BUILTIN_FUNCTIONS = new Set([
  "cast",
  "test",
  "fromCharCodeArray",
  "intoCharCodeArray",
  "fromCharCode",
  "fromCodePoint",
  "charCodeAt",
  "codePointAt",
  "length",
  "concat",
  "substring",
  "equals",
  "compare",
]);

let cachedJsStringBuiltinSupport = null;

/**
 * Detect whether the current Node/V8 runtime supports compiling Wasm modules
 * with `{ builtins: ["js-string"], importedStringConstants: "wasm:js/string-constants" }`.
 */
function supportsJsStringBuiltins() {
  if (cachedJsStringBuiltinSupport !== null) return cachedJsStringBuiltinSupport;
  try {
    // Minimal valid module importing `wasm:js/string-constants` "a" as an
    // immutable `externref` global. When JS-string builtins are supported,
    // V8 satisfies the import at compile time so `imports(mod)` is empty.
    const probeBytes = Buffer.from([
      0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
      0x02, 31, 1,
      24, ...Buffer.from("wasm:js/string-constants", "utf8"),
      1, 0x61,
      0x03, 0x6f, 0x00,
    ]);
    const mod = new WebAssembly.Module(probeBytes, JS_STRING_BUILTIN_OPTIONS);
    cachedJsStringBuiltinSupport = WebAssembly.Module.imports(mod).length === 0;
  } catch {
    cachedJsStringBuiltinSupport = false;
  }
  return cachedJsStringBuiltinSupport;
}

/**
 * Parse the WebAssembly Type (id 1) and Import (id 2) sections directly from
 * raw bytes so `wasm:js-string` function signatures and
 * `wasm:js/string-constants` global types/mutability are validated
 * deterministically across all Node versions (including Node 22 without
 * V8 JS-string-builtins flags).
 */
function parseWasmTypesAndImports(bytes) {
  let pos = 0;
  const len = bytes.length;
  if (
    len < 8 ||
    bytes[0] !== 0x00 ||
    bytes[1] !== 0x61 ||
    bytes[2] !== 0x73 ||
    bytes[3] !== 0x6d
  ) {
    throw new Error("Invalid WebAssembly binary header");
  }
  pos = 8;

  const readByte = () => {
    if (pos >= len) throw new Error("Unexpected EOF in Wasm binary");
    return bytes[pos++];
  };
  const readU32 = () => {
    let result = 0;
    let shift = 0;
    for (;;) {
      const b = readByte();
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) === 0) return result >>> 0;
      shift += 7;
      if (shift > 35) throw new Error("Invalid LEB128 u32 in Wasm binary");
    }
  };
  const readU64Skip = () => {
    let shift = 0;
    for (;;) {
      const b = readByte();
      if ((b & 0x80) === 0) return;
      shift += 7;
      if (shift > 70) throw new Error("Invalid LEB128 u64 in Wasm binary");
    }
  };
  const readS33 = () => {
    let result = 0;
    let shift = 0;
    let b;
    for (;;) {
      b = readByte();
      result += (b & 0x7f) * 2 ** shift;
      shift += 7;
      if ((b & 0x80) === 0) break;
      if (shift > 35) throw new Error("Invalid LEB128 s33 in Wasm binary");
    }
    if (shift < 33 && (b & 0x40) !== 0) {
      result -= 2 ** shift;
    } else if (shift >= 33 && (b & 0x40) !== 0) {
      result -= 2 ** shift;
    }
    return result;
  };
  const readName = () => {
    const n = readU32();
    if (pos + n > len) throw new Error("Unexpected EOF reading Wasm name");
    const s = Buffer.from(bytes.buffer, bytes.byteOffset + pos, n).toString("utf8");
    pos += n;
    return s;
  };
  const readValType = () => {
    const b = readByte();
    if (b === 0x7f) return { kind: "i32" };
    if (b === 0x7e) return { kind: "i64" };
    if (b === 0x7d) return { kind: "f32" };
    if (b === 0x7c) return { kind: "f64" };
    if (b === 0x7b) return { kind: "v128" };
    if (b === 0x6f) return { kind: "externref", nullable: true };
    if (b === 0x63 || b === 0x64) {
      const nullable = b === 0x63;
      const ht = readS33();
      // Abstract heaptype `extern` is 0x6f -> signed s7 = -17.
      if (ht === -17) return { kind: "externref", nullable };
      if (ht >= 0) return { kind: "ref", nullable, typeIdx: ht };
      return { kind: "other-ref", nullable, heapType: ht };
    }
    return { kind: "other", opcode: b };
  };
  const readStorageType = () => {
    if (pos >= len) throw new Error("Unexpected EOF reading Wasm storage type");
    const peek = bytes[pos];
    if (peek === 0x78) {
      pos++;
      return { kind: "i8" };
    }
    if (peek === 0x77) {
      pos++;
      return { kind: "i16" };
    }
    return readValType();
  };
  const readLimits = () => {
    const flags = readByte();
    const is64 = (flags & 0x04) !== 0;
    const hasMax = (flags & 0x01) !== 0;
    if (is64) readU64Skip();
    else readU32();
    if (hasMax) {
      if (is64) readU64Skip();
      else readU32();
    }
  };
  const readSubType = (recGroupSize) => {
    let b = readByte();
    let isFinal = true;
    const superTypes = [];
    if (b === 0x50 || b === 0x4f) {
      isFinal = b === 0x4f;
      const supCount = readU32();
      for (let i = 0; i < supCount; i++) superTypes.push(readU32());
      b = readByte();
    }
    if (b === 0x60) {
      const pCount = readU32();
      const params = [];
      for (let i = 0; i < pCount; i++) params.push(readValType());
      const rCount = readU32();
      const results = [];
      for (let i = 0; i < rCount; i++) results.push(readValType());
      return { kind: "func", params, results, isFinal, superTypes, recGroupSize };
    }
    if (b === 0x5f) {
      const fCount = readU32();
      for (let i = 0; i < fCount; i++) {
        readStorageType();
        readByte(); // mutability
      }
      return { kind: "struct", isFinal, superTypes, recGroupSize };
    }
    if (b === 0x5e) {
      const elem = readStorageType();
      const mut = readByte();
      return { kind: "array", elem, mutable: mut !== 0, isFinal, superTypes, recGroupSize };
    }
    throw new Error(`Unsupported Wasm type opcode 0x${b.toString(16)}`);
  };

  const types = [];
  const imports = [];

  while (pos < len) {
    const secId = readByte();
    const secSize = readU32();
    const secEnd = pos + secSize;
    if (secEnd > len) throw new Error("Truncated Wasm section");

    if (secId === 1) {
      const count = readU32();
      for (let i = 0; i < count; i++) {
        if (bytes[pos] === 0x4e) {
          pos++;
          const subCount = readU32();
          for (let j = 0; j < subCount; j++) types.push(readSubType(subCount));
        } else {
          types.push(readSubType(1));
        }
      }
    } else if (secId === 2) {
      const count = readU32();
      for (let i = 0; i < count; i++) {
        const mod = readName();
        const name = readName();
        const desc = readByte();
        if (desc === 0x00) {
          const typeIdx = readU32();
          imports.push({
            module: mod,
            name,
            kind: "function",
            typeIdx,
            funcType: types[typeIdx] || null,
          });
        } else if (desc === 0x01) {
          readValType();
          readLimits();
          imports.push({ module: mod, name, kind: "table" });
        } else if (desc === 0x02) {
          readLimits();
          imports.push({ module: mod, name, kind: "memory" });
        } else if (desc === 0x03) {
          const valType = readValType();
          const mut = readByte();
          imports.push({
            module: mod,
            name,
            kind: "global",
            valType,
            mutable: mut !== 0,
          });
        } else if (desc === 0x04) {
          readByte();
          readU32();
          imports.push({ module: mod, name, kind: "tag" });
        } else {
          throw new Error(`Unknown Wasm import descriptor 0x${desc.toString(16)}`);
        }
      }
    }

    pos = secEnd;
  }

  return { types, imports };
}

function isExternParam(t) {
  return Boolean(t && t.kind === "externref" && t.nullable);
}
function isExternResult(t) {
  return Boolean(t && t.kind === "externref" && !t.nullable);
}
function isI32(t) {
  return Boolean(t && t.kind === "i32");
}
function isCanonicalSingletonFinal(def) {
  return Boolean(
    def &&
      def.isFinal === true &&
      Array.isArray(def.superTypes) &&
      def.superTypes.length === 0 &&
      def.recGroupSize === 1,
  );
}
function isI16ArrayRef(t, types, { requireMutable = false } = {}) {
  if (!t || t.kind !== "ref" || !t.nullable) return false;
  const def = types[t.typeIdx];
  if (!def || def.kind !== "array" || def.elem?.kind !== "i16") return false;
  if (!isCanonicalSingletonFinal(def)) return false;
  if (requireMutable && !def.mutable) return false;
  return true;
}

const JS_STRING_BUILTIN_SIGS = {
  cast: (ft) =>
    ft.params.length === 1 &&
    isExternParam(ft.params[0]) &&
    ft.results.length === 1 &&
    isExternResult(ft.results[0]),
  test: (ft) =>
    ft.params.length === 1 &&
    isExternParam(ft.params[0]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
  fromCharCodeArray: (ft, types) =>
    ft.params.length === 3 &&
    isI16ArrayRef(ft.params[0], types, { requireMutable: true }) &&
    isI32(ft.params[1]) &&
    isI32(ft.params[2]) &&
    ft.results.length === 1 &&
    isExternResult(ft.results[0]),
  intoCharCodeArray: (ft, types) =>
    ft.params.length === 3 &&
    isExternParam(ft.params[0]) &&
    isI16ArrayRef(ft.params[1], types, { requireMutable: true }) &&
    isI32(ft.params[2]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
  fromCharCode: (ft) =>
    ft.params.length === 1 &&
    isI32(ft.params[0]) &&
    ft.results.length === 1 &&
    isExternResult(ft.results[0]),
  fromCodePoint: (ft) =>
    ft.params.length === 1 &&
    isI32(ft.params[0]) &&
    ft.results.length === 1 &&
    isExternResult(ft.results[0]),
  charCodeAt: (ft) =>
    ft.params.length === 2 &&
    isExternParam(ft.params[0]) &&
    isI32(ft.params[1]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
  codePointAt: (ft) =>
    ft.params.length === 2 &&
    isExternParam(ft.params[0]) &&
    isI32(ft.params[1]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
  length: (ft) =>
    ft.params.length === 1 &&
    isExternParam(ft.params[0]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
  concat: (ft) =>
    ft.params.length === 2 &&
    isExternParam(ft.params[0]) &&
    isExternParam(ft.params[1]) &&
    ft.results.length === 1 &&
    isExternResult(ft.results[0]),
  substring: (ft) =>
    ft.params.length === 3 &&
    isExternParam(ft.params[0]) &&
    isI32(ft.params[1]) &&
    isI32(ft.params[2]) &&
    ft.results.length === 1 &&
    isExternResult(ft.results[0]),
  equals: (ft) =>
    ft.params.length === 2 &&
    isExternParam(ft.params[0]) &&
    isExternParam(ft.params[1]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
  compare: (ft) =>
    ft.params.length === 2 &&
    isExternParam(ft.params[0]) &&
    isExternParam(ft.params[1]) &&
    ft.results.length === 1 &&
    isI32(ft.results[0]),
};

function validateJsStringBuiltinsBinary(wasmBytes) {
  const { types, imports } = parseWasmTypesAndImports(wasmBytes);
  const errors = [];
  for (const imp of imports) {
    if (imp.module === "wasm:js/string-constants") {
      if (imp.kind !== "global") {
        errors.push(`${imp.module}.${imp.name} (${imp.kind}: expected immutable externref global)`);
      } else if (imp.mutable || imp.valType?.kind !== "externref") {
        errors.push(
          `${imp.module}.${imp.name} (invalid string-constant global: mutable=${imp.mutable}, type=${imp.valType?.kind})`,
        );
      }
    } else if (imp.module === "wasm:js-string") {
      const checkSig = JS_STRING_BUILTIN_SIGS[imp.name];
      if (imp.kind !== "function" || !checkSig) {
        errors.push(`${imp.module}.${imp.name} (${imp.kind})`);
      } else if (
        !imp.funcType ||
        imp.funcType.kind !== "func" ||
        !isCanonicalSingletonFinal(imp.funcType) ||
        !checkSig(imp.funcType, types)
      ) {
        errors.push(`${imp.module}.${imp.name} (invalid builtin function signature)`);
      }
    }
  }
  return errors;
}

export function readWasmModuleInfo(wasmPath) {
  const wasmBytes = fs.readFileSync(wasmPath);
  const binaryBuiltinErrors = validateJsStringBuiltinsBinary(wasmBytes);
  if (supportsJsStringBuiltins()) {
    // Compile with JS-string builtins enabled and RETHROW real compile errors
    // (e.g. bad builtin signature, non-global/mutable string constant, corrupt
    // binary) — never silently fall back to plain compilation.
    const modWithBuiltins = new WebAssembly.Module(wasmBytes, JS_STRING_BUILTIN_OPTIONS);
    const unresolvedImports = WebAssembly.Module.imports(modWithBuiltins);
    let declaredImports = unresolvedImports;
    try {
      const plainMod = new WebAssembly.Module(wasmBytes);
      declaredImports = WebAssembly.Module.imports(plainMod);
    } catch {
      // Keep unresolvedImports if plain compile isn't applicable.
    }
    return {
      exports: WebAssembly.Module.exports(modWithBuiltins).map((e) => e.name),
      imports: declaredImports,
      unresolvedImports,
      binaryBuiltinErrors,
    };
  }
  const plainMod = new WebAssembly.Module(wasmBytes);
  return {
    exports: WebAssembly.Module.exports(plainMod).map((e) => e.name),
    imports: WebAssembly.Module.imports(plainMod),
    unresolvedImports: null,
    binaryBuiltinErrors,
  };
}

const RESERVED_JS_EXPORTS = new Set([
  ...JS_RESERVED_WORDS,
  "__exports",
  "wasmModule",
  "__instance",
  "WebAssembly",
]);

/** Workerd JS-string builtin import namespaces (auto-satisfied by the runtime). */
const WORKERD_JS_STRING_BUILTINS = new Set(["wasm:js-string", "wasm:js/string-constants"]);

export function renderStandaloneWasmModule(artifact) {
  let info;
  try {
    info = readWasmModuleInfo(artifact);
  } catch (err) {
    throw new Error(
      `[moonflare/vite/wasm] Unable to parse compiled Wasm module "${artifact}": ${err.message}`,
    );
  }

  // A standalone compute module must be pure/self-contained: only the 13 valid
  // `wasm:js-string` builtin functions (`kind === "function"`) and
  // `wasm:js/string-constants` globals (`kind === "global"`) are permitted.
  const unsupportedNamespaces = new Set();
  const invalidBuiltins = [];

  for (const imp of info.imports) {
    if (!WORKERD_JS_STRING_BUILTINS.has(imp.module)) {
      unsupportedNamespaces.add(imp.module);
    } else if (imp.module === "wasm:js-string") {
      if (
        imp.kind !== "function" ||
        !VALID_JS_STRING_BUILTIN_FUNCTIONS.has(imp.name)
      ) {
        invalidBuiltins.push(`${imp.module}.${imp.name} (${imp.kind})`);
      }
    } else if (imp.module === "wasm:js/string-constants") {
      if (imp.kind !== "global") {
        invalidBuiltins.push(`${imp.module}.${imp.name} (${imp.kind})`);
      }
    }
  }

  if (Array.isArray(info.unresolvedImports)) {
    for (const imp of info.unresolvedImports) {
      if (!WORKERD_JS_STRING_BUILTINS.has(imp.module)) {
        unsupportedNamespaces.add(imp.module);
      } else {
        const desc = `${imp.module}.${imp.name} (${imp.kind})`;
        if (!invalidBuiltins.includes(desc)) {
          invalidBuiltins.push(desc);
        }
      }
    }
  }

  if (Array.isArray(info.binaryBuiltinErrors)) {
    for (const desc of info.binaryBuiltinErrors) {
      if (!invalidBuiltins.includes(desc)) {
        invalidBuiltins.push(desc);
      }
    }
  }

  if (unsupportedNamespaces.size > 0) {
    throw new Error(
      `[moonflare/vite/wasm] Standalone Wasm module "${artifact}" imports unsupported ` +
        `host namespaces: ${[...unsupportedNamespaces].join(", ")}. Standalone \`.mbt?wasm\` compute modules ` +
        `must be pure/self-contained (only ${[...WORKERD_JS_STRING_BUILTINS].join(", ")} are ` +
        `allowed). Remove host-binding usage (e.g. \`@bindings.fetch\`, \`@cf_sys.KVNamespace\`, ` +
        `Durable Objects) from the compute package.`,
    );
  }

  if (invalidBuiltins.length > 0) {
    throw new Error(
      `[moonflare/vite/wasm] Standalone Wasm module "${artifact}" imports unsupported ` +
        `builtin imports: ${invalidBuiltins.join(", ")}. Only the 13 standard ` +
        `\`wasm:js-string\` functions and immutable \`wasm:js/string-constants\` globals are allowed.`,
    );
  }

  const lines = [
    `import wasmModule from ${JSON.stringify(`${artifact}?module`)};`,
    // Only workerd JS-string builtin imports are permitted; the runtime
    // satisfies them (no `mf` host table needed for a pure compute module).
    `const __instance = new WebAssembly.Instance(wasmModule);`,
    `const __exports = __instance.exports;`,
  ];
  for (const name of info.exports) {
    if (
      /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) &&
      !RESERVED_JS_EXPORTS.has(name)
    ) {
      lines.push(`export const ${name} = __exports.${name};`);
    }
  }
  lines.push(`export default __exports;`);
  return `${lines.join("\n")}\n`;
}

export function moonflareWasm(options = {}) {
  const target = resolveWasmTarget(options);
  const computeTarget =
    options.computeTarget !== undefined && options.computeTarget !== null
      ? resolveWasmTarget({ target: options.computeTarget })
      : "wasm-gc";
  const explicitDurableObjects = Array.isArray(options.durableObjects)
    ? options.durableObjects.map((s) => String(s).trim()).filter(Boolean)
    : [];
  const addServerTiming = Boolean(options.addServerTiming);
  const wasmOpt = options.wasmOpt !== false;
  const minify = options.minify !== false;
  const release = options.release !== false;
  const generateTypes = Boolean(options.generateTypes);

  const entryIds = new Set();
  const ownedWatchFiles = new Set();
  const ownedPkgDirs = new Set();

  return {
    name: "moonflare:wasm",
    enforce: "pre",

    config(userConfig, { command }) {
      const result = {};
      if (command === "build" && minify) {
        result.environments = {
          ssr: {
            build: {
              minify: true,
            },
          },
        };
      }
      return applyServerWatchConfig(result, userConfig);
    },

    async load(id) {
      const qIdx = id.indexOf("?");
      const cleanId = qIdx >= 0 ? id.slice(0, qIdx) : id;
      const query = qIdx >= 0 ? id.slice(qIdx + 1) : "";
      const params = new URLSearchParams(query);
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

      const pkgDir = path.dirname(cleanId);
      ownedPkgDirs.add(path.resolve(pkgDir));
      const watched = new Set();
      const watch = (p) => {
        if (p && !watched.has(p) && fs.existsSync(p)) {
          watched.add(p);
          ownedWatchFiles.add(path.resolve(p));
          this.addWatchFile(p);
        }
      };

      for (const file of listMoonbitSources(pkgDir)) {
        watch(file);
      }
      for (const manifest of ["moon.pkg", "moon.mod", "moon.mod.json"]) {
        watch(path.join(pkgDir, manifest));
      }
      const ancestorRoot = findDirUp(pkgDir, ["moon.mod", "moon.mod.json"]);
      for (const manifest of ["moon.mod", "moon.mod.json"]) {
        watch(path.join(ancestorRoot, manifest));
      }
      const buildRoot = findBuildRoot(pkgDir);
      watch(path.join(buildRoot, "moon.work"));
      const cfgPath = findCloudflareConfig(pkgDir);
      watch(cfgPath);

      // Standalone `?wasm` compute import: compile the package directly and
      // re-export its Wasm exports, no worker wrapper. Handled BEFORE Worker
      // discovery / wrapper generation / type generation.
      if (params.has("wasm")) {
        const result = compileMoonbitPackage({
          pkgDir,
          target: computeTarget,
          release,
          wasmOpt,
          computeMode: true,
        });
        entryIds.add(id); // track the full resolved id (with query)
        for (const extraFile of result.watchFiles) {
          watch(extraFile);
          const extraBase = path.basename(extraFile);
          if (
            extraFile.endsWith(".mbt") ||
            extraFile.endsWith(".mbti") ||
            extraBase === "moon.pkg"
          ) {
            ownedPkgDirs.add(path.dirname(path.resolve(extraFile)));
          }
        }
        return renderStandaloneWasmModule(result.artifact);
      }

      entryIds.add(cleanId);
      const workerConfig = cfgPath
        ? await loadCloudflareWorkerConfig(cfgPath)
        : null;
      for (const dep of workerConfig?.dependencies || []) watch(dep);

      const result = await withModuleBuildLock(buildRoot, async () => {
        if (generateTypes) {
          await generateMoonflareTypes({
            pkgDir,
            target,
            config: workerConfig,
            configPath: cfgPath,
          });
        }
        return compileMoonbitPackage({
          pkgDir,
          target,
          release,
          wasmOpt,
        });
      });
      for (const extraFile of result.watchFiles) {
        watch(extraFile);
        const extraBase = path.basename(extraFile);
        if (
          extraFile.endsWith(".mbt") ||
          extraFile.endsWith(".mbti") ||
          extraBase === "moon.pkg"
        ) {
          ownedPkgDirs.add(path.dirname(path.resolve(extraFile)));
        }
      }

      const { doSpecs, svcSpecs, workflowSpecs } = buildClassSpecs({
        durableObjects: result.durableObjects,
        serviceEntrypoints: result.serviceEntrypoints,
        workflows: result.workflows,
        explicitDurableObjects,
      });
      validateJsIdentifiers(doSpecs, "Durable Object");
      validateJsIdentifiers(svcSpecs, "WorkerEntrypoint");
      validateJsIdentifiers(workflowSpecs, "WorkflowEntrypoint");

      const allDoNames = Array.from(doSpecs.keys());
      const allSvcNames = Array.from(svcSpecs.keys());
      const allWorkflowNames = Array.from(workflowSpecs.keys());
      await validateCloudflareDurableObjectExports({
        pkgDir,
        config: workerConfig,
        configPath: cfgPath,
        allDoNames,
        serviceEntrypointNames: allSvcNames,
        workflowNames: allWorkflowNames,
      });

      const bindingGroups = detectUsedBindings(result.artifact, {
        durableObjects: allDoNames,
      });
      const streamRequestBody = bindingGroups.includes("stream");

      const wasmInfo = readWasmModuleInfo(result.artifact);
      const usesCfSys = wasmInfo.imports.some((imp) => imp.module === "cf_sys");
      const usesCoreTrace =
        !usesCfSys &&
        wasmInfo.imports.some(
          (imp) =>
            imp.module === "wasm:js/string-constants" &&
            imp.name === "core.trace_route",
        );

      const lines = [];
      if (usesCfSys || usesCoreTrace) {
        lines.push(`import * as __mf_cf_workers from "cloudflare:workers";`);
        lines.push(`globalThis.__mf_cf_workers = __mf_cf_workers;`);
      }
      if (usesCfSys) {
        lines.push(
          `import { createCfSysImports as __mf_createCfSysImports } from ${JSON.stringify(
            path.join(RUNTIME_JS_DIR, "cf-sys-bridge.generated.mjs"),
          )};`,
        );
      }
      if (allDoNames.length > 0) {
        lines.push(`import { DurableObject as __mf_DurableObject } from "cloudflare:workers";`);
      }
      if (allSvcNames.length > 0) {
        lines.push(`import { WorkerEntrypoint as __mf_WorkerEntrypoint } from "cloudflare:workers";`);
      }
      if (allWorkflowNames.length > 0) {
        lines.push(`import { WorkflowEntrypoint as __mf_WorkflowEntrypoint } from "cloudflare:workers";`);
      }
      lines.push(`import __mf_wasmMod from ${JSON.stringify(`${result.artifact}?module`)};`);
      lines.push(
        `import { createWasmEngineWith as __mf_createWasmEngineWith } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "wasm-engine.mjs"),
        )};`,
      );
      lines.push(...generateDispatcherCode(RUNTIME_JS_DIR, bindingGroups));
      lines.push(
        `import { createWorker as __mf_createWorker, createDurableObjectClass as __mf_createDurableObjectClass, createWorkerEntrypointClass as __mf_createWorkerEntrypointClass, createWorkflowEntrypointClass as __mf_createWorkflowEntrypointClass } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "shim.mjs"),
        )};`,
      );
      lines.push(
        usesCfSys
          ? `const __mf_engine = __mf_createWasmEngineWith(__mf_wasmMod, __mf_hostDispatch, { cfSysFactory: __mf_createCfSysImports, cfWorkers: __mf_cf_workers });`
          : `const __mf_engine = __mf_createWasmEngineWith(__mf_wasmMod, __mf_hostDispatch);`,
      );
      lines.push(
        `export default __mf_createWorker({ engine: __mf_engine, addServerTiming: ${
          addServerTiming ? "true" : "false"
        }, streamRequestBody: ${streamRequestBody ? "true" : "false"} });`,
      );
      for (const [name, spec] of doSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createDurableObjectClass(${JSON.stringify(
            name,
          )}, () => __mf_engine, { baseClass: __mf_DurableObject, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasWebSocket: ${spec.hasWebSocket ? "true" : "false"} });`,
        );
      }
      for (const [name, spec] of svcSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createWorkerEntrypointClass(${JSON.stringify(
            name,
          )}, () => __mf_engine, { baseClass: __mf_WorkerEntrypoint, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasFetch: ${spec.hasFetch ? "true" : "false"} });`,
        );
      }
      for (const [name] of workflowSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createWorkflowEntrypointClass(${JSON.stringify(
            name,
          )}, () => __mf_engine, { baseClass: __mf_WorkflowEntrypoint });`,
        );
      }
      return `${lines.join("\n")}\n`;
    },

    handleHotUpdate({ file, server }) {
      if (isWrapperGeneratedPath(file)) return [];
      const base = path.basename(file);
      const resolvedFile = path.resolve(file);
      const isOwned =
        ownedWatchFiles.has(resolvedFile) ||
        ownedPkgDirs.has(path.dirname(resolvedFile));
      if (!isOwned) {
        return undefined;
      }
      const isWatchableSource =
        file.endsWith(".mbt") ||
        file.endsWith(".mbti") ||
        base === "moon.pkg" ||
        base === "moon.mod" ||
        base === "moon.mod.json" ||
        base === "moon.work" ||
        /^cloudflare\.config\.(ts|mts|js|mjs|cjs)$/.test(base);
      if (!isWatchableSource && !ownedWatchFiles.has(resolvedFile)) {
        return undefined;
      }
      for (const entryId of entryIds) {
        if (server.environments) {
          for (const env of Object.values(server.environments)) {
            const mod = env.moduleGraph?.getModuleById(entryId);
            if (mod) env.moduleGraph.invalidateModule(mod);
          }
        }
        const rootMod = server.moduleGraph?.getModuleById(entryId);
        if (rootMod) server.moduleGraph.invalidateModule(rootMod);
      }
      server.ws.send({ type: "full-reload" });
      return [];
    },
  };
}

export default moonflareWasm;
