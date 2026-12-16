/**
 * Official Vite plugin for MoonFlare (`moonflare/vite`).
 *
 * Designed for Cloudflare's `cf` CLI + `@cloudflare/vite-plugin` v2+:
 * Point `cloudflare.config.ts` directly at your MoonBit worker (`entrypoint: "./worker.mbt"`),
 * add `moonflare({ target: "js" | "wasm-gc" | "wasm" })` to `vite.config.ts`,
 * and use standard `cf dev`, `cf build`, and `cf deploy` with zero custom CLI.
 */

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  detectUsedBindings,
  generateDispatcherCode,
  optimizeWasm,
} from "./optimize.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const RUNTIME_JS_DIR = path.join(REPO_ROOT, "runtime-js");
const VALID_TARGETS = ["js", "wasm-gc", "wasm"];
const MOON_BIN_DIR = path.join(os.homedir(), ".moon", "bin");

function withMoonPath(env = process.env) {
  const current = env.PATH || env.Path || "";
  const extra = [MOON_BIN_DIR, "/opt/homebrew/bin", "/usr/local/bin"].filter(
    (p) => !current.split(path.delimiter).includes(p),
  );
  return {
    ...env,
    PATH: [...extra, current].filter(Boolean).join(path.delimiter),
  };
}

function findDirUp(startDir, filenames) {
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

function readModuleName(moduleRoot) {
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

function listMoonbitSources(pkgDir) {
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

function inspectPackageHandlers(pkgDir) {
  const result = {
    explicit: false,
    fetch: false,
    scheduled: false,
    queue: false,
    register: false,
  };
  for (const file of listMoonbitSources(pkgDir)) {
    const src = fs.readFileSync(file, "utf8");
    if (/#export_name\s*\(\s*"mf_init"\s*\)/.test(src)) result.explicit = true;
    if (/\bpub\s+async\s+fn\s+fetch\b/.test(src)) result.fetch = true;
    if (/\bpub\s+async\s+fn\s+scheduled\b/.test(src)) result.scheduled = true;
    if (/\bpub\s+async\s+fn\s+queue\b/.test(src)) result.queue = true;
    if (/\bpub\s+fn\s+register\s*\(/.test(src)) result.register = true;
  }
  return result;
}

function createZeroBoilerplateWrapper({ moduleRoot, pkgDir, target, handlers }) {
  const moduleName = readModuleName(moduleRoot);
  const rel = path.relative(moduleRoot, pkgDir).split(path.sep).join("/");
  const userImport = rel && rel !== "." ? `${moduleName}/${rel}` : moduleName;
  const userAlias = userImport.split("/").filter(Boolean).pop();

  const wrapperName = `moonflare_entry_${target.replace(/[^a-z0-9]/gi, "_")}`;
  const wrapperDir = path.join(moduleRoot, wrapperName);

  const imports = [
    '  "jmorrell/moonflare/src/runtime",',
    '  "jmorrell/moonflare/src/host_ffi",',
    '  "jmorrell/moonflare/src/http",',
  ];
  if (handlers.scheduled || handlers.queue) {
    imports.push('  "jmorrell/moonflare/src/bindings",');
  }
  imports.push(`  ${JSON.stringify(userImport)},`);

  const initLines = ["  @host_ffi.install()"];
  if (handlers.register) initLines.push(`  @${userAlias}.register()`);
  if (handlers.fetch) initLines.push(`  @http.on_fetch(@${userAlias}.fetch)`);
  if (handlers.scheduled) {
    initLines.push(`  @bindings.on_scheduled(@${userAlias}.scheduled)`);
  }
  if (handlers.queue) {
    initLines.push(`  @bindings.on_queue(@${userAlias}.queue)`);
  }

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
  fs.writeFileSync(
    path.join(wrapperDir, "entry.mbt"),
    `///|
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

  return { wrapperDir, cleanup };
}

function compileMoonbitPackage({ pkgDir, target, release, wasmOpt }) {
  const moduleRoot = findDirUp(pkgDir, ["moon.mod", "moon.mod.json"]);
  const buildRoot = findDirUp(pkgDir, ["moon.work", "moon.mod", "moon.mod.json"]);
  const handlers = inspectPackageHandlers(pkgDir);

  let wrapper = null;
  try {
    let buildPkgDir = pkgDir;
    if (!handlers.explicit) {
      if (
        !handlers.fetch &&
        !handlers.scheduled &&
        !handlers.queue &&
        !handlers.register
      ) {
        throw new Error(
          `[moonflare/vite] No worker entrypoint found in "${pkgDir}". ` +
            "Export `pub async fn fetch(...)` (or scheduled/queue/register), " +
            'or declare explicit #export_name("mf_init").',
        );
      }
      wrapper = createZeroBoilerplateWrapper({
        moduleRoot,
        pkgDir,
        target,
        handlers,
      });
      buildPkgDir = wrapper.wrapperDir;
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
    return { artifact, moduleRoot, buildRoot };
  } finally {
    if (wrapper) wrapper.cleanup();
  }
}

/**
 * Vite plugin that compiles MoonBit `.mbt` Cloudflare Workers directly for
 * `@cloudflare/vite-plugin` v2 and the `cf` CLI.
 *
 * @param {object} [options]
 * @param {"js"|"wasm-gc"|"wasm"} [options.target] Compilation target (defaults to `process.env.MOONFLARE_TARGET || "js"`).
 * @param {string[]} [options.durableObjects] Durable Object class names to re-export.
 * @param {boolean} [options.addServerTiming] Emit `Server-Timing: handler;dur=...` response header.
 * @param {boolean} [options.wasmOpt] Optimize Wasm/WasmGC with Binaryen `wasm-opt -Oz` when installed (default `true`).
 * @param {boolean} [options.minify] Minify SSR/Worker production bundles (default `true`).
 * @param {boolean} [options.release] Pass `--release` to `moon build` (default `true`).
 */
export function moonflare(options = {}) {
  const target = String(
    options.target ?? process.env.MOONFLARE_TARGET ?? "js",
  );
  if (!VALID_TARGETS.includes(target)) {
    throw new Error(
      `[moonflare/vite] Unknown target "${target}". Expected one of: ${VALID_TARGETS.join(", ")}`,
    );
  }
  const durableObjects = Array.isArray(options.durableObjects)
    ? options.durableObjects.map((s) => String(s).trim()).filter(Boolean)
    : [];
  const addServerTiming = Boolean(options.addServerTiming);
  const wasmOpt = options.wasmOpt !== false;
  const minify = options.minify !== false;
  const release = options.release !== false;

  const entryIds = new Set();

  return {
    name: "moonflare",
    enforce: "pre",

    config(_userConfig, { command }) {
      if (command === "build" && minify) {
        return {
          environments: {
            ssr: {
              build: {
                minify: true,
              },
            },
          },
        };
      }
      return undefined;
    },

    load(id) {
      const cleanId = id.split("?")[0];
      if (!cleanId.endsWith(".mbt") || !fs.existsSync(cleanId)) return null;

      entryIds.add(cleanId);
      const pkgDir = path.dirname(cleanId);

      // Register all MoonBit sources and manifests in this package for dev watch/HMR.
      for (const file of listMoonbitSources(pkgDir)) {
        this.addWatchFile(file);
      }
      for (const manifest of ["moon.pkg", "moon.mod", "moon.mod.json"]) {
        const p = path.join(pkgDir, manifest);
        if (fs.existsSync(p)) this.addWatchFile(p);
      }

      const { artifact } = compileMoonbitPackage({
        pkgDir,
        target,
        release,
        wasmOpt,
      });

      for (const name of durableObjects) {
        if (!/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)) {
          throw new Error(
            `[moonflare/vite] Durable Object class name "${name}" is not a valid JS identifier`,
          );
        }
      }

      if (target === "js") {
        const lines = [
          `import { mf_init } from ${JSON.stringify(artifact)};`,
          `import { initNativeJsHandlers, createNativeJsWorker, createNativeDurableObjectClass } from ${JSON.stringify(
            path.join(RUNTIME_JS_DIR, "native-js-worker.mjs"),
          )};`,
          `const getHandlers = initNativeJsHandlers(mf_init);`,
          `export default createNativeJsWorker(getHandlers, { addServerTiming: ${
            addServerTiming ? "true" : "false"
          } });`,
        ];
        for (const name of durableObjects) {
          lines.push(
            `export const ${name} = createNativeDurableObjectClass(${JSON.stringify(
              name,
            )}, getHandlers);`,
          );
        }
        return `${lines.join("\n")}\n`;
      }

      const bindingGroups = detectUsedBindings(artifact, { durableObjects });
      const lines = [
        `import wasmMod from ${JSON.stringify(`${artifact}?module`)};`,
        `import { createWasmEngineWith } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "wasm-engine.mjs"),
        )};`,
        ...generateDispatcherCode(RUNTIME_JS_DIR, bindingGroups),
        `import { createWorker, createDurableObjectClass } from ${JSON.stringify(
          path.join(RUNTIME_JS_DIR, "shim.mjs"),
        )};`,
        `const engine = createWasmEngineWith(wasmMod, hostDispatch);`,
        `export default createWorker({ engine, addServerTiming: ${
          addServerTiming ? "true" : "false"
        } });`,
      ];
      for (const name of durableObjects) {
        lines.push(
          `export const ${name} = createDurableObjectClass(${JSON.stringify(
            name,
          )}, () => engine);`,
        );
      }
      return `${lines.join("\n")}\n`;
    },

    handleHotUpdate({ file, server }) {
      if (
        !file.endsWith(".mbt") &&
        path.basename(file) !== "moon.pkg" &&
        path.basename(file) !== "moon.mod"
      ) {
        return undefined;
      }
      // Invalidate all MoonBit entry modules across Vite environments so `cf dev`
      // recompiles and reloads the Worker cleanly on save.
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
