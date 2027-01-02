/**
 * `moonflare/vite` — Moonflare Vite plugin.
 *
 * Compiles MoonBit `.mbt` Cloudflare Workers to `--target js`, emitting the
 * zero-overhead native V8 interop entrypoint from `runtime-js/native-js-worker.mjs`.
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
import { validateCloudflareConfigExports } from "./durable-objects.mjs";
import { normalizeLintMode, runBuildLints } from "./lint.mjs";

export function moonflare(options = {}) {
  const target = "js"; // moonflare compiles exclusively to `--target js`
  const minify = options.minify !== false;
  const release = options.release !== false;
  const sourcemap = options.sourcemap !== false;
  const denyWarn = options.denyWarn === true;
  const codegen = options.codegen;
  const lintMode = normalizeLintMode(options.lint);

  const entryIds = new Set();
  const ownedWatchFiles = new Set();
  const ownedPkgDirs = new Set();
  const compiledArtifacts = new Set();
  let isBuild = false;
  let userBuildSourcemap = undefined;
  let userEnvBuildSourcemaps = {};

  return {
    name: "moonflare",
    enforce: "pre",

    config(userConfig, { command }) {
      isBuild = command === "build";
      userBuildSourcemap = userConfig?.build?.sourcemap;
      userEnvBuildSourcemaps = {};
      if (
        userConfig?.environments &&
        typeof userConfig.environments === "object"
      ) {
        for (const [envName, envCfg] of Object.entries(
          userConfig.environments,
        )) {
          if (envCfg?.build?.sourcemap !== undefined) {
            userEnvBuildSourcemaps[envName] = envCfg.build.sourcemap;
          }
        }
      }

      const result = {
        resolve: {
          builtins: ["cloudflare:pipelines"],
        },
      };
      if (command === "build") {
        const ssrBuild = {};
        if (minify) ssrBuild.minify = true;
        if (
          sourcemap &&
          userBuildSourcemap === undefined &&
          userEnvBuildSourcemaps.ssr === undefined
        ) {
          ssrBuild.sourcemap = true;
        }
        if (Object.keys(ssrBuild).length > 0) {
          result.environments = {
            ssr: {
              build: ssrBuild,
            },
          };
        }
      }
      return applyServerWatchConfig(result, userConfig);
    },

    configEnvironment(name, envConfig) {
      const envResult = {};
      if (name !== "client") {
        envResult.optimizeDeps = {
          exclude: ["cloudflare:pipelines"],
        };
      }
      if (
        isBuild &&
        sourcemap &&
        (name === "ssr" || envConfig?.build?.ssr === true) &&
        userBuildSourcemap === undefined &&
        userEnvBuildSourcemaps[name] === undefined
      ) {
        envResult.build = {
          sourcemap: true,
        };
      }
      return Object.keys(envResult).length > 0 ? envResult : undefined;
    },

    async load(id) {
      const qIdx = id.indexOf("?");
      const cleanId = qIdx >= 0 ? id.slice(0, qIdx) : id;
      const resolvedId = path.resolve(cleanId);
      if (compiledArtifacts.has(resolvedId)) {
        if (!sourcemap || !fs.existsSync(resolvedId)) return null;
        const rawCode = fs.readFileSync(resolvedId, "utf8");
        const mapMatch = rawCode.match(
          /\r?\n\/\/[#@]\s*sourceMappingURL=([^\r\n]+)\s*$/,
        );
        if (!mapMatch) return null;
        const mapRef = mapMatch[1].trim();
        if (mapRef.startsWith("data:")) return null;
        const mapPath = path.resolve(path.dirname(resolvedId), mapRef);
        if (!fs.existsSync(mapPath)) return null;
        try {
          const map = JSON.parse(fs.readFileSync(mapPath, "utf8"));
          const code = rawCode.slice(0, mapMatch.index);
          return { code, map };
        } catch {
          return null;
        }
      }
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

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

      const warnFn = (msg) => {
        if (typeof this?.warn === "function") this.warn(msg);
        else console.warn(msg);
      };

      const result = await withModuleBuildLock(buildRoot, async () => {
        let discovery;
        if (cfgPath) {
          const gen = await generateMoonflareTypes({
            pkgDir,
            target,
            config: workerConfig,
            configPath: cfgPath,
            codegen,
          });
          discovery = gen.discovery;
          if (gen.envGeneratedPath) {
            const envPkgDir = path.dirname(gen.envGeneratedPath);
            watch(path.join(envPkgDir, "moon.pkg"));
            ownedPkgDirs.add(path.resolve(envPkgDir));
          }
        }
        return compileMoonbitPackage({
          pkgDir,
          release,
          sourcemap,
          denyWarn,
          warn: warnFn,
          discovery,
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
      });
      validateJsIdentifiers(doSpecs, "Durable Object");
      validateJsIdentifiers(svcSpecs, "WorkerEntrypoint");
      validateJsIdentifiers(workflowSpecs, "WorkflowEntrypoint");
      validateJsIdentifiers(pipelineSpecs, "PipelineTransformationEntrypoint");

      const allDoNames = Array.from(doSpecs.keys());
      const allSvcNames = Array.from(svcSpecs.keys());
      const allWorkflowNames = Array.from(workflowSpecs.keys());
      const allPipelineNames = Array.from(pipelineSpecs.keys());
      await validateCloudflareConfigExports({
        pkgDir,
        config: workerConfig,
        configPath: cfgPath,
        allDoNames,
        serviceEntrypointNames: allSvcNames,
        workflowNames: allWorkflowNames,
        pipelineEntrypointNames: allPipelineNames,
      });

      runBuildLints({
        pkgDir,
        moduleRoot: result.moduleRoot,
        watchFiles: result.watchFiles,
        workerConfig,
        durableObjectNames: allDoNames,
        workflowNames: allWorkflowNames,
        mode: lintMode,
        warn: warnFn,
      });

      const artifactSrc = fs.readFileSync(result.artifact, "utf8");
      compiledArtifacts.add(path.resolve(result.artifact));
      const usesCfWorkers = artifactSrc.includes("__mf_cf_workers");
      const usesCfEmail = artifactSrc.includes("__mf_cf_email");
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
      lines.push(`import { mf_init as __mf_init } from ${JSON.stringify(result.artifact)};`);
      const runtimeImports = [
        "initNativeJsHandlers as __mf_initNativeJsHandlers",
        "createNativeJsWorker as __mf_createNativeJsWorker",
        "createNativeDurableObjectClass as __mf_createNativeDurableObjectClass",
        "createNativeWorkerEntrypointClass as __mf_createNativeWorkerEntrypointClass",
        "createNativeWorkflowEntrypointClass as __mf_createNativeWorkflowEntrypointClass",
      ];
      if (allPipelineNames.length > 0) {
        runtimeImports.push(
          "createNativePipelineTransformationEntrypointClass as __mf_createNativePipelineTransformationEntrypointClass",
        );
      }
      lines.push(
        `import { ${runtimeImports.join(", ")} } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "native-js-worker.mjs"),
        )};`,
      );
      lines.push(`const __mf_getHandlers = __mf_initNativeJsHandlers(__mf_init);`);
      lines.push(`export default __mf_createNativeJsWorker(__mf_getHandlers);`);
      for (const [name, spec] of doSpecs.entries()) {
        const retryablePart =
          spec.retryableMethods && spec.retryableMethods.length > 0
            ? `, retryable: __mf_retryable, retryableMethods: ${JSON.stringify(spec.retryableMethods)}`
            : "";
        lines.push(
          `export const ${name} = __mf_createNativeDurableObjectClass(${JSON.stringify(
            name,
          )}, __mf_getHandlers, { baseClass: __mf_DurableObject, rpcMethods: ${JSON.stringify(
            spec.rpcMethods,
          )}, hasWebSocket: ${spec.hasWebSocket ? "true" : "false"}${retryablePart} });`,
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
          )}, __mf_getHandlers, { baseClass: __mf_WorkflowEntrypoint, NonRetryableError: __mf_NonRetryableError });`,
        );
      }
      for (const [name] of pipelineSpecs.entries()) {
        lines.push(
          `export const ${name} = __mf_createNativePipelineTransformationEntrypointClass(${JSON.stringify(
            name,
          )}, __mf_getHandlers, { baseClass: __mf_PipelineTransformationEntrypoint });`,
        );
      }
      const code = `${lines.join("\n")}\n`;
      if (this?.meta && (this.meta.rolldownVersion || this.meta.rollupVersion)) {
        return { code, map: { mappings: "" } };
      }
      return code;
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

export default moonflare;
