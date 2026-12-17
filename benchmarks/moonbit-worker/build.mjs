/**
 * Shared build helpers for the MoonBit benchmark workers.
 *
 * Builds the TypeScript baseline and the same MoonBit worker compiled to
 * `js`, `wasm-gc`, and `wasm`, bundles each with the thin `runtime-js` shim,
 * and reports exact raw / gzipped bundle sizes.
 */

import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { bindings as cfBindings } from "cf/config";
import { unstable_startWorker } from "wrangler";
import {
  detectUsedBindings,
  generateDispatcherCode,
  optimizeWasm,
} from "../../vite-plugin/optimize.mjs";
import { withModuleBuildLock } from "../../vite-plugin/shared.mjs";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const ROOT = path.resolve(__dirname, "../..");
export const BUILD_ROOT = path.join(ROOT, "_build/bench-workers");
export const DIST_ROOT = path.join(ROOT, "benchmarks/dist");

const RUNTIME_JS = path.join(ROOT, "runtime-js");
const TS_ENTRY = path.join(ROOT, "benchmarks/ts-worker/src/index.ts");
const MOONBIT_PKG = "benchmarks/moonbit-worker";

const COMPATIBILITY_DATE = "2026-03-01";

function moonEnv() {
  const home = os.homedir();
  const pathParts = [
    path.join(home, ".moon/bin"),
    "/opt/homebrew/bin",
    process.env.PATH || "",
  ];
  return { ...process.env, PATH: pathParts.join(":") };
}

function runMoon(args) {
  const result = withModuleBuildLock(ROOT, () =>
    spawnSync("moon", args, {
      cwd: ROOT,
      env: moonEnv(),
      encoding: "utf8",
    }),
  );
  if (result.status !== 0) {
    throw new Error(
      `moon ${args.join(" ")} failed (exit ${result.status}):\n${result.stdout}\n${result.stderr}`,
    );
  }
  return result.stdout;
}

export function moonVersion() {
  const result = spawnSync("moon", ["version"], {
    cwd: ROOT,
    env: moonEnv(),
    encoding: "utf8",
  });
  return result.status === 0 ? result.stdout.trim().split("\n")[0] : "unknown";
}

function parseArtifactPath(stdout, target) {
  const ext = target === "js" ? "js" : "wasm";
  const matches = [];
  for (const line of String(stdout || "").split(/\r?\n/)) {
    const m = line.match(
      /^\s+\S.*?\s+(?:js|wasm-gc|wasm)\s+(\S+\.(?:js|wasm))\s*$/,
    );
    if (m && m[1].trim().endsWith(`.${ext}`)) {
      matches.push(m[1].trim());
    }
  }
  return matches.length > 0 ? matches[matches.length - 1] : null;
}

function gzipSize(buffer) {
  return zlib.gzipSync(buffer, { level: 9 }).length;
}

function kb(bytes) {
  return Number((bytes / 1024).toFixed(2));
}

function bundleStats(scriptText, wasmBytes) {
  const jsRawBytes = Buffer.byteLength(scriptText, "utf8");
  const jsGzipBytes = gzipSize(Buffer.from(scriptText, "utf8"));
  const wasmRawBytes = wasmBytes ? wasmBytes.byteLength : 0;
  const wasmGzipBytes = wasmBytes ? gzipSize(wasmBytes) : 0;
  const totalRawBytes = jsRawBytes + wasmRawBytes;
  const totalGzipBytes = jsGzipBytes + wasmGzipBytes;
  return {
    jsRawBytes,
    jsRawKb: kb(jsRawBytes),
    jsGzipBytes,
    jsGzipKb: kb(jsGzipBytes),
    wasmRawBytes,
    wasmRawKb: kb(wasmRawBytes),
    wasmGzipBytes,
    wasmGzipKb: kb(wasmGzipBytes),
    totalRawBytes,
    totalRawKb: kb(totalRawBytes),
    totalGzipBytes,
    totalGzipKb: kb(totalGzipBytes),
  };
}

function writeWranglerConfig(dir, worker) {
  const lines = [
    `name = "moonflare-bench-${worker.name}"`,
    `main = "worker.mjs"`,
    `compatibility_date = "${COMPATIBILITY_DATE}"`,
    ...(worker.target === "wasm-gc"
      ? ['compatibility_flags = ["wasm_esm_integration_builtins"]']
      : []),
    "",
    "[[kv_namespaces]]",
    'binding = "BENCH_KV"',
    'id = "bench_kv"',
  ];
  if (worker.usesWasm) {
    lines.push(
      "",
      "[[rules]]",
      'type = "CompiledWasm"',
      'globs = ["**/*.wasm"]',
      "fallthrough = true",
    );
  }
  if (worker.runtimeTag) {
    lines.push("", "[vars]", `RUNTIME_NAME = "${worker.runtimeTag}"`);
  }
  lines.push("");
  fs.writeFileSync(path.join(dir, "wrangler.toml"), lines.join("\n"));
}

function writeDist(worker) {
  const dir = path.join(DIST_ROOT, worker.name);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "worker.mjs"), worker.script);
  if (worker.usesWasm) {
    fs.writeFileSync(
      path.join(dir, worker.wasmFilename || "worker.wasm"),
      worker.wasmBytes,
    );
  }
  writeWranglerConfig(dir, worker);
}

async function bundleSource(source, resolveDir, { external = [] } = {}) {
  const result = await build({
    stdin: {
      contents: source,
      resolveDir,
      loader: "js",
      sourcefile: "worker-entry.mjs",
    },
    bundle: true,
    format: "esm",
    target: "es2022",
    platform: "neutral",
    minify: true,
    write: false,
    external,
  });
  return result.outputFiles[0].text;
}

/**
 * Build all four locally runnable benchmark workers.
 */
export async function buildWorkers({
  emitDist = false,
  includeRust = false,
  includeSharpFlare = false,
  sharpFlareDir = process.env.SHARPFLARE_DIR || "",
} = {}) {
  fs.mkdirSync(BUILD_ROOT, { recursive: true });
  const workers = [];

  // 1. TypeScript baseline.
  {
    const tsResult = await build({
      entryPoints: [TS_ENTRY],
      bundle: true,
      format: "esm",
      target: "es2022",
      platform: "neutral",
      minify: true,
      write: false,
    });
    const script = tsResult.outputFiles[0].text;
    const dir = path.join(BUILD_ROOT, "typescript");
    fs.mkdirSync(dir, { recursive: true });
    const scriptPath = path.join(dir, "worker.mjs");
    fs.writeFileSync(scriptPath, script);
    const worker = {
      name: "typescript",
      label: "TypeScript (V8 JS)",
      target: "js",
      usesWasm: false,
      script,
      scriptPath,
      buildDir: dir,
      runtimeTag: null,
      bundle: bundleStats(script, null),
    };
    workers.push(worker);
  }

  // 2-4. Same MoonBit worker compiled to all three targets.
  const specs = [
    {
      name: "moonbit-js",
      label: "MoonBit (JS)",
      target: "js",
      artifact: (root) =>
        path.join(
          root,
          "_build/js/release/build/jmorrell/moonflare_benchmarks/moonbit-worker/moonbit-worker.js",
        ),
    },
    {
      name: "moonbit-wasm-gc",
      label: "MoonBit (WasmGC)",
      target: "wasm-gc",
      artifact: (root) =>
        path.join(
          root,
          "_build/wasm-gc/release/build/jmorrell/moonflare_benchmarks/moonbit-worker/moonbit-worker.wasm",
        ),
    },
  ];

  for (const spec of specs) {
    const buildStdout = runMoon([
      "build",
      "--release",
      "--target",
      spec.target,
      MOONBIT_PKG,
    ]);
    const artifactPath =
      parseArtifactPath(buildStdout, spec.target) || spec.artifact(ROOT);
    if (!fs.existsSync(artifactPath)) {
      throw new Error(`MoonBit build artifact not found: ${artifactPath}`);
    }
    const dir = path.join(BUILD_ROOT, spec.name);
    fs.mkdirSync(dir, { recursive: true });

    let script;
    let wasmBytes = null;
    const bindingGroups = detectUsedBindings(artifactPath);
    const dispatcherLines = generateDispatcherCode(RUNTIME_JS, bindingGroups);
    if (spec.target === "js") {
      const source = [
        `import { mf_init } from ${JSON.stringify(artifactPath)};`,
        `import { createNativeJsWorker } from ${JSON.stringify(
          path.join(RUNTIME_JS, "native-js-worker.mjs"),
        )};`,
        "export default createNativeJsWorker(mf_init, { addServerTiming: true });",
      ].join("\n");
      script = await bundleSource(source, dir);
    } else {
      const wasmOutPath = path.join(dir, "worker.wasm");
      fs.copyFileSync(artifactPath, wasmOutPath);
      optimizeWasm(wasmOutPath, { enabled: true });
      wasmBytes = fs.readFileSync(wasmOutPath);
      const source = [
        'import wasmModule from "./worker.wasm";',
        `import { createWasmEngineWith } from ${JSON.stringify(
          path.join(RUNTIME_JS, "wasm-engine.mjs"),
        )};`,
        `import { createCfSysImports } from ${JSON.stringify(
          path.join(RUNTIME_JS, "cf-sys-bridge.generated.mjs"),
        )};`,
        ...dispatcherLines,
        `import { createWorker } from ${JSON.stringify(
          path.join(RUNTIME_JS, "shim.mjs"),
        )};`,
        "const engine = createWasmEngineWith(wasmModule, __mf_hostDispatch, { cfSysFactory: createCfSysImports });",
        "export default createWorker({ engine, addServerTiming: true });",
      ].join("\n");
      script = await bundleSource(source, dir, { external: ["./worker.wasm"] });
    }

    const scriptPath = path.join(dir, "worker.mjs");
    fs.writeFileSync(scriptPath, script);
    const worker = {
      name: spec.name,
      label: spec.label,
      target: spec.target,
      usesWasm: spec.target !== "js",
      script,
      scriptPath,
      wasmPath: spec.target !== "js" ? path.join(dir, "worker.wasm") : null,
      wasmBytes,
      buildDir: dir,
      runtimeTag: spec.name,
      bundle: bundleStats(script, wasmBytes),
    };
    workers.push(worker);
  }

  // 5. Rust (workers-rs) if requested and compiled artifact exists or worker-build is installed.
  if (includeRust) {
    const rustDir = path.join(ROOT, "benchmarks/rust-worker");
    const rustJsPath = path.join(rustDir, "build/index.js");
    const rustWasmPath = path.join(rustDir, "build/index_bg.wasm");
    if (!fs.existsSync(rustJsPath) || !fs.existsSync(rustWasmPath)) {
      const env = {
        ...process.env,
        PATH: `/opt/homebrew/opt/rustup/bin:${process.env.HOME}/.cargo/bin:/opt/homebrew/bin:${process.env.PATH || ""}`,
      };
      spawnSync("worker-build", ["--release"], {
        cwd: rustDir,
        env,
        stdio: "ignore",
      });
    }
    if (fs.existsSync(rustJsPath) && fs.existsSync(rustWasmPath)) {
      const script = fs.readFileSync(rustJsPath, "utf8");
      const wasmBytes = fs.readFileSync(rustWasmPath);
      const dir = path.join(BUILD_ROOT, "rust");
      fs.mkdirSync(dir, { recursive: true });
      const scriptPath = path.join(dir, "worker.mjs");
      fs.writeFileSync(scriptPath, script);
      fs.writeFileSync(path.join(dir, "index_bg.wasm"), wasmBytes);
      workers.push({
        name: "rust",
        label: "Rust (workers-rs)",
        target: "wasm",
        usesWasm: true,
        useWranglerWorkerd: true,
        wasmFilename: "index_bg.wasm",
        script,
        scriptPath,
        wasmPath: path.join(dir, "index_bg.wasm"),
        wasmBytes,
        buildDir: dir,
        runtimeTag: null,
        bundle: bundleStats(script, wasmBytes),
      });
    }
  }

  // 6-7. SharpFlare (net10.0-netwasm and net12.0-wasi) when built SharpFlare artifacts are available.
  if (includeSharpFlare && sharpFlareDir && fs.existsSync(sharpFlareDir)) {
    const sfSpecs = [
      {
        name: "sharpflare-netwasm",
        label: "SharpFlare (net10.0-netwasm)",
        workerOutDir: path.join(sharpFlareDir, "benchmarks/csharp-worker/build/worker"),
        wasmFilename: "BenchCSharpWorker.wasm",
      },
      {
        name: "sharpflare-wasi",
        label: "SharpFlare (net12.0-wasi)",
        workerOutDir: path.join(sharpFlareDir, "benchmarks/csharp-wasi-worker/build/worker"),
        wasmFilename: "BenchCSharpWasiWorker.wasm",
      },
    ];
    for (const sf of sfSpecs) {
      const shimPath = path.join(sf.workerOutDir, "shim.mjs");
      const wasmSrcPath = path.join(sf.workerOutDir, sf.wasmFilename);
      if (!fs.existsSync(shimPath) || !fs.existsSync(wasmSrcPath)) continue;
      const bundled = await build({
        entryPoints: [shimPath],
        bundle: true,
        format: "esm",
        target: "es2022",
        platform: "neutral",
        minify: true,
        write: false,
        external: [`./${sf.wasmFilename}`, "cloudflare:*"],
      });
      const script = bundled.outputFiles[0].text;
      const wasmBytes = fs.readFileSync(wasmSrcPath);
      const dir = path.join(BUILD_ROOT, sf.name);
      fs.mkdirSync(dir, { recursive: true });
      const scriptPath = path.join(dir, "worker.mjs");
      fs.writeFileSync(scriptPath, script);
      fs.writeFileSync(path.join(dir, sf.wasmFilename), wasmBytes);
      workers.push({
        name: sf.name,
        label: sf.label,
        target: "wasm",
        usesWasm: true,
        useWranglerWorkerd: true,
        wasmFilename: sf.wasmFilename,
        script,
        scriptPath,
        wasmPath: path.join(dir, sf.wasmFilename),
        wasmBytes,
        buildDir: dir,
        runtimeTag: null,
        bundle: bundleStats(script, wasmBytes),
      });
    }
  }

  for (const worker of workers) {
    writeWranglerConfig(worker.buildDir, worker);
  }

  if (emitDist) {
    for (const worker of workers) {
      writeDist(worker);
    }
  }

  return workers;
}

/**
 * Miniflare options for a built worker. Wasm targets are loaded from the
 * prebundle directory with a CompiledWasm module rule, matching Wrangler.
 */
export function miniflareOptions(worker, { bindings = {}, ...rest } = {}) {
  const env = {
    BENCH_KV: cfBindings.kv(),
  };
  if (worker.runtimeTag) {
    env.RUNTIME_NAME = cfBindings.text(String(worker.runtimeTag));
  }
  for (const [k, v] of Object.entries(bindings)) {
    env[k] = typeof v === "string" ? cfBindings.text(v) : v;
  }

  const modules = {
    "worker.mjs": { type: "esm", contents: worker.script },
  };
  if (worker.usesWasm && worker.wasmBytes) {
    modules[worker.wasmFilename || "worker.wasm"] = {
      type: "wasm",
      contents: new Uint8Array(worker.wasmBytes),
    };
  }

  return {
    ...rest,
    workers: [
      {
        config: {
          name: `bench-${worker.name}`,
          compatibilityDate: COMPATIBILITY_DATE,
          compatibilityFlags:
            worker.target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
          env,
          manifest: {
            mainModule: "worker.mjs",
            modules,
          },
        },
      },
    ],
  };
}

export function createMiniflare(worker, options = {}) {
  return new Miniflare(miniflareOptions(worker, options));
}

export async function getFreePort() {
  return await new Promise((resolve, reject) => {
    const server = net.createServer();
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      const port = typeof address === "object" && address ? address.port : 0;
      server.close((err) => {
        if (err) reject(err);
        else resolve(port);
      });
    });
  });
}

/**
 * Create a Miniflare instance with a direct workerd socket and return its
 * base URL. Direct sockets keep TCP connections alive and avoid ephemeral
 * port exhaustion during high-throughput local benchmarks (Miniflare's
 * `dispatchFetch()` resets connections on every request).
 */
export async function createWranglerWorkerServer(worker) {
  const handle = await unstable_startWorker({
    config: path.join(worker.buildDir, "wrangler.toml"),
    dev: {
      server: { hostname: "127.0.0.1", port: 0 },
      inspector: false,
      persist: false,
      liveReload: false,
      logLevel: "none",
    },
  });
  const urlObj = await handle.url;
  const url = urlObj.href.replace(/\/+$/, "");
  return { mf: handle, url };
}

export async function createMiniflareWithDirectUrl(worker, options = {}) {
  if (worker.useWranglerWorkerd) {
    return createWranglerWorkerServer(worker);
  }
  const port = await getFreePort();
  const mf = createMiniflare(worker, {
    ...options,
    host: "127.0.0.1",
    port,
  });
  try {
    const url = await mf.ready;
    return { mf, url: url.origin };
  } catch (err) {
    await mf.dispose();
    throw err;
  }
}
