/**
 * `moonflare dev`: build, watch MoonBit sources, and run `wrangler dev`.
 */

import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import {
  buildWorker,
  findProjectRoot,
  REPO_ROOT,
  withMoonPath,
} from "./build.mjs";

export function resolveWranglerBin(projectRoot) {
  const candidates = [
    projectRoot && path.join(projectRoot, "node_modules", ".bin", "wrangler"),
    path.join(REPO_ROOT, "node_modules", ".bin", "wrangler"),
  ].filter(Boolean);
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) return candidate;
  }
  return "wrangler";
}

function spawnEnv(projectRoot) {
  const base = withMoonPath();
  const pathParts = [
    path.join(REPO_ROOT, "node_modules", ".bin"),
    projectRoot && path.join(projectRoot, "node_modules", ".bin"),
    base.PATH || "",
  ].filter(Boolean);
  return { ...base, PATH: pathParts.join(path.delimiter) };
}

export async function devWorker({
  pkgDir = process.cwd(),
  target = "js",
  port,
  outDir,
  workerName,
  durableObjects = [],
  addServerTiming = false,
  moonModRoot,
  watch = true,
  debounceMs = 150,
} = {}) {
  if (target === "all") {
    throw new Error("[moonflare] dev requires a single target: js, wasm-gc, or wasm");
  }

  const absPkgDir = path.resolve(pkgDir);
  const projectRoot = moonModRoot
    ? path.resolve(moonModRoot)
    : findProjectRoot(absPkgDir);
  const distDir = outDir ? path.resolve(outDir) : path.join(projectRoot, "dist");

  const buildOptions = {
    pkgDir: absPkgDir,
    target,
    outDir: distDir,
    workerName,
    durableObjects,
    addServerTiming,
    moonModRoot: projectRoot,
  };

  let build = await buildWorker(buildOptions);

  let watcher = null;
  let timer = null;
  let child = null;
  let closed = false;
  let rebuilding = false;
  let rebuildQueued = false;

  const scheduleRebuild = () => {
    if (closed) return;
    if (timer) clearTimeout(timer);
    timer = setTimeout(async () => {
      timer = null;
      if (rebuilding) {
        rebuildQueued = true;
        return;
      }
      rebuilding = true;
      const started = Date.now();
      try {
        build = await buildWorker(buildOptions);
        console.log(`[moonflare] rebuilt in ${Date.now() - started}ms`);
      } catch (err) {
        console.error(
          `[moonflare] build failed: ${err && err.message ? err.message : err}`,
        );
      } finally {
        rebuilding = false;
        if (rebuildQueued) {
          rebuildQueued = false;
          scheduleRebuild();
        }
      }
    }, debounceMs);
  };

  if (watch) {
    const watchRoot = fs.existsSync(path.join(absPkgDir, "worker.mbt"))
      ? absPkgDir
      : projectRoot;
    watcher = fs.watch(watchRoot, { recursive: true }, (_eventType, filename) => {
      if (!filename) {
        scheduleRebuild();
        return;
      }
      const rel = String(filename);
      if (
        rel.includes("node_modules") ||
        rel.includes("_build") ||
        rel.includes(`${path.sep}dist${path.sep}`) ||
        rel.startsWith(`dist${path.sep}`) ||
        rel.includes(".wrangler") ||
        rel.includes(".git")
      ) {
        return;
      }
      if (rel.endsWith(".mbt") || rel.endsWith("moon.pkg") || rel.endsWith("moon.mod")) {
        scheduleRebuild();
      }
    });
    console.log(`[moonflare] watching ${watchRoot} for .mbt changes`);
  }

  const configPath = path.join(build.outDir, "wrangler.toml");
  const args = ["dev", "--config", configPath];
  if (port !== undefined && port !== null && port !== "") {
    args.push("--port", String(port));
  }

  const wranglerBin = resolveWranglerBin(projectRoot);
  child = spawn(wranglerBin, args, {
    cwd: projectRoot,
    stdio: "inherit",
    env: spawnEnv(projectRoot),
  });

  const close = () => {
    if (closed) return;
    closed = true;
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
    if (watcher) {
      try {
        watcher.close();
      } catch {
        // Ignore watcher close errors.
      }
      watcher = null;
    }
    if (child && child.exitCode === null && !child.killed) {
      child.kill("SIGTERM");
    }
  };

  return {
    child,
    watcher,
    get build() {
      return build;
    },
    configPath,
    close,
  };
}
