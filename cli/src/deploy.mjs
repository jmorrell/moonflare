/**
 * `moonflare deploy`: build and deploy with Wrangler (or `cf`).
 */

import { spawnSync } from "node:child_process";
import path from "node:path";
import {
  buildWorker,
  findProjectRoot,
  REPO_ROOT,
  withMoonPath,
} from "./build.mjs";
import { resolveWranglerBin } from "./dev.mjs";

export async function deployWorker({
  pkgDir = process.cwd(),
  target = "js",
  dryRun = false,
  cli = "wrangler",
  outDir,
  workerName,
  durableObjects = [],
  addServerTiming = false,
  moonModRoot,
} = {}) {
  if (target === "all") {
    throw new Error(
      "[moonflare] deploy requires a single target: js, wasm-gc, or wasm",
    );
  }

  const absPkgDir = path.resolve(pkgDir);
  const projectRoot = moonModRoot
    ? path.resolve(moonModRoot)
    : findProjectRoot(absPkgDir);
  const distDir = outDir ? path.resolve(outDir) : path.join(projectRoot, "dist");

  const build = await buildWorker({
    pkgDir: absPkgDir,
    target,
    outDir: distDir,
    workerName,
    durableObjects,
    addServerTiming,
    moonModRoot: projectRoot,
  });

  const configPath = path.join(build.outDir, "wrangler.toml");
  const normalizedCli = String(cli || "wrangler").toLowerCase();
  let command;
  let args;

  if (normalizedCli === "cf") {
    command = "cf";
    args = ["deploy"];
  } else {
    command = resolveWranglerBin(projectRoot);
    args = ["deploy", "--config", configPath];
  }

  if (dryRun) {
    args.push("--dry-run");
    console.log(`[moonflare] dry run: ${command} ${args.join(" ")}`);
  }

  const env = withMoonPath();
  env.PATH = [
    path.join(REPO_ROOT, "node_modules", ".bin"),
    projectRoot && path.join(projectRoot, "node_modules", ".bin"),
    env.PATH || "",
  ]
    .filter(Boolean)
    .join(path.delimiter);

  const result = spawnSync(command, args, {
    cwd: projectRoot,
    stdio: "inherit",
    env,
  });

  if (result.error) {
    throw new Error(
      `[moonflare] Failed to run deploy command "${command}": ${result.error.message}`,
    );
  }
  if (result.status !== 0) {
    throw new Error(
      `[moonflare] Deploy command failed with exit code ${result.status}`,
    );
  }

  return { build, configPath, command, args, dryRun };
}
