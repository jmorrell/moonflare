import { describe, it, expect, beforeAll, afterAll } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";
import { Miniflare } from "miniflare";
import { buildWorker } from "../cli/src/build.mjs";
import { scaffoldProject } from "../cli/src/scaffold.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const CLI = path.join(REPO_ROOT, "cli", "bin", "moonflare.mjs");
const packageJson = JSON.parse(
  fs.readFileSync(path.join(REPO_ROOT, "package.json"), "utf8"),
);

function cliEnv() {
  const env = { ...process.env };
  const moonBin = path.join(os.homedir(), ".moon", "bin");
  const parts = (env.PATH || "").split(path.delimiter);
  if (!parts.includes(moonBin)) {
    env.PATH = `${moonBin}${path.delimiter}${env.PATH || ""}`;
  }
  return env;
}

function runCli(args, options = {}) {
  return spawnSync(process.execPath, [CLI, ...args], {
    cwd: options.cwd || REPO_ROOT,
    encoding: "utf8",
    env: cliEnv(),
    ...options,
  });
}

describe("moonflare CLI", () => {
  let tmpRoot;

  beforeAll(() => {
    tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cli-test-"));
  });

  afterAll(() => {
    if (tmpRoot) fs.rmSync(tmpRoot, { recursive: true, force: true });
  });

  it("prints help and version and is executable", () => {
    const help = runCli(["--help"]);
    expect(help.status).toBe(0);
    expect(help.stdout).toContain("moonflare");
    for (const word of [
      "new",
      "build",
      "dev",
      "deploy",
      "--template",
      "--target",
      "--dry-run",
    ]) {
      expect(help.stdout).toContain(word);
    }

    const version = runCli(["--version"]);
    expect(version.status).toBe(0);
    expect(version.stdout.trim()).toBe(packageJson.version);

    const stat = fs.statSync(CLI);
    expect(stat.mode & 0o111).not.toBe(0);
  });

  it("scaffolds minimal, api, and full templates with `moonflare new`", () => {
    const expectedFiles = [
      "moon.mod",
      "moon.pkg",
      "worker.mbt",
      "wrangler.toml",
      "package.json",
      ".gitignore",
      "moon.work",
    ];

    for (const template of ["minimal", "api", "full"]) {
      const dir = path.join(tmpRoot, `new-${template}`);
      const result = runCli([
        "new",
        dir,
        "--name",
        `app-${template}`,
        "--template",
        template,
      ]);
      expect(result.status, result.stderr).toBe(0);
      expect(result.stdout).toContain(`Created ${template} MoonFlare project`);

      for (const file of expectedFiles) {
        expect(fs.existsSync(path.join(dir, file)), `${template}: ${file}`).toBe(
          true,
        );
      }

      const moonMod = fs.readFileSync(path.join(dir, "moon.mod"), "utf8");
      expect(moonMod).toContain(`name = "app-${template}"`);
      expect(moonMod).toContain("jmorrell/moonflare@0.1.0");

      const moonPkg = fs.readFileSync(path.join(dir, "moon.pkg"), "utf8");
      const worker = fs.readFileSync(path.join(dir, "worker.mbt"), "utf8");

      if (template === "minimal") {
        expect(moonPkg).not.toContain('pkgtype(kind: "foreign_library")');
        expect(moonPkg).toContain('"jmorrell/moonflare/src/http"');
        expect(moonPkg).toContain('"jmorrell/moonflare/src/runtime"');
        expect(worker).toContain("pub async fn fetch(");
        expect(worker).toContain("@http.Response::text");
        expect(worker).not.toContain("#export_name");
        expect(worker).not.toContain("mf_init");
        expect(worker).not.toContain("mf_dispatch");
        expect(worker).not.toContain("mf_resolve");
      } else {
        expect(moonPkg).toContain('pkgtype(kind: "foreign_library")');
        expect(moonPkg).toContain('"js": { "format": "esm" }');
        expect(moonPkg).toContain(
          '"wasm-gc": { "export-memory-name": "memory" }',
        );
        expect(moonPkg).toContain(
          '"wasm": { "export-memory-name": "memory", "heap-start-address": 131072 }',
        );
        expect(worker).toContain('#export_name("mf_init")');
        expect(worker).toContain('#export_name("mf_dispatch")');
        expect(worker).toContain('#export_name("mf_resolve")');
        expect(worker).toContain("@runtime.dispatch");
        expect(worker).toContain("@runtime.resolve");
      }

      if (template === "minimal") {
        // Checked above.
      } else if (template === "api") {
        expect(worker).toContain("@router.Router::new");
        expect(worker).toContain("/users/:id");
        expect(worker).toContain('router.post("/echo"');
        expect(worker).toContain('@bindings.kv(env, "MY_KV")');
        expect(worker).toContain("@bindings.fetch");
      } else {
        expect(worker).toContain("@router.Router::new");
        expect(worker).toContain('@bindings.kv(env, "MY_KV")');
        expect(worker).toContain('@bindings.d1(env, "DB")');
        expect(worker).toContain('@bindings.r2(env, "BUCKET")');
        expect(worker).toContain("on_durable_object_fetch");
        expect(worker).toContain('"Counter"');
        expect(worker).toContain("@bindings.on_queue");
        expect(worker).toContain("@bindings.on_scheduled");
      }

      const wrangler = fs.readFileSync(path.join(dir, "wrangler.toml"), "utf8");
      expect(wrangler).toContain(`name = "app-${template}"`);
      expect(wrangler).toContain('main = "dist/js/worker.mjs"');
      expect(wrangler).toContain('compatibility_date = "2026-03-01"');
      if (template === "api") {
        expect(wrangler).toContain("[[kv_namespaces]]");
        expect(wrangler).toContain('binding = "MY_KV"');
      }
      if (template === "full") {
        expect(wrangler).toContain("[[kv_namespaces]]");
        expect(wrangler).toContain("[[d1_databases]]");
        expect(wrangler).toContain("[[r2_buckets]]");
        expect(wrangler).toContain("[[durable_objects.bindings]]");
        expect(wrangler).toContain('class_name = "Counter"');
        expect(wrangler).toContain("[[queues.producers]]");
        expect(wrangler).toContain("[[queues.consumers]]");
        expect(wrangler).toContain("[triggers]");
        expect(wrangler).toContain("crons");
      }

      const pkg = JSON.parse(
        fs.readFileSync(path.join(dir, "package.json"), "utf8"),
      );
      expect(pkg.name).toBe(`app-${template}`);
      expect(pkg.scripts.build).toBe("moonflare build");
      expect(pkg.scripts.dev).toBe("moonflare dev");
      expect(pkg.scripts.deploy).toBe("moonflare deploy");

      const gitignore = fs.readFileSync(path.join(dir, ".gitignore"), "utf8");
      expect(gitignore).toContain("_build/");
      expect(gitignore).toContain("dist/");
      expect(gitignore).toContain("node_modules/");

      const moonWork = fs.readFileSync(path.join(dir, "moon.work"), "utf8");
      expect(moonWork).toContain(path.resolve(REPO_ROOT));
    }
  });

  it("scaffoldProject validates templates and only writes moon.work when given a moonflarePath", () => {
    expect(() =>
      scaffoldProject({
        targetDir: path.join(tmpRoot, "bad-template"),
        template: "nope",
      }),
    ).toThrow(/template/i);

    const dir = path.join(tmpRoot, "no-moon-work");
    const result = scaffoldProject({
      targetDir: dir,
      name: "no-moon-work",
      template: "minimal",
    });
    expect(result.name).toBe("no-moon-work");
    expect(fs.existsSync(path.join(dir, "worker.mbt"))).toBe(true);
    expect(fs.existsSync(path.join(dir, "moon.work"))).toBe(false);
  });

  it("rejects unknown build targets", async () => {
    await expect(
      buildWorker({
        pkgDir: tmpRoot,
        target: "native",
        outDir: path.join(tmpRoot, "bad-target"),
      }),
    ).rejects.toThrow(/Unknown target/);
  });

  it(
    "builds a MoonBit worker for js, wasm-gc, and wasm and runs each in workerd",
    async () => {
      const pkgDir = path.join(tmpRoot, "e2e-worker");
      scaffoldProject({
        targetDir: pkgDir,
        name: "cli-e2e",
        template: "minimal",
        moonflarePath: REPO_ROOT,
      });

      const baseOut = path.join(pkgDir, "dist");

      for (const target of ["js", "wasm-gc", "wasm"]) {
        const meta = await buildWorker({
          pkgDir,
          target,
          outDir: baseOut,
          workerName: `cli-e2e-${target}`,
          durableObjects: ["Counter"],
          addServerTiming: target === "js",
        });

        expect(meta.target).toBe(target);
        expect(meta.outDir).toBe(path.join(baseOut, target));
        expect(meta.workerEntry).toBe(
          path.join(baseOut, target, "worker.mjs"),
        );
        expect(meta.wranglerToml).toBe(
          path.join(baseOut, target, "wrangler.toml"),
        );
        expect(fs.existsSync(meta.workerEntry)).toBe(true);
        expect(fs.existsSync(meta.wranglerToml)).toBe(true);

        const workerText = fs.readFileSync(meta.workerEntry, "utf8");
        expect(workerText).toMatch(/export\s*\{[^}]*\bCounter\b/);
        expect(workerText).toContain("Counter");
        expect(workerText).toMatch(/\bdefault\b/);

        const wranglerText = fs.readFileSync(meta.wranglerToml, "utf8");
        expect(wranglerText).toContain(`name = "cli-e2e-${target}"`);
        expect(wranglerText).toContain('main = "worker.mjs"');
        expect(wranglerText).toContain(
          'compatibility_date = "2026-03-01"',
        );
        expect(wranglerText).toContain("[[durable_objects.bindings]]");
        expect(wranglerText).toContain('name = "COUNTER"');
        expect(wranglerText).toContain('class_name = "Counter"');

        const jsBuffer = fs.readFileSync(meta.workerEntry);
        const expectedJsGzip = zlib.gzipSync(jsBuffer).byteLength;
        expect(meta.sizes.jsRawBytes).toBe(jsBuffer.byteLength);
        expect(meta.sizes.jsGzipBytes).toBe(expectedJsGzip);

        if (target === "js") {
          expect(meta.wasmFile).toBeNull();
          expect(meta.sizes.wasmRawBytes).toBe(0);
          expect(meta.sizes.wasmGzipBytes).toBe(0);
          expect(meta.sizes.totalRawBytes).toBe(meta.sizes.jsRawBytes);
          expect(meta.sizes.totalGzipBytes).toBe(meta.sizes.jsGzipBytes);
        } else {
          expect(meta.wasmFile).toBe(
            path.join(baseOut, target, "worker.wasm"),
          );
          expect(fs.existsSync(meta.wasmFile)).toBe(true);
          const wasmBuffer = fs.readFileSync(meta.wasmFile);
          expect(Array.from(wasmBuffer.subarray(0, 4))).toEqual([
            0x00, 0x61, 0x73, 0x6d,
          ]);
          expect(meta.sizes.wasmRawBytes).toBe(wasmBuffer.byteLength);
          expect(meta.sizes.wasmGzipBytes).toBe(
            zlib.gzipSync(wasmBuffer).byteLength,
          );
          expect(meta.sizes.totalRawBytes).toBe(
            meta.sizes.jsRawBytes + meta.sizes.wasmRawBytes,
          );
          expect(meta.sizes.totalGzipBytes).toBe(
            meta.sizes.jsGzipBytes + meta.sizes.wasmGzipBytes,
          );
        }

        const mfOptions = {
          modules: true,
          scriptPath: meta.workerEntry,
          modulesRoot: meta.outDir,
          compatibilityDate: "2026-03-01",
        };
        if (target !== "js") {
          mfOptions.modulesRules = [
            { type: "ESModule", include: ["**/*.mjs"] },
            { type: "CompiledWasm", include: ["**/*.wasm"] },
          ];
        }

        const mf = new Miniflare(mfOptions);
        try {
          const res = await mf.dispatchFetch("https://example.com/");
          expect(res.status).toBe(200);
          expect(await res.text()).toBe("Hello from MoonFlare!");
          if (target === "js") {
            expect(res.headers.get("server-timing")).toMatch(
              /^handler;dur=/,
            );
          }

          const jsonRes = await mf.dispatchFetch(
            "https://example.com/json",
          );
          expect(jsonRes.status).toBe(200);
          expect(await jsonRes.json()).toEqual({
            framework: "moonflare",
            ok: true,
          });

          const missing = await mf.dispatchFetch(
            "https://example.com/missing",
          );
          expect(missing.status).toBe(404);
        } finally {
          await mf.dispose();
        }
      }
    },
    180000,
  );

  it(
    "builds a zero-boilerplate `moonflare new --template minimal` worker for all targets and runs it in workerd",
    async () => {
      const pkgDir = path.join(tmpRoot, "zero-boilerplate-minimal");
      const created = runCli([
        "new",
        pkgDir,
        "--name",
        "zero-boilerplate",
        "--template",
        "minimal",
      ]);
      expect(created.status, created.stderr).toBe(0);

      const workerSource = fs.readFileSync(
        path.join(pkgDir, "worker.mbt"),
        "utf8",
      );
      expect(workerSource).toContain("pub async fn fetch(");
      expect(workerSource).not.toContain("#export_name");

      const baseOut = path.join(pkgDir, "dist");
      for (const target of ["js", "wasm-gc", "wasm"]) {
        const meta = await buildWorker({
          pkgDir,
          target,
          outDir: baseOut,
          workerName: `zero-boilerplate-${target}`,
          quiet: true,
        });

        const leftovers = fs
          .readdirSync(pkgDir)
          .filter((name) => name.startsWith(".moonflare_entry_"));
        expect(leftovers, `leftover hidden wrappers after ${target}`).toEqual(
          [],
        );
        const bridgeLeftovers = fs
          .readdirSync(pkgDir)
          .filter((name) => name.startsWith("moonflare_entry_"));
        expect(bridgeLeftovers, `leftover wrapper bridges after ${target}`).toEqual(
          [],
        );

        const mfOptions = {
          modules: true,
          scriptPath: meta.workerEntry,
          modulesRoot: meta.outDir,
          compatibilityDate: "2026-03-01",
        };
        if (target !== "js") {
          mfOptions.modulesRules = [
            { type: "ESModule", include: ["**/*.mjs"] },
            { type: "CompiledWasm", include: ["**/*.wasm"] },
          ];
        }

        const mf = new Miniflare(mfOptions);
        try {
          const res = await mf.dispatchFetch("https://example.com/");
          expect(res.status).toBe(200);
          expect(await res.text()).toBe("Hello from MoonFlare!");

          const jsonRes = await mf.dispatchFetch(
            "https://example.com/json",
          );
          expect(jsonRes.status).toBe(200);
          expect(await jsonRes.json()).toEqual({
            framework: "moonflare",
            ok: true,
          });

          const missing = await mf.dispatchFetch(
            "https://example.com/missing",
          );
          expect(missing.status).toBe(404);
        } finally {
          await mf.dispose();
        }
      }
    },
    240000,
  );

  it(
    "supports `moonflare build --target all` with DO exports and server timing",
    () => {
      const pkgDir = path.join(tmpRoot, "cli-build-all");
      scaffoldProject({
        targetDir: pkgDir,
        name: "cli-build-all",
        template: "minimal",
        moonflarePath: REPO_ROOT,
      });
      const outDir = path.join(tmpRoot, "cli-build-all-dist");

      const result = runCli(
        [
          "build",
          "--pkg",
          pkgDir,
          "--target",
          "all",
          "--out",
          outDir,
          "--do",
          "Counter,ChatRoom",
          "--server-timing",
        ],
        { timeout: 120000 },
      );
      expect(result.status, result.stderr).toBe(0);
      expect(result.stdout).toContain("MoonFlare js build");
      expect(result.stdout).toContain("MoonFlare wasm-gc build");
      expect(result.stdout).toContain("MoonFlare wasm build");
      expect(result.stdout).toContain("GZIP");

      for (const target of ["js", "wasm-gc", "wasm"]) {
        const dir = path.join(outDir, target);
        expect(fs.existsSync(path.join(dir, "worker.mjs"))).toBe(true);
        const wrangler = fs.readFileSync(
          path.join(dir, "wrangler.toml"),
          "utf8",
        );
        expect(wrangler).toContain('class_name = "Counter"');
        expect(wrangler).toContain('name = "COUNTER"');
        expect(wrangler).toContain('class_name = "ChatRoom"');
        expect(wrangler).toContain('name = "CHAT_ROOM"');
        if (target === "js") {
          expect(fs.existsSync(path.join(dir, "worker.wasm"))).toBe(false);
        } else {
          expect(fs.existsSync(path.join(dir, "worker.wasm"))).toBe(true);
          expect(fs.existsSync(path.join(dir, "worker.mjs"))).toBe(true);
        }
      }
    },
    180000,
  );

  it(
    "supports `moonflare deploy --dry-run` without publishing",
    () => {
      const pkgDir = path.join(tmpRoot, "cli-deploy-dry");
      scaffoldProject({
        targetDir: pkgDir,
        name: "cli-deploy-dry",
        template: "minimal",
        moonflarePath: REPO_ROOT,
      });
      const outDir = path.join(tmpRoot, "cli-deploy-dry-dist");

      const result = runCli(
        [
          "deploy",
          "--pkg",
          pkgDir,
          "--target",
          "js",
          "--out",
          outDir,
          "--dry-run",
        ],
        { timeout: 120000 },
      );
      expect(result.status, result.stderr).toBe(0);
      expect(result.stdout).toContain("dry run:");
      expect(fs.existsSync(path.join(outDir, "js", "worker.mjs"))).toBe(
        true,
      );
    },
    180000,
  );
});
