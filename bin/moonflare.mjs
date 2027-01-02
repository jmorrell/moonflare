#!/usr/bin/env node
/**
 * Standalone Moonflare CLI (`moonflare codegen` / `moonflare lint`).
 */

import fs from "node:fs";
import path from "node:path";
import { loadCloudflareWorkerConfig } from "../vite-plugin/config-loader.mjs";
import { generateMoonflareTypes } from "../vite-plugin/codegen.mjs";
import { discoverPackage } from "../vite-plugin/mbti.mjs";
import { normalizeLintMode, runBuildLints } from "../vite-plugin/lint.mjs";
import {
  findCloudflareConfig,
  findDirUp,
  readModuleName,
} from "../vite-plugin/shared.mjs";

function printHelp() {
  console.log(`Usage: moonflare <command> [options]

Commands:
  codegen [dir]   Load cloudflare.config and generate moonflare.generated.mbt
                  Options:
                    --env-package <path>  Emit AppEnv into a separate leaf package
                    --force               Overwrite a non-Moonflare-generated file
  lint [dir]      Run static build lint checks across Worker .mbt sources
                  Options:
                    --mode <mode>         default | warn | error | off
  help            Show this help message
`);
}

function parseArgs(argv) {
  const positional = [];
  const flags = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--force") {
      flags.force = true;
    } else if (arg === "--env-package" || arg === "--mode") {
      const next = argv[i + 1];
      if (!next) {
        throw new Error(`Missing value for ${arg}`);
      }
      flags[arg.slice(2)] = next;
      i++;
    } else if (arg.startsWith("--env-package=")) {
      flags["env-package"] = arg.slice("--env-package=".length);
    } else if (arg.startsWith("--mode=")) {
      flags.mode = arg.slice("--mode=".length);
    } else if (arg === "-h" || arg === "--help") {
      flags.help = true;
    } else if (arg.startsWith("-")) {
      throw new Error(`Unknown flag: ${arg}`);
    } else {
      positional.push(arg);
    }
  }
  return { positional, flags };
}

async function resolveTargetPackage(startDir) {
  const absDir = path.resolve(startDir || process.cwd());
  const cfgPath = findCloudflareConfig(absDir);
  const workerConfig = cfgPath ? await loadCloudflareWorkerConfig(cfgPath) : null;

  let pkgDir = absDir;
  const entry = workerConfig?.config?.worker?.entrypoint;
  if (cfgPath && typeof entry === "string" && entry.trim()) {
    pkgDir = path.dirname(path.resolve(path.dirname(cfgPath), entry));
  }
  if (!fs.existsSync(path.join(pkgDir, "moon.pkg"))) {
    const srcCandidate = path.join(pkgDir, "src");
    if (fs.existsSync(path.join(srcCandidate, "moon.pkg"))) {
      pkgDir = srcCandidate;
    } else if (fs.existsSync(path.join(absDir, "src", "moon.pkg"))) {
      pkgDir = path.join(absDir, "src");
    }
  }

  const moduleRoot = findDirUp(pkgDir, ["moon.mod", "moon.mod.json"]);
  const moduleName = readModuleName(moduleRoot);
  return { absDir, cfgPath, workerConfig, pkgDir, moduleRoot, moduleName };
}

async function cmdCodegen(targetDir, flags) {
  const { cfgPath, workerConfig, pkgDir, moduleRoot, moduleName } =
    await resolveTargetPackage(targetDir);
  if (!cfgPath) {
    throw new Error(
      `No cloudflare.config.{ts,mts,js,mjs,cjs} found starting from ${path.resolve(targetDir || process.cwd())}`,
    );
  }
  const envPackage = flags["env-package"];
  const res = await generateMoonflareTypes({
    pkgDir,
    moduleRoot,
    moduleName,
    config: workerConfig,
    configPath: cfgPath,
    force: Boolean(flags.force),
    envPackage,
  });

  const status = res.changed ? "updated" : "up to date";
  if (res.envGeneratedPath) {
    console.log(
      `[moonflare codegen] ${res.envGeneratedPath} (${res.envChanged ? "updated" : "up to date"})`,
    );
  }
  console.log(
    `[moonflare codegen] ${res.generatedPath} (${status}; ${res.envBindings.length} binding(s), ${res.durableObjects.length} DO(s), ${res.serviceEntrypoints.length} service(s))`,
  );
}

async function cmdLint(targetDir, flags) {
  const mode = normalizeLintMode(flags.mode);
  const { workerConfig, pkgDir, moduleRoot, moduleName } =
    await resolveTargetPackage(targetDir);
  const discovery = discoverPackage({
    moduleRoot,
    moduleName,
    pkgDir,
    target: "js",
  });

  const warnings = [];
  let errorMsg = null;
  let result = { diagnostics: [], errors: [], warnings: [] };
  try {
    result = runBuildLints({
      pkgDir,
      moduleRoot,
      watchFiles: discovery.watchFiles,
      workerConfig,
      durableObjectNames: discovery.durableObjects.map((d) => d.name),
      workflowNames: discovery.workflows.map((w) => w.name),
      mode,
      warn: (msg) => {
        warnings.push(msg);
        console.warn(msg);
      },
    });
  } catch (err) {
    errorMsg = err?.message || String(err);
    console.error(errorMsg);
  }

  if (errorMsg) {
    console.log(
      `[moonflare lint] failed (${warnings.length} warning(s))`,
    );
    process.exitCode = 1;
    return;
  }

  console.log(
    `[moonflare lint] ${result.errors.length} error(s), ${result.warnings.length} warning(s)`,
  );
}

async function main() {
  const [subcmd, ...rest] = process.argv.slice(2);
  if (!subcmd || subcmd === "help" || subcmd === "-h" || subcmd === "--help") {
    printHelp();
    return;
  }
  const { positional, flags } = parseArgs(rest);
  if (flags.help) {
    printHelp();
    return;
  }
  if (subcmd === "codegen") {
    await cmdCodegen(positional[0], flags);
  } else if (subcmd === "lint") {
    await cmdLint(positional[0], flags);
  } else {
    console.error(`Unknown command: ${subcmd}\n`);
    printHelp();
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error(err?.message || err);
  process.exitCode = 1;
});
