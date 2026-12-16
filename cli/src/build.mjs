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

function listMoonbitSourceFiles(pkgDir) {
  let entries;
  try {
    entries = fs.readdirSync(pkgDir, { withFileTypes: true });
  } catch {
    return [];
  }
  return entries
    .filter(
      (entry) =>
        entry.isFile() &&
        entry.name.endsWith(".mbt") &&
        !entry.name.endsWith("_test.mbt") &&
        !entry.name.endsWith("_wbtest.mbt"),
    )
    .map((entry) => path.join(pkgDir, entry.name));
}

function hasExplicitForeignEntry(pkgDir) {
  for (const file of listMoonbitSourceFiles(pkgDir)) {
    const source = fs.readFileSync(file, "utf8");
    if (/#export_name\s*\(\s*"mf_init"\s*\)/.test(source)) {
      return true;
    }
  }
  return false;
}

function detectSingleFileHandlers(pkgDir) {
  const handlers = {
    fetch: false,
    scheduled: false,
    queue: false,
    register: false,
  };
  for (const file of listMoonbitSourceFiles(pkgDir)) {
    const source = fs.readFileSync(file, "utf8");
    if (/\bpub\s+async\s+fn\s+fetch\b/.test(source)) handlers.fetch = true;
    if (/\bpub\s+async\s+fn\s+scheduled\b/.test(source)) {
      handlers.scheduled = true;
    }
    if (/\bpub\s+async\s+fn\s+queue\b/.test(source)) handlers.queue = true;
    if (/\bpub\s+fn\s+register\s*\(/.test(source)) handlers.register = true;
  }
  return handlers;
}

function userPackageImportPath({ moduleRoot, pkgDir, moduleName }) {
  const rel = path.relative(moduleRoot, pkgDir).split(path.sep).join("/");
  if (rel === "" || rel === ".") return moduleName;
  return `${moduleName}/${rel}`;
}

function renderWrapperMoonPkg({ handlers, userImportPath }) {
  const imports = [
    '  "jmorrell/moonflare/src/runtime",',
    '  "jmorrell/moonflare/src/host_ffi",',
    '  "jmorrell/moonflare/src/http",',
  ];
  if (handlers.scheduled || handlers.queue) {
    imports.push('  "jmorrell/moonflare/src/bindings",');
  }
  imports.push(`  ${JSON.stringify(userImportPath)},`);
  return `import {
${imports.join("\n")}
}

pkgtype(kind: "foreign_library")

options(
  link: {
    "js": { "format": "esm" },
    "wasm-gc": { "export-memory-name": "memory" },
    "wasm": { "export-memory-name": "memory", "heap-start-address": 131072 },
  },
)
`;
}

function renderWrapperEntry({ handlers, userAlias }) {
  const initLines = ["  @host_ffi.install()"];
  if (handlers.register) {
    initLines.push(`  @${userAlias}.register()`);
  }
  if (handlers.fetch) {
    initLines.push(`  @http.on_fetch(@${userAlias}.fetch)`);
  }
  if (handlers.scheduled) {
    initLines.push(`  @bindings.on_scheduled(@${userAlias}.scheduled)`);
  }
  if (handlers.queue) {
    initLines.push(`  @bindings.on_queue(@${userAlias}.queue)`);
  }
  return `///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
${initLines.join("\n")}
}

///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}
`;
}

function createSingleFileWrapper({ moduleRoot, pkgDir, target }) {
  const handlers = detectSingleFileHandlers(pkgDir);
  if (!handlers.fetch && !handlers.scheduled && !handlers.queue && !handlers.register) {
    throw new Error(
      `[moonflare] No worker entrypoint found in "${pkgDir}". ` +
        "Add `pub async fn fetch(...)` (or scheduled/queue/register), " +
        "or use explicit #export_name(\"mf_init\") foreign-library exports.",
    );
  }

  const moduleName = readModuleName(moduleRoot);
  const userImportPath = userPackageImportPath({
    moduleRoot,
    pkgDir,
    moduleName,
  });
  const userAlias = userImportPath.split("/").filter(Boolean).pop();

  const hiddenDir = path.join(moduleRoot, `.moonflare_entry_${target}`);
  // MoonBit skips hidden directories during package discovery, so mirror the
  // hidden wrapper into a short-lived visible package via symlinks.
  const bridgeDir = path.join(moduleRoot, `moonflare_entry_${target}`);

  const cleanup = () => {
    fs.rmSync(hiddenDir, { recursive: true, force: true });
    fs.rmSync(bridgeDir, { recursive: true, force: true });
  };

  cleanup();
  fs.mkdirSync(hiddenDir, { recursive: true });
  fs.writeFileSync(
    path.join(hiddenDir, "moon.pkg"),
    renderWrapperMoonPkg({ handlers, userImportPath }),
    "utf8",
  );
  fs.writeFileSync(
    path.join(hiddenDir, "entry.mbt"),
    renderWrapperEntry({ handlers, userAlias }),
    "utf8",
  );

  fs.mkdirSync(bridgeDir, { recursive: true });
  for (const file of ["moon.pkg", "entry.mbt"]) {
    const source = path.join(hiddenDir, file);
    const dest = path.join(bridgeDir, file);
    const relTarget = path
      .relative(bridgeDir, source)
      .split(path.sep)
      .join("/");
    try {
      fs.symlinkSync(relTarget, dest);
    } catch {
      fs.copyFileSync(source, dest);
    }
  }

  return {
    buildPkgDir: bridgeDir,
    cleanup,
  };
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
      `import { mf_init } from ${JSON.stringify(compiledArtifact)};`,
    );
    lines.push(
      `import { initNativeJsHandlers, createNativeJsWorker, createNativeDurableObjectClass } from ${JSON.stringify(
        path.join(runtimeJsDir, "native-js-worker.mjs"),
      )};`,
    );
    lines.push(`const getHandlers = initNativeJsHandlers(mf_init);`);
    lines.push(
      `export default createNativeJsWorker(getHandlers, { addServerTiming: ${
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
        `export const ${name} = createNativeDurableObjectClass(${JSON.stringify(
          name,
        )}, getHandlers);`,
      );
    }
    return `${lines.join("\n")}\n`;
  }
  lines.push(`import wasmMod from "./worker.wasm";`);
  lines.push(
    `import { createWasmEngineWith } from ${JSON.stringify(
      path.join(runtimeJsDir, "wasm-engine.mjs"),
    )};`,
  );
  lines.push(...generateDispatcherCode(runtimeJsDir, bindingGroups));
  lines.push(
    `import { createWorker, createDurableObjectClass } from ${JSON.stringify(
      path.join(runtimeJsDir, "shim.mjs"),
    )};`,
  );
  lines.push(`const engine = createWasmEngineWith(wasmMod, hostDispatch);`);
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

  let wrapper = null;
  try {
    let buildPkgDir = absPkgDir;
    if (!hasExplicitForeignEntry(absPkgDir)) {
      wrapper = createSingleFileWrapper({
        moduleRoot: findModuleRoot(absPkgDir),
        pkgDir: absPkgDir,
        target,
      });
      buildPkgDir = wrapper.buildPkgDir;
    }

    const { stdout } = runMoonBuild({
      pkgDir: buildPkgDir,
      target,
      buildRoot,
    });
    const compiledArtifact = locateArtifact({
      pkgDir: buildPkgDir,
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
    const wasmGzipBytes = wasmBuffer
      ? zlib.gzipSync(wasmBuffer).byteLength
      : 0;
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
  } finally {
    if (wrapper) wrapper.cleanup();
  }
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
