/**
 * `moonflare/vite/js` — dedicated native-JS MoonFlare Vite plugin.
 *
 * Compiles MoonBit `.mbt` Cloudflare Workers exclusively to `--target js`
 * (zero Wasm toolchain, zero `wasm-opt`), emitting the zero-overhead native V8
 * interop entrypoint from `runtime-js/native-js-worker.mjs`.
 */

import fs from "node:fs";
import path from "node:path";
import { loadCloudflareWorkerConfig } from "./config-loader.mjs";
import {
  RUNTIME_JS_DIR,
  applyServerWatchConfig,
  buildClassSpecs,
  compileMoonbitPackage,
  findBuildRoot,
  findCloudflareConfig,
  findDirUp,
  isWrapperGeneratedPath,
  listMoonbitSources,
  validateJsIdentifiers,
  withModuleBuildLock,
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
  const ownedWatchFiles = new Set();
  const ownedPkgDirs = new Set();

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

    async load(id) {
      const qIdx = id.indexOf("?");
      const cleanId = qIdx >= 0 ? id.slice(0, qIdx) : id;
      const query = qIdx >= 0 ? id.slice(qIdx + 1) : "";
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

      // `moonflareJs` must never steal a `.mbt?wasm` import from `moonflareWasm`.
      if (new URLSearchParams(query).has("wasm")) return null;

      entryIds.add(cleanId);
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
        return compileMoonbitPackage({ pkgDir, target, release, wasmOpt: false });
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

      const artifactSrc = fs.readFileSync(result.artifact, "utf8");
      const usesCfWorkers = artifactSrc.includes("__mf_cf_workers");

      const lines = [];
      if (usesCfWorkers) {
        lines.push(`import * as __mf_cf_workers from "cloudflare:workers";`);
        lines.push(`globalThis.__mf_cf_workers = __mf_cf_workers;`);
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
      lines.push(`import { mf_init as __mf_init } from ${JSON.stringify(result.artifact)};`);
      lines.push(
        `import { initNativeJsHandlers as __mf_initNativeJsHandlers, createNativeJsWorker as __mf_createNativeJsWorker, createNativeDurableObjectClass as __mf_createNativeDurableObjectClass, createNativeWorkerEntrypointClass as __mf_createNativeWorkerEntrypointClass, createNativeWorkflowEntrypointClass as __mf_createNativeWorkflowEntrypointClass } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "native-js-worker.mjs"),
        )};`,
      );
      lines.push(`const __mf_getHandlers = __mf_initNativeJsHandlers(__mf_init);`);
      lines.push(
        `export default __mf_createNativeJsWorker(__mf_getHandlers, { addServerTiming: ${
          addServerTiming ? "true" : "false"
        } });`,
      );
      for (const [name, spec] of doSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createNativeDurableObjectClass(${JSON.stringify(
            name,
          )}, __mf_getHandlers, { baseClass: __mf_DurableObject, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasWebSocket: ${spec.hasWebSocket ? "true" : "false"} });`,
        );
      }
      for (const [name, spec] of svcSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createNativeWorkerEntrypointClass(${JSON.stringify(
            name,
          )}, __mf_getHandlers, { baseClass: __mf_WorkerEntrypoint, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasFetch: ${spec.hasFetch ? "true" : "false"} });`,
        );
      }
      for (const [name] of workflowSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createNativeWorkflowEntrypointClass(${JSON.stringify(
            name,
          )}, __mf_getHandlers, { baseClass: __mf_WorkflowEntrypoint });`,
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
        // Leave unrelated `.mbt` packages (e.g. a sibling `.mbt?wasm` compute
        // package owned by `moonflareWasm`) for downstream plugins to handle.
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

export default moonflareJs;
