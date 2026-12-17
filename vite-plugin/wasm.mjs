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
  RUNTIME_JS_DIR,
  applyServerWatchConfig,
  buildClassSpecs,
  compileMoonbitPackage,
  isWrapperGeneratedPath,
  listMoonbitSources,
  resolveWasmTarget,
  validateJsIdentifiers,
} from "./shared.mjs";
import { generateMoonflareTypes } from "./codegen.mjs";
import { validateCloudflareDurableObjectExports } from "./durable-objects.mjs";
import { detectUsedBindings, generateDispatcherCode } from "./optimize.mjs";

export function readWasmModuleInfo(wasmPath) {
  const wasmBytes = fs.readFileSync(wasmPath);
  let mod;
  try {
    mod = new WebAssembly.Module(wasmBytes, {
      builtins: ["js-string"],
      importedStringConstants: "wasm:js/string-constants",
    });
  } catch {
    // Older engines without JS-string builtin support: plain compile. The
    // `wasm:js-string` / `wasm:js/string-constants` imports are still
    // recognized as valid workerd builtins downstream.
    mod = new WebAssembly.Module(wasmBytes);
  }
  return {
    exports: WebAssembly.Module.exports(mod).map((e) => e.name),
    imports: WebAssembly.Module.imports(mod),
  };
}

const RESERVED_JS_EXPORTS = new Set([
  "default", "class", "function", "var", "let", "const", "import", "export",
  "return", "if", "else", "for", "while", "switch", "case", "break",
  "continue", "new", "delete", "typeof", "instanceof", "in", "of", "this",
  "super", "null", "undefined", "true", "false", "void", "yield", "await",
  "async", "static", "get", "set", "do", "try", "catch", "finally", "throw",
  "with", "debugger", "enum", "implements", "interface", "package", "private",
  "protected", "public",
  "arguments", "eval", "__exports",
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
  const importNamespaces = new Set(info.imports.map((i) => i.module));
  // A standalone compute module must be pure/self-contained: only the workerd
  // JS-string builtins are permitted. Any host binding import (`mf`, `spectest`,
  // …) means the package depends on the MoonFlare host shim and must NOT be
  // re-exported as a bare `.mbt?wasm` module.
  const unsupported = [...importNamespaces].filter(
    (ns) => !WORKERD_JS_STRING_BUILTINS.has(ns),
  );
  if (unsupported.length > 0) {
    throw new Error(
      `[moonflare/vite/wasm] Standalone Wasm module "${artifact}" imports unsupported ` +
        `host namespaces: ${unsupported.join(", ")}. Standalone \`.mbt?wasm\` compute modules ` +
        `must be pure/self-contained (only ${[...WORKERD_JS_STRING_BUILTINS].join(", ")} are ` +
        `allowed). Remove host-binding usage (e.g. \`@bindings.fetch\`, \`@bindings.kv\`, ` +
        `Durable Objects) from the compute package.`,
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

      for (const file of listMoonbitSources(pkgDir)) {
        this.addWatchFile(file);
      }
      for (const manifest of ["moon.pkg", "moon.mod", "moon.mod.json"]) {
        const p = path.join(pkgDir, manifest);
        if (fs.existsSync(p)) this.addWatchFile(p);
      }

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
          this.addWatchFile(extraFile);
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
        this.addWatchFile(extraFile);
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
