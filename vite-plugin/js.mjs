/**
 * `moonflare/vite/js` — dedicated native-JS MoonFlare Vite plugin.
 *
 * Compiles MoonBit `.mbt` Cloudflare Workers exclusively to `--target js`
 * (zero Wasm toolchain, zero `wasm-opt`), emitting the zero-overhead native V8
 * interop entrypoint from `runtime-js/native-js-worker.mjs`.
 */

import fs from "node:fs";
import path from "node:path";
import {
  RUNTIME_JS_DIR,
  applyServerWatchConfig,
  buildClassSpecs,
  compileMoonbitPackage,
  findCloudflareConfig,
  findDirUp,
  isWrapperGeneratedPath,
  listMoonbitSources,
  validateJsIdentifiers,
} from "./shared.mjs";
import { generateMoonflareTypes } from "./codegen.mjs";
import { validateCloudflareDurableObjectExports } from "./durable-objects.mjs";

export function moonflareJs(options = {}) {
  const target = "js"; // moonflareJs compiles exclusively to `--target js`
  const explicitDurableObjects = Array.isArray(options.durableObjects)
    ? options.durableObjects.map((s) => String(s).trim()).filter(Boolean)
    : [];
  const addServerTiming = Boolean(options.addServerTiming);
  const minify = options.minify !== false;
  const release = options.release !== false;
  const generateTypes = Boolean(options.generateTypes);

  const entryIds = new Set();

  return {
    name: "moonflare:js",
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
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

      // `moonflareJs` must never steal a `.mbt?wasm` import from `moonflareWasm`.
      if (new URLSearchParams(query).has("wasm")) return null;

      entryIds.add(cleanId);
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

      if (generateTypes) {
        generateMoonflareTypes({ pkgDir, target });
      }

      const result = compileMoonbitPackage({ pkgDir, target, release, wasmOpt: false });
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

      const lines = [];
      if (allDoNames.length > 0) {
        lines.push(`import { DurableObject } from "cloudflare:workers";`);
      }
      if (allSvcNames.length > 0) {
        lines.push(`import { WorkerEntrypoint } from "cloudflare:workers";`);
      }
      lines.push(`import { mf_init } from ${JSON.stringify(result.artifact)};`);
      lines.push(
        `import { initNativeJsHandlers, createNativeJsWorker, createNativeDurableObjectClass, createNativeWorkerEntrypointClass } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "native-js-worker.mjs"),
        )};`,
      );
      lines.push(`const getHandlers = initNativeJsHandlers(mf_init);`);
      lines.push(
        `export default createNativeJsWorker(getHandlers, { addServerTiming: ${
          addServerTiming ? "true" : "false"
        } });`,
      );
      for (const [name, spec] of doSpecs.entries()) {
        lines.push(
          `export const ${name} = createNativeDurableObjectClass(${JSON.stringify(
            name,
          )}, getHandlers, { baseClass: DurableObject, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasWebSocket: ${spec.hasWebSocket ? "true" : "false"} });`,
        );
      }
      for (const [name, spec] of svcSpecs.entries()) {
        lines.push(
          `export const ${name} = createNativeWorkerEntrypointClass(${JSON.stringify(
            name,
          )}, getHandlers, { baseClass: WorkerEntrypoint, rpcMethods: ${JSON.stringify(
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

export default moonflareJs;
