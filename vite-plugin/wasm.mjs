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
  buildClassSpecs,
  compileMoonbitPackage,
  listMoonbitSources,
  resolveWasmTarget,
  validateJsIdentifiers,
} from "./shared.mjs";
import { generateMoonflareTypes } from "./codegen.mjs";
import { validateCloudflareDurableObjectExports } from "./durable-objects.mjs";
import { detectUsedBindings, generateDispatcherCode } from "./optimize.mjs";

function readWasmExports(wasmPath) {
  try {
    const mod = new WebAssembly.Module(fs.readFileSync(wasmPath));
    return WebAssembly.Module.exports(mod).map((e) => e.name);
  } catch {
    return [];
  }
}

function renderStandaloneWasmModule(artifact) {
  const exportNames = readWasmExports(artifact);
  const lines = [
    `import wasmModule from ${JSON.stringify(`${artifact}?module`)};`,
    `const __mf = { mf: {} };`,
    `const __instance = new WebAssembly.Instance(wasmModule, __mf);`,
    `const __exports = __instance.exports;`,
  ];
  for (const name of exportNames) {
    if (/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)) {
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

    config(_userConfig, { command }) {
      if (command === "build" && minify) {
        return {
          environments: {
            ssr: {
              build: {
                minify: true,
              },
            },
          },
        };
      }
      return undefined;
    },

    load(id) {
      const query = (id.split("?")[1] || "").toLowerCase();
      const cleanId = id.split("?")[0];
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

      const pkgDir = path.dirname(cleanId);

      for (const file of listMoonbitSources(pkgDir)) {
        this.addWatchFile(file);
      }
      for (const manifest of ["moon.pkg", "moon.mod", "moon.mod.json"]) {
        const p = path.join(pkgDir, manifest);
        if (fs.existsSync(p)) this.addWatchFile(p);
      }

      if (generateTypes) {
        generateMoonflareTypes({ pkgDir });
      }

      // Standalone `?wasm` compute import: compile the package directly and
      // re-export its Wasm exports, no worker wrapper.
      if (query.includes("wasm")) {
        const computeTarget =
          target === "wasm" ? "wasm" : "wasm-gc";
        const result = compileMoonbitPackage({
          pkgDir,
          target: computeTarget,
          release,
          wasmOpt,
          allowCompute: true,
        });
        for (const extraFile of result.watchFiles) {
          this.addWatchFile(extraFile);
        }
        return renderStandaloneWasmModule(result.artifact);
      }

      entryIds.add(cleanId);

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
      if (
        !file.endsWith(".mbt") &&
        path.basename(file) !== "moon.pkg" &&
        path.basename(file) !== "moon.mod"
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
