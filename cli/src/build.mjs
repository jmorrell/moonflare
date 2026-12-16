/**
 * MoonFlare build pipeline.
 *
 * Compiles a MoonBit foreign-library worker with `moon build` for one (or all)
 * of the `js`, `wasm-gc`, and `wasm` targets, then bundles MoonFlare's runtime
 * host shim into a self-contained Cloudflare Worker output directory.
 */

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";
import { build as esbuild } from "esbuild";
import {
  detectUsedBindings,
  generateDispatcherCode,
  optimizeWasm,
} from "./optimize.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

export const CLI_ROOT = path.resolve(__dirname, "..");
export const REPO_ROOT = path.resolve(CLI_ROOT, "..");
export const DEFAULT_RUNTIME_JS_DIR = path.join(REPO_ROOT, "runtime-js");
export const VALID_TARGETS = ["js", "wasm-gc", "wasm"];

const MOON_BIN_DIR = path.join(os.homedir(), ".moon", "bin");

export function withMoonPath(env = process.env) {
  const current = env.PATH || env.Path || "";
  if (current.split(path.delimiter).includes(MOON_BIN_DIR)) {
    return { ...env };
  }
  return {
    ...env,
    PATH: `${MOON_BIN_DIR}${path.delimiter}${current}`,
  };
}

export function findProjectRoot(startDir) {
  let dir = path.resolve(startDir);
  while (true) {
    if (
      fs.existsSync(path.join(dir, "moon.work")) ||
      fs.existsSync(path.join(dir, "moon.mod")) ||
      fs.existsSync(path.join(dir, "moon.mod.json"))
    ) {
      return dir;
    }
    const parent = path.dirname(dir);
    if (parent === dir) return path.resolve(startDir);
    dir = parent;
  }
}

function findModuleRoot(startDir) {
  let dir = path.resolve(startDir);
  while (true) {
    if (
      fs.existsSync(path.join(dir, "moon.mod")) ||
      fs.existsSync(path.join(dir, "moon.mod.json"))
    ) {
      return dir;
    }
    const parent = path.dirname(dir);
    if (parent === dir) return path.resolve(startDir);
    dir = parent;
  }
}

function readModuleName(moduleRoot) {
  const manifest = path.join(moduleRoot, "moon.mod");
  if (fs.existsSync(manifest)) {
    const text = fs.readFileSync(manifest, "utf8");
    const match = text.match(/^\s*name\s*=\s*"([^"]+)"/m);
    if (match) return match[1];
  }
  const jsonManifest = path.join(moduleRoot, "moon.mod.json");
  if (fs.existsSync(jsonManifest)) {
    try {
      const parsed = JSON.parse(fs.readFileSync(jsonManifest, "utf8"));
      if (parsed && typeof parsed.name === "string") return parsed.name;
    } catch {
      // Ignore malformed legacy manifests and fall through.
    }
  }
  return path.basename(moduleRoot);
}

function normalizeDurableObjects(durableObjects) {
  if (!durableObjects) return [];
  if (typeof durableObjects === "string") {
    return durableObjects
      .split(",")
      .map((s) => s.trim())
      .filter(Boolean);
  }
  if (Array.isArray(durableObjects)) {
    return durableObjects.map((s) => String(s).trim()).filter(Boolean);
  }
  throw new Error("[moonflare] durableObjects must be an array of class names");
}

export function durableObjectBindingName(className) {
  return String(className)
    .replace(/([a-z0-9])([A-Z])/g, "$1_$2")
    .replace(/[^A-Za-z0-9]/g, "_")
    .toUpperCase();
}

export function renderWranglerToml({ workerName, durableObjects = [] } = {}) {
  const name = workerName || "moonflare-worker";
  const classes = normalizeDurableObjects(durableObjects);
  const lines = [
    `name = ${JSON.stringify(name)}`,
    `main = "worker.mjs"`,
    `compatibility_date = "2026-03-01"`,
    "",
  ];
  for (const className of classes) {
    const binding = durableObjectBindingName(className);
    lines.push("[[durable_objects.bindings]]");
    lines.push(`name = ${JSON.stringify(binding)}`);
    lines.push(`class_name = ${JSON.stringify(className)}`);
    lines.push("");
  }
  if (classes.length > 0) {
    lines.push("[[migrations]]");
    lines.push(`tag = "v1"`);
    lines.push(
      `new_classes = [${classes.map((c) => JSON.stringify(c)).join(", ")}]`,
    );
    lines.push("");
  }
  return lines.join("\n");
}

function runMoonBuild({ pkgDir, target, buildRoot }) {
  const rel = path.relative(buildRoot, pkgDir).split(path.sep).join("/");
  const pkgArg = rel === "" ? "." : rel;
  const args = ["build", "--release", "--target", target, pkgArg];
  const result = spawnSync("moon", args, {
    cwd: buildRoot,
    env: withMoonPath(),
    encoding: "utf8",
    maxBuffer: 32 * 1024 * 1024,
  });

  if (result.error) {
    throw new Error(
      `[moonflare] Failed to run "moon ${args.join(" ")}": ${result.error.message}`,
    );
  }
  if (result.status !== 0) {
    const output = [result.stdout, result.stderr].filter(Boolean).join("\n");
    throw new Error(
      `[moonflare] moon build failed for target "${target}" (exit ${result.status})\n${output}`,
    );
  }
  return {
    stdout: result.stdout || "",
    stderr: result.stderr || "",
  };
}

function locateArtifact({ pkgDir, buildRoot, target, stdout }) {
  const ext = target === "js" ? "js" : "wasm";
  const found = [];

  for (const line of stdout.split(/\r?\n/)) {
    const match = line.match(
      /^\s+\S.*?\s+(?:js|wasm-gc|wasm)\s+(\S+\.(?:js|wasm))\s*$/,
    );
    if (!match) continue;
    const candidate = match[1].trim();
    if (candidate.endsWith(`.${ext}`) && fs.existsSync(candidate)) {
      found.push(candidate);
    }
  }
  if (found.length > 0) return found[found.length - 1];

  const moduleRoot = findModuleRoot(pkgDir);
  const moduleName = readModuleName(moduleRoot);
  const pkgRel = path.relative(moduleRoot, pkgDir).split(path.sep).join("/");
  const pkgName =
    pkgRel === "" || pkgRel === "."
      ? moduleName.split("/").pop()
      : path.basename(pkgRel);
  const segments = moduleName.split("/");
  if (pkgRel && pkgRel !== ".") segments.push(...pkgRel.split("/"));

  const expected = path.join(
    buildRoot,
    "_build",
    target,
    "release",
    "build",
    ...segments,
    `${pkgName}.${ext}`,
  );
  if (fs.existsSync(expected)) return expected;

  // Last-resort search under the target's release build directory.
  const searchRoot = path.join(buildRoot, "_build", target, "release", "build");
  const matches = [];
  const walk = (dir) => {
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        walk(full);
      } else if (entry.name === `${pkgName}.${ext}`) {
        matches.push(full);
      }
    }
  };
  walk(searchRoot);
  if (matches.length > 0) return matches[0];

  throw new Error(
    `[moonflare] Could not locate compiled ${target} artifact for package "${pkgDir}"`,
  );
}

function makeEntrySource({
  target,
  compiledArtifact,
  runtimeJsDir,
  durableObjects,
  addServerTiming,
  bindingGroups,
}) {
  const lines = [];
  if (target === "js") {
    lines.push(
      `import * as moonbitModule from ${JSON.stringify(compiledArtifact)};`,
    );
    lines.push(
      `import { createJsEngineWith } from ${JSON.stringify(
        path.join(runtimeJsDir, "js-engine.mjs"),
      )};`,
    );
  } else {
    lines.push(`import wasmMod from "./worker.wasm";`);
    lines.push(
      `import { createWasmEngineWith } from ${JSON.stringify(
        path.join(runtimeJsDir, "wasm-engine.mjs"),
      )};`,
    );
  }
  lines.push(...generateDispatcherCode(runtimeJsDir, bindingGroups));
  lines.push(
    `import { createWorker, createDurableObjectClass } from ${JSON.stringify(
      path.join(runtimeJsDir, "shim.mjs"),
    )};`,
  );
  lines.push(
    target === "js"
      ? `const engine = createJsEngineWith(moonbitModule, hostDispatch);`
      : `const engine = createWasmEngineWith(wasmMod, hostDispatch);`,
  );
  lines.push(
    `export default createWorker({ engine, addServerTiming: ${
      addServerTiming ? "true" : "false"
    } });`,
  );
  for (const name of durableObjects) {
    if (!/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)) {
      throw new Error(
        `[moonflare] Durable Object class name "${name}" is not a valid JavaScript identifier`,
      );
    }
    lines.push(
      `export const ${name} = createDurableObjectClass(${JSON.stringify(
        name,
      )}, () => engine);`,
    );
  }
  return `${lines.join("\n")}\n`;
}

export function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(2)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

export function printSizeTable(meta) {
  const { target, outDir, sizes } = meta;
  const rows = [];
  rows.push({
    label: target === "js" ? "JS   worker.mjs" : "SHIM worker.mjs",
    raw: sizes.jsRawBytes,
    gzip: sizes.jsGzipBytes,
  });
  if (sizes.wasmRawBytes > 0) {
    rows.push({
      label: "WASM worker.wasm",
      raw: sizes.wasmRawBytes,
      gzip: sizes.wasmGzipBytes,
    });
  }
  rows.push({
    label: "TOTAL",
    raw: sizes.totalRawBytes,
    gzip: sizes.totalGzipBytes,
  });

  const labelWidth = Math.max(18, ...rows.map((r) => r.label.length));
  const rawWidth = 12;
  const gzipWidth = 12;
  const line = `-`.repeat(labelWidth + rawWidth + gzipWidth + 6);

  console.log("");
  console.log(`MoonFlare ${target} build -> ${outDir}`);
  console.log(line);
  console.log(
    `${"BUNDLE".padEnd(labelWidth)}  ${"RAW".padStart(rawWidth)}  ${"GZIP".padStart(gzipWidth)}`,
  );
  console.log(line);
  for (const row of rows) {
    console.log(
      `${row.label.padEnd(labelWidth)}  ${formatBytes(row.raw).padStart(
        rawWidth,
      )}  ${formatBytes(row.gzip).padStart(gzipWidth)}`,
    );
  }
  console.log(line);
}

async function buildSingleTarget(options) {
  const {
    pkgDir,
    target,
    outDir,
    workerName,
    durableObjects,
    addServerTiming,
    moonModRoot,
    runtimeJsDir,
    quiet,
    writeWrangler = true,
  } = options;

  const absPkgDir = path.resolve(pkgDir);
  const buildRoot = moonModRoot
    ? path.resolve(moonModRoot)
    : findProjectRoot(absPkgDir);
  const baseOutDir = outDir
    ? path.resolve(outDir)
    : path.join(buildRoot, "dist");
  const targetOutDir = path.join(baseOutDir, target);
  const classes = normalizeDurableObjects(durableObjects);
  const resolvedRuntimeJs = runtimeJsDir
    ? path.resolve(runtimeJsDir)
    : DEFAULT_RUNTIME_JS_DIR;

  const { stdout } = runMoonBuild({
    pkgDir: absPkgDir,
    target,
    buildRoot,
  });
  const compiledArtifact = locateArtifact({
    pkgDir: absPkgDir,
    buildRoot,
    target,
    stdout,
  });

  fs.rmSync(targetOutDir, { recursive: true, force: true });
  fs.mkdirSync(targetOutDir, { recursive: true });

  const workerEntry = path.join(targetOutDir, "worker.mjs");
  let wasmFile = null;

  if (target !== "js") {
    wasmFile = path.join(targetOutDir, "worker.wasm");
    fs.copyFileSync(compiledArtifact, wasmFile);
    optimizeWasm(wasmFile, { enabled: options.wasmOpt !== false });
  }

  const bindingGroups =
    Array.isArray(options.bindings) && options.bindings.length > 0
      ? options.bindings
      : detectUsedBindings(compiledArtifact, { durableObjects: classes });

  const entrySource = makeEntrySource({
    target,
    compiledArtifact,
    runtimeJsDir: resolvedRuntimeJs,
    durableObjects: classes,
    addServerTiming,
    bindingGroups,
  });

  await esbuild({
    stdin: {
      contents: entrySource,
      resolveDir: targetOutDir,
      sourcefile: "moonflare-worker-entry.mjs",
      loader: "js",
    },
    bundle: true,
    format: "esm",
    platform: "browser",
    target: "es2022",
    minify: options.minify !== false,
    treeShaking: true,
    outfile: workerEntry,
    external: target === "js" ? [] : ["./worker.wasm"],
    logLevel: "silent",
  });

  const resolvedWorkerName =
    workerName ||
    (() => {
      const moduleRoot = findModuleRoot(absPkgDir);
      const pkgRel = path.relative(moduleRoot, absPkgDir);
      return pkgRel === "" || pkgRel === "."
        ? readModuleName(moduleRoot).split("/").pop()
        : path.basename(absPkgDir);
    })();

  let wranglerToml = null;
  if (writeWrangler) {
    wranglerToml = path.join(targetOutDir, "wrangler.toml");
    fs.writeFileSync(
      wranglerToml,
      renderWranglerToml({
        workerName: resolvedWorkerName,
        durableObjects: classes,
      }),
      "utf8",
    );
  }

  const jsBuffer = fs.readFileSync(workerEntry);
  const wasmBuffer = wasmFile ? fs.readFileSync(wasmFile) : null;
  const jsRawBytes = jsBuffer.byteLength;
  const jsGzipBytes = zlib.gzipSync(jsBuffer).byteLength;
  const wasmRawBytes = wasmBuffer ? wasmBuffer.byteLength : 0;
  const wasmGzipBytes = wasmBuffer ? zlib.gzipSync(wasmBuffer).byteLength : 0;
  const sizes = {
    jsRawBytes,
    jsGzipBytes,
    wasmRawBytes,
    wasmGzipBytes,
    totalRawBytes: jsRawBytes + wasmRawBytes,
    totalGzipBytes: jsGzipBytes + wasmGzipBytes,
  };

  const meta = {
    target,
    outDir: targetOutDir,
    rootOutDir: baseOutDir,
    workerEntry,
    wasmFile,
    wranglerToml,
    compiledArtifact,
    workerName: resolvedWorkerName,
    durableObjects: classes,
    sizes,
  };

  if (!quiet) printSizeTable(meta);
  return meta;
}

export async function buildWorker({
  pkgDir = process.cwd(),
  target = "js",
  outDir,
  workerName,
  durableObjects = [],
  addServerTiming = false,
  moonModRoot,
  runtimeJsDir,
  quiet = false,
} = {}) {
  const requestedTargets =
    target === "all" ? [...VALID_TARGETS] : [String(target)];

  for (const t of requestedTargets) {
    if (!VALID_TARGETS.includes(t)) {
      throw new Error(
        `[moonflare] Unknown target "${t}". Expected one of: js, wasm-gc, wasm, all`,
      );
    }
  }

  if (requestedTargets.length === 1) {
    return buildSingleTarget({
      pkgDir,
      target: requestedTargets[0],
      outDir,
      workerName,
      durableObjects,
      addServerTiming,
      moonModRoot,
      runtimeJsDir,
      quiet,
    });
  }

  const absPkgDir = path.resolve(pkgDir);
  const buildRoot = moonModRoot
    ? path.resolve(moonModRoot)
    : findProjectRoot(absPkgDir);
  const baseOutDir = outDir
    ? path.resolve(outDir)
    : path.join(buildRoot, "dist");

  const builds = {};
  const results = [];
  const sizes = {
    jsRawBytes: 0,
    jsGzipBytes: 0,
    wasmRawBytes: 0,
    wasmGzipBytes: 0,
    totalRawBytes: 0,
    totalGzipBytes: 0,
  };

  for (const t of requestedTargets) {
    const meta = await buildSingleTarget({
      pkgDir,
      target: t,
      outDir: baseOutDir,
      workerName,
      durableObjects,
      addServerTiming,
      moonModRoot,
      runtimeJsDir,
      quiet,
    });
    builds[t] = meta;
    results.push(meta);
    sizes.jsRawBytes += meta.sizes.jsRawBytes;
    sizes.jsGzipBytes += meta.sizes.jsGzipBytes;
    sizes.wasmRawBytes += meta.sizes.wasmRawBytes;
    sizes.wasmGzipBytes += meta.sizes.wasmGzipBytes;
    sizes.totalRawBytes += meta.sizes.totalRawBytes;
    sizes.totalGzipBytes += meta.sizes.totalGzipBytes;
  }

  return {
    target: "all",
    outDir: baseOutDir,
    workerEntry: null,
    wasmFile: null,
    sizes,
    builds,
    results,
  };
}
