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
import {
  JS_RESERVED_WORDS,
  RUNTIME_JS_DIR,
  applyServerWatchConfig,
  buildClassSpecs,
  compileMoonbitPackage,
  findCloudflareConfig,
  findDirUp,
  isWrapperGeneratedPath,
  listMoonbitSources,
  resolveWasmTarget,
  validateJsIdentifiers,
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

export function readWasmModuleInfo(wasmPath) {
  const wasmBytes = fs.readFileSync(wasmPath);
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
    };
  }
  const plainMod = new WebAssembly.Module(wasmBytes);
  return {
    exports: WebAssembly.Module.exports(plainMod).map((e) => e.name),
    imports: WebAssembly.Module.imports(plainMod),
    unresolvedImports: null,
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

  if (unsupportedNamespaces.size > 0) {
    throw new Error(
      `[moonflare/vite/wasm] Standalone Wasm module "${artifact}" imports unsupported ` +
        `host namespaces: ${[...unsupportedNamespaces].join(", ")}. Standalone \`.mbt?wasm\` compute modules ` +
        `must be pure/self-contained (only ${[...WORKERD_JS_STRING_BUILTINS].join(", ")} are ` +
        `allowed). Remove host-binding usage (e.g. \`@bindings.fetch\`, \`@bindings.kv\`, ` +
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
  const explicitDurableObjects = Array.isArray(options.durableObjects)
    ? options.durableObjects.map((s) => String(s).trim()).filter(Boolean)
    : [];
  const addServerTiming = Boolean(options.addServerTiming);
  const wasmOpt = options.wasmOpt !== false;
  const minify = options.minify !== false;
  const release = options.release !== false;
  const generateTypes = Boolean(options.generateTypes);

  const entryIds = new Set();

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

    load(id) {
      const qIdx = id.indexOf("?");
      const cleanId = qIdx >= 0 ? id.slice(0, qIdx) : id;
      const query = qIdx >= 0 ? id.slice(qIdx + 1) : "";
      const params = new URLSearchParams(query);
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

      const pkgDir = path.dirname(cleanId);
      const watched = new Set();
      const watch = (p) => {
        if (p && !watched.has(p) && fs.existsSync(p)) {
          watched.add(p);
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
      watch(findCloudflareConfig(pkgDir));

      // Standalone `?wasm` compute import: compile the package directly and
      // re-export its Wasm exports, no worker wrapper. Handled BEFORE Worker
      // discovery / wrapper generation / type generation.
      if (params.has("wasm")) {
        const computeTarget = target === "wasm" ? "wasm" : "wasm-gc";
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
        }
        return renderStandaloneWasmModule(result.artifact);
      }

      entryIds.add(cleanId);

      if (generateTypes) {
        generateMoonflareTypes({ pkgDir, target });
      }

      const result = compileMoonbitPackage({
        pkgDir,
        target,
        release,
        wasmOpt,
      });
      for (const extraFile of result.watchFiles) {
        watch(extraFile);
      }

      const { doSpecs, svcSpecs } = buildClassSpecs({
        durableObjects: result.durableObjects,
        serviceEntrypoints: result.serviceEntrypoints,
        explicitDurableObjects,
      });
      validateJsIdentifiers(doSpecs, "Durable Object");
      validateJsIdentifiers(svcSpecs, "WorkerEntrypoint");

      const allDoNames = Array.from(doSpecs.keys());
      const allSvcNames = Array.from(svcSpecs.keys());
      validateCloudflareDurableObjectExports({
        pkgDir,
        allDoNames,
        serviceEntrypointNames: allSvcNames,
      });

      const bindingGroups = detectUsedBindings(result.artifact, {
        durableObjects: allDoNames,
      });
      const streamRequestBody = bindingGroups.includes("stream");

      const lines = [];
      if (allDoNames.length > 0) {
        lines.push(`import { DurableObject } from "cloudflare:workers";`);
      }
      if (allSvcNames.length > 0) {
        lines.push(`import { WorkerEntrypoint } from "cloudflare:workers";`);
      }
      lines.push(`import wasmMod from ${JSON.stringify(`${result.artifact}?module`)};`);
      lines.push(
        `import { createWasmEngineWith } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "wasm-engine.mjs"),
        )};`,
      );
      lines.push(...generateDispatcherCode(RUNTIME_JS_DIR, bindingGroups));
      lines.push(
        `import { createWorker, createDurableObjectClass, createWorkerEntrypointClass } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "shim.mjs"),
        )};`,
      );
      lines.push(`const engine = createWasmEngineWith(wasmMod, hostDispatch);`);
      lines.push(
        `export default createWorker({ engine, addServerTiming: ${
          addServerTiming ? "true" : "false"
        }, streamRequestBody: ${streamRequestBody ? "true" : "false"} });`,
      );
      for (const [name, spec] of doSpecs.entries()) {
        lines.push(
          `export const ${name} = createDurableObjectClass(${JSON.stringify(
            name,
          )}, () => engine, { baseClass: DurableObject, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasWebSocket: ${spec.hasWebSocket ? "true" : "false"} });`,
        );
      }
      for (const [name, spec] of svcSpecs.entries()) {
        lines.push(
          `export const ${name} = createWorkerEntrypointClass(${JSON.stringify(
            name,
          )}, () => engine, { baseClass: WorkerEntrypoint, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )} });`,
        );
      }
      return `${lines.join("\n")}\n`;
    },

    handleHotUpdate({ file, server }) {
      if (isWrapperGeneratedPath(file)) return [];
      const base = path.basename(file);
      if (
        !file.endsWith(".mbt") &&
        !file.endsWith(".mbti") &&
        base !== "moon.pkg" &&
        base !== "moon.mod" &&
        base !== "moon.mod.json" &&
        !/^cloudflare\.config\.(ts|mts|js|mjs|cjs)$/.test(base)
      ) {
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
