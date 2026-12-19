/**
 * `moonflare/vite/wasm` — dedicated WasmGC MoonFlare Vite plugin.
 *
 * Compiles MoonBit `.mbt` Cloudflare Workers to `--target wasm-gc`,
 * optimizes with Binaryen `wasm-opt -Oz`, tree-shakes host dispatchers,
 * and emits the Wasm engine + shim entrypoint from `runtime-js`.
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
  resolveWasmTarget,
  validateJsIdentifiers,
  withModuleBuildLock,
} from "./shared.mjs";
import { generateMoonflareTypes } from "./codegen.mjs";
import { validateCloudflareDurableObjectExports } from "./durable-objects.mjs";
import { detectUsedBindings, generateDispatcherCode } from "./optimize.mjs";

export function readWasmImports(wasmPath) {
  const mod = new WebAssembly.Module(fs.readFileSync(wasmPath));
  return WebAssembly.Module.imports(mod);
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

      entryIds.add(cleanId);
      const workerConfig = cfgPath
        ? await loadCloudflareWorkerConfig(cfgPath)
        : null;
      for (const dep of workerConfig?.dependencies || []) watch(dep);

      const result = await withModuleBuildLock(buildRoot, async () => {
        if (cfgPath) {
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

      const { doSpecs, svcSpecs, workflowSpecs, pipelineSpecs } = buildClassSpecs({
        durableObjects: result.durableObjects,
        serviceEntrypoints: result.serviceEntrypoints,
        workflows: result.workflows,
        pipelineEntrypoints: result.pipelineEntrypoints,
        explicitDurableObjects,
      });
      validateJsIdentifiers(doSpecs, "Durable Object");
      validateJsIdentifiers(svcSpecs, "WorkerEntrypoint");
      validateJsIdentifiers(workflowSpecs, "WorkflowEntrypoint");
      validateJsIdentifiers(pipelineSpecs, "PipelineTransformationEntrypoint");

      const allDoNames = Array.from(doSpecs.keys());
      const allSvcNames = Array.from(svcSpecs.keys());
      const allWorkflowNames = Array.from(workflowSpecs.keys());
      const allPipelineNames = Array.from(pipelineSpecs.keys());
      await validateCloudflareDurableObjectExports({
        pkgDir,
        config: workerConfig,
        configPath: cfgPath,
        allDoNames,
        serviceEntrypointNames: allSvcNames,
        workflowNames: allWorkflowNames,
        pipelineEntrypointNames: allPipelineNames,
      });

      const bindingGroups = detectUsedBindings(result.artifact, {
        durableObjects: allDoNames,
      });
      const streamRequestBody = bindingGroups.includes("stream");

      const wasmImports = readWasmImports(result.artifact);
      const usesCfSys = wasmImports.some((imp) => imp.module === "cf_sys");
      const usesCfEmail = wasmImports.some(
        (imp) => imp.module === "cf_sys" && imp.name.startsWith("EmailMessage_ctor_"),
      );
      const usesCoreTrace =
        !usesCfSys &&
        wasmImports.some(
          (imp) =>
            imp.module === "wasm:js/string-constants" &&
            imp.name === "core.trace_route",
        );
      const usesGlobalWaitUntil =
        !usesCfSys &&
        wasmImports.some(
          (imp) =>
            imp.module === "wasm:js/string-constants" &&
            imp.name === "ctx.wait_until_global_start",
        );
      const usesCfWorkers = usesCfSys || usesCoreTrace || usesGlobalWaitUntil;
      const usesRetryable = Array.from(doSpecs.values()).some(
        (spec) => spec.retryableMethods && spec.retryableMethods.length > 0,
      );

      const lines = [];
      if (usesCfWorkers) {
        lines.push(`import * as __mf_cf_workers from "cloudflare:workers";`);
        lines.push(`globalThis.__mf_cf_workers = __mf_cf_workers;`);
      }
      if (usesCfEmail) {
        lines.push(`import * as __mf_cf_email from "cloudflare:email";`);
        lines.push(`globalThis.__mf_cf_email = __mf_cf_email;`);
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
      if (usesRetryable) {
        lines.push(`import { retryable as __mf_retryable } from "cloudflare:durable-objects";`);
      }
      if (allSvcNames.length > 0) {
        lines.push(`import { WorkerEntrypoint as __mf_WorkerEntrypoint } from "cloudflare:workers";`);
      }
      if (allWorkflowNames.length > 0) {
        lines.push(`import { WorkflowEntrypoint as __mf_WorkflowEntrypoint } from "cloudflare:workers";`);
        lines.push(`import { NonRetryableError as __mf_NonRetryableError } from "cloudflare:workflows";`);
        lines.push(`globalThis.__mf_NonRetryableError = __mf_NonRetryableError;`);
      }
      if (allPipelineNames.length > 0) {
        lines.push(`import { PipelineTransformationEntrypoint as __mf_PipelineTransformationEntrypoint } from "cloudflare:pipelines";`);
      }
      lines.push(`import __mf_wasmMod from ${JSON.stringify(`${result.artifact}?module`)};`);
      lines.push(
        `import { createWasmEngineWith as __mf_createWasmEngineWith } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "wasm-engine.mjs"),
        )};`,
      );
      lines.push(...generateDispatcherCode(RUNTIME_JS_DIR, bindingGroups));
      const shimImports = [
        "createWorker as __mf_createWorker",
        "createDurableObjectClass as __mf_createDurableObjectClass",
        "createWorkerEntrypointClass as __mf_createWorkerEntrypointClass",
        "createWorkflowEntrypointClass as __mf_createWorkflowEntrypointClass",
      ];
      if (allPipelineNames.length > 0) {
        shimImports.push(
          "createPipelineTransformationEntrypointClass as __mf_createPipelineTransformationEntrypointClass",
        );
      }
      lines.push(
        `import { ${shimImports.join(", ")} } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "shim.mjs"),
        )};`,
      );
      const engineOpts = [];
      if (usesCfSys) engineOpts.push(`cfSysFactory: __mf_createCfSysImports`);
      if (usesCfWorkers) engineOpts.push(`cfWorkers: __mf_cf_workers`);
      if (usesCfEmail) engineOpts.push(`cfEmail: __mf_cf_email`);
      lines.push(
        engineOpts.length > 0
          ? `const __mf_engine = __mf_createWasmEngineWith(__mf_wasmMod, __mf_hostDispatch, { ${engineOpts.join(", ")} });`
          : `const __mf_engine = __mf_createWasmEngineWith(__mf_wasmMod, __mf_hostDispatch);`,
      );
      lines.push(
        `export default __mf_createWorker({ engine: __mf_engine, addServerTiming: ${
          addServerTiming ? "true" : "false"
        }, streamRequestBody: ${streamRequestBody ? "true" : "false"} });`,
      );
      for (const [name, spec] of doSpecs.entries()) {
        const retryablePart =
          spec.retryableMethods && spec.retryableMethods.length > 0
            ? `, retryable: __mf_retryable, retryableMethods: ${JSON.stringify(spec.retryableMethods)}`
            : "";
        lines.push(
          `export const ${name} = __mf_createDurableObjectClass(${JSON.stringify(
            name,
          )}, () => __mf_engine, { baseClass: __mf_DurableObject, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasWebSocket: ${spec.hasWebSocket ? "true" : "false"}${retryablePart} });`,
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
          )}, () => __mf_engine, { baseClass: __mf_WorkflowEntrypoint, NonRetryableError: __mf_NonRetryableError });`,
        );
      }
      for (const [name] of pipelineSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createPipelineTransformationEntrypointClass(${JSON.stringify(
            name,
          )}, () => __mf_engine, { baseClass: __mf_PipelineTransformationEntrypoint });`,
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
