/**
 * Shared MoonBit toolchain helpers for the MoonFlare Vite plugins.
 *
 * Owns:
 *  - PATH/toolchain resolution (`withMoonPath`, `findDirUp`, `readModuleName`,
 *    `listMoonbitSources`)
 *  - target resolution (`resolveTarget`, `resolveWasmTarget`)
 *  - the zero-boilerplate `entry.mbt` wrapper generation
 *    (`createZeroBoilerplateWrapper`)
 *  - `moon build` orchestration + artifact discovery (`compileMoonbitPackage`)
 */

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { discoverPackage } from "./mbti.mjs";
import {
  renderDurableObjectMoonbitCode,
  renderServiceEntrypointMoonbitCode,
} from "./durable-objects.mjs";
import { optimizeWasm } from "./optimize.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, "..");
export const RUNTIME_JS_DIR = path.join(REPO_ROOT, "runtime-js");
export const VALID_TARGETS = ["js", "wasm-gc", "wasm"];
export const MOON_BIN_DIR = path.join(os.homedir(), ".moon", "bin");

export function withMoonPath(env = process.env) {
  const current = env.PATH || env.Path || "";
  const extra = [MOON_BIN_DIR, "/opt/homebrew/bin", "/usr/local/bin"].filter(
    (p) => !current.split(path.delimiter).includes(p),
  );
  return {
    ...env,
    PATH: [...extra, current].filter(Boolean).join(path.delimiter),
  };
}

export function findDirUp(startDir, filenames) {
  let dir = path.resolve(startDir);
  while (true) {
    for (const name of filenames) {
      if (fs.existsSync(path.join(dir, name))) return dir;
    }
    const parent = path.dirname(dir);
    if (parent === dir) return path.resolve(startDir);
    dir = parent;
  }
}

export function readModuleName(moduleRoot) {
  const manifest = path.join(moduleRoot, "moon.mod");
  if (fs.existsSync(manifest)) {
    const text = fs.readFileSync(manifest, "utf8");
    const match = text.match(/^\s*name\s*=\s*"([^"]+)"/m);
    if (match) return match[1];
  }
  const legacy = path.join(moduleRoot, "moon.mod.json");
  if (fs.existsSync(legacy)) {
    try {
      const parsed = JSON.parse(fs.readFileSync(legacy, "utf8"));
      if (parsed && typeof parsed.name === "string") return parsed.name;
    } catch {
      // ignore
    }
  }
  return path.basename(moduleRoot);
}

export function listMoonbitSources(pkgDir) {
  try {
    return fs
      .readdirSync(pkgDir, { withFileTypes: true })
      .filter(
        (e) =>
          e.isFile() &&
          e.name.endsWith(".mbt") &&
          !e.name.endsWith("_test.mbt") &&
          !e.name.endsWith("_wbtest.mbt"),
      )
      .map((e) => path.join(pkgDir, e.name));
  } catch {
    return [];
  }
}

export function stripComments(source) {
  return source
    .replace(/\/\/[^\n]*/g, "")
    .replace(/\/\*[\s\S]*?\*\//g, "");
}

export function resolveTarget(options = {}) {
  const target = String(options.target ?? process.env.MOONFLARE_TARGET ?? "js");
  if (!VALID_TARGETS.includes(target)) {
    throw new Error(
      `[moonflare/vite] Unknown target "${target}". Expected one of: ${VALID_TARGETS.join(", ")}`,
    );
  }
  return target;
}

/**
 * Merge auto-discovered Durable Objects / WorkerEntrypoints with any explicit
 * class names and produce the JS-export spec maps used by the plugins.
 */
export function buildClassSpecs({
  durableObjects = [],
  serviceEntrypoints = [],
  explicitDurableObjects = [],
} = {}) {
  const doSpecs = new Map();
  for (const spec of durableObjects) {
    doSpecs.set(spec.name, {
      rpcMethods: (spec.rpcMethods || []).map((m) => m.name),
      hasWebSocket: Boolean(spec.hasWebSocket),
    });
  }
  for (const name of explicitDurableObjects) {
    if (!doSpecs.has(name)) {
      doSpecs.set(name, { rpcMethods: [], hasWebSocket: false });
    }
  }
  const svcSpecs = new Map();
  for (const spec of serviceEntrypoints) {
    svcSpecs.set(spec.name, {
      rpcMethods: (spec.rpcMethods || []).map((m) => m.name),
    });
  }
  return { doSpecs, svcSpecs };
}

export function validateJsIdentifiers(specs, label) {
  for (const name of specs.keys()) {
    if (!/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)) {
      throw new Error(
        `[moonflare/vite] ${label} class name "${name}" is not a valid JS identifier`,
      );
    }
  }
}

export function resolveWasmTarget(options = {}) {
  const target = String(
    options.target ?? (process.env.MOONFLARE_TARGET === "wasm" ? "wasm" : "wasm-gc"),
  );
  if (target !== "wasm" && target !== "wasm-gc") {
    throw new Error(
      `[moonflare/vite/wasm] Unknown target "${target}". Expected "wasm" or "wasm-gc".`,
    );
  }
  return target;
}

export function createZeroBoilerplateWrapper({
  moduleRoot,
  moduleName,
  pkgDir,
  target,
  handlers,
  durableObjects,
  serviceEntrypoints,
}) {
  const rel = path.relative(moduleRoot, pkgDir).split(path.sep).join("/");
  const userImport = rel && rel !== "." ? `${moduleName}/${rel}` : moduleName;
  const userAlias = userImport.split("/").filter(Boolean).pop();

  const wrapperName = `moonflare_entry_${target.replace(/[^a-z0-9]/gi, "_")}`;
  const wrapperDir = path.join(moduleRoot, wrapperName);

  const hasRpc = [...durableObjects, ...serviceEntrypoints].some(
    (s) => s.rpcMethods && s.rpcMethods.length > 0,
  );
  const needsBindings =
    handlers.scheduled ||
    handlers.queue ||
    handlers.tail ||
    handlers.email ||
    durableObjects.length > 0 ||
    serviceEntrypoints.length > 0;

  const imports = [
    '  "jmorrell/moonflare/src/runtime",',
    '  "jmorrell/moonflare/src/host_ffi",',
    '  "jmorrell/moonflare/src/http",',
  ];
  if (needsBindings) {
    imports.push('  "jmorrell/moonflare/src/bindings",');
  }
  if (hasRpc) {
    imports.push('  "moonbitlang/core/json",');
  }
  imports.push(`  ${JSON.stringify(userImport)},`);

  const doCode = renderDurableObjectMoonbitCode({
    durableObjects,
    userAlias,
  });
  const svcCode = renderServiceEntrypointMoonbitCode({
    serviceEntrypoints,
    userAlias,
  });

  const initLines = ["  @host_ffi.install()"];
  if (handlers.register) initLines.push(`  @${userAlias}.register()`);
  if (handlers.fetch) {
    if (handlers.fetchUsesAppEnv) {
      initLines.push(`  @http.on_fetch(async fn(req, raw_env, ctx) {
    @${userAlias}.fetch(req, @${userAlias}.AppEnv::from(raw_env), ctx)
  })`);
    } else {
      initLines.push(`  @http.on_fetch(@${userAlias}.fetch)`);
    }
  }
  if (handlers.scheduled) {
    initLines.push(`  @bindings.on_scheduled(@${userAlias}.scheduled)`);
  }
  if (handlers.queue) {
    initLines.push(`  @bindings.on_queue(@${userAlias}.queue)`);
  }
  if (handlers.tail) {
    initLines.push(`  @bindings.on_tail(@${userAlias}.tail)`);
  }
  if (handlers.email) {
    initLines.push(`  @bindings.on_email(@${userAlias}.email)`);
  }
  initLines.push(...doCode.initLines);
  initLines.push(...svcCode.initLines);

  const cleanup = () => {
    fs.rmSync(wrapperDir, { recursive: true, force: true });
  };

  cleanup();
  fs.mkdirSync(wrapperDir, { recursive: true });
  fs.writeFileSync(
    path.join(wrapperDir, "moon.pkg"),
    `import {
${imports.join("\n")}
}

pkgtype(kind: "foreign_library")

options(
  link: {
    "js": { "format": "esm" },
    "wasm-gc": {
      "export-memory-name": "memory",
      "use-js-builtin-string": true,
      "imported-string-constants": "wasm:js/string-constants",
    },
    "wasm": { "export-memory-name": "memory", "heap-start-address": 131072 },
  },
)
`,
    "utf8",
  );

  const helperBlocks = [...doCode.helperBlocks, ...svcCode.helperBlocks];
  const helpersPrefix =
    helperBlocks.length > 0 ? `${helperBlocks.join("\n\n")}\n\n` : "";

  fs.writeFileSync(
    path.join(wrapperDir, "entry.mbt"),
    `${helpersPrefix}///|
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
`,
    "utf8",
  );

  return { wrapperDir, cleanup, userAlias };
}

/**
 * Compile a MoonBit package to `target` and locate the produced artifact.
 *
 * @param {object} opts
 * @param {string} opts.pkgDir The worker/package directory (where `.mbt` + `moon.pkg` live).
 * @param {string} opts.target One of `js`, `wasm-gc`, `wasm`.
 * @param {boolean} [opts.release] Pass `--release` to `moon build`.
 * @param {boolean} [opts.wasmOpt] Optimize Wasm with `wasm-opt -Oz`.
 * @param {boolean} [opts.allowCompute] Allow compiling a package with no worker
 *   entrypoint (standalone compute module), preserving its own public exports.
 */
export function compileMoonbitPackage({
  pkgDir,
  target,
  release,
  wasmOpt,
  allowCompute = false,
}) {
  const moduleRoot = findDirUp(pkgDir, ["moon.mod", "moon.mod.json"]);
  const buildRoot = findDirUp(pkgDir, [
    "moon.work",
    "moon.mod",
    "moon.mod.json",
  ]);
  const moduleName = readModuleName(moduleRoot);
  const { handlers, durableObjects, serviceEntrypoints, watchFiles } =
    discoverPackage({ moduleRoot, moduleName, pkgDir });

  let wrapper = null;
  try {
    let buildPkgDir = pkgDir;
    if (!handlers.explicit) {
      const hasEntry =
        handlers.fetch ||
        handlers.scheduled ||
        handlers.queue ||
        handlers.tail ||
        handlers.email ||
        handlers.register ||
        durableObjects.length > 0 ||
        serviceEntrypoints.length > 0;
      if (!hasEntry) {
        if (!allowCompute) {
          throw new Error(
            `[moonflare/vite] No worker entrypoint found in "${pkgDir}". ` +
              "Export `pub async fn fetch(...)` (or scheduled/queue/Durable Object/WorkerEntrypoint struct), " +
              'or declare explicit #export_name("mf_init").',
          );
        }
      } else {
        wrapper = createZeroBoilerplateWrapper({
          moduleRoot,
          moduleName,
          pkgDir,
          target,
          handlers,
          durableObjects,
          serviceEntrypoints,
        });
        buildPkgDir = wrapper.wrapperDir;
      }
    }

    const rel = path.relative(buildRoot, buildPkgDir).split(path.sep).join("/");
    const pkgArg = rel === "" ? "." : rel;
    const args = ["build"];
    if (release) args.push("--release");
    args.push("--target", target, pkgArg);

    const res = spawnSync("moon", args, {
      cwd: buildRoot,
      env: withMoonPath(),
      encoding: "utf8",
      maxBuffer: 32 * 1024 * 1024,
    });
    if (res.error) {
      throw new Error(
        `[moonflare/vite] Failed to run "moon ${args.join(" ")}": ${res.error.message}`,
      );
    }
    if (res.status !== 0) {
      const output = [res.stdout, res.stderr].filter(Boolean).join("\n");
      throw new Error(
        `[moonflare/vite] moon build failed for target "${target}" (exit ${res.status}):\n${output}`,
      );
    }

    const ext = target === "js" ? "js" : "wasm";
    const matches = [];
    for (const line of (res.stdout || "").split(/\r?\n/)) {
      const m = line.match(
        new RegExp(`^\\s+\\S.*?\\s+(?:js|wasm-gc|wasm)\\s+(\\S+\\.${ext})\\s*$`),
      );
      if (m && fs.existsSync(m[1].trim())) {
        matches.push(m[1].trim());
      }
    }
    if (matches.length === 0) {
      throw new Error(
        `[moonflare/vite] Could not locate compiled .${ext} artifact from moon output:\n${res.stdout}`,
      );
    }

    const artifact = matches[matches.length - 1];
    if (target !== "js" && wasmOpt) {
      optimizeWasm(artifact, { enabled: true });
    }
    return {
      artifact,
      moduleRoot,
      buildRoot,
      handlers,
      durableObjects,
      serviceEntrypoints,
      watchFiles,
    };
  } finally {
    if (wrapper) wrapper.cleanup();
  }
}
