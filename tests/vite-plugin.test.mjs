import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { bindings } from "cf/config";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const STARTER_DIR = path.join(ROOT, "examples", "cf-vite-starter");
const CF_BIN = path.join(ROOT, "node_modules", ".bin", "cf");

function cfEnv(target) {
  const home = process.env.HOME || "";
  const extra = [
    path.join(home, ".moon", "bin"),
    path.join(ROOT, "node_modules", ".bin"),
    "/opt/homebrew/bin",
    process.env.PATH || "",
  ];
  return {
    ...process.env,
    PATH: extra.filter(Boolean).join(path.delimiter),
    MOONFLARE_TARGET: target,
  };
}

function runCf(args, target) {
  const res = spawnSync(CF_BIN, args, {
    cwd: STARTER_DIR,
    env: cfEnv(target),
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
  });
  if (res.status !== 0) {
    throw new Error(
      `cf ${args.join(" ")} (target=${target}) failed (exit ${res.status}):\n${res.stdout}\n${res.stderr}`,
    );
  }
  return `${res.stdout}\n${res.stderr}`;
}

describe("moonflare/vite plugin with cf CLI + @cloudflare/vite-plugin v2", () => {
  const starterNodeModules = path.join(STARTER_DIR, "node_modules");
  let createdSymlink = false;

  beforeAll(() => {
    if (!fs.existsSync(starterNodeModules)) {
      fs.symlinkSync(
        path.join(ROOT, "node_modules"),
        starterNodeModules,
        "dir",
      );
      createdSymlink = true;
    }
  });

  afterAll(() => {
    if (createdSymlink) {
      fs.rmSync(starterNodeModules, { recursive: true, force: true });
    }
    fs.rmSync(path.join(STARTER_DIR, ".cloudflare"), {
      recursive: true,
      force: true,
    });
  });

  for (const target of ["js", "wasm-gc", "wasm"]) {
    it(
      `builds examples/cf-vite-starter via \`cf build\` for ${target} and runs the Build Output in workerd`,
      async () => {
        runCf(["build"], target);

        const outputRoot = path.join(STARTER_DIR, ".cloudflare", "output", "v1");
        const configPath = path.join(outputRoot, "config.json");
        const bundleDir = path.join(
          outputRoot,
          "workers",
          "default",
          "bundle",
        );
        const entryPath = path.join(bundleDir, "index.js");

        expect(fs.existsSync(configPath)).toBe(true);
        expect(fs.existsSync(entryPath)).toBe(true);

        const jsBuf = fs.readFileSync(entryPath);
        const jsGzipKb = zlib.gzipSync(jsBuf).byteLength / 1024;
        if (target === "js") {
          // Minified native JS worker should stay tiny (well under 8 KB gzip).
          expect(jsGzipKb).toBeLessThan(8);
        } else {
          const assetsDir = path.join(bundleDir, "assets");
          const wasmFiles = fs.existsSync(assetsDir)
            ? fs.readdirSync(assetsDir).filter((f) => f.endsWith(".wasm"))
            : [];
          expect(wasmFiles.length).toBeGreaterThan(0);
        }

        const manifestModules = {
          "index.js": { type: "esm", contents: jsBuf.toString("utf8") },
        };
        if (target !== "js") {
          const assetsDir = path.join(bundleDir, "assets");
          for (const f of fs.readdirSync(assetsDir)) {
            if (f.endsWith(".wasm")) {
              manifestModules[`assets/${f}`] = {
                type: "wasm",
                contents: new Uint8Array(fs.readFileSync(path.join(assetsDir, f))),
              };
            }
          }
        }

        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: `cf-starter-${target}`,
                compatibilityDate: "2026-03-01",
                compatibilityFlags:
                  target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
                env: {
                  GREETING: bindings.text("hello-from-cf-config"),
                },
                manifest: {
                  mainModule: "index.js",
                  modules: manifestModules,
                },
              },
            },
          ],
        });

        try {
          const r1 = await mf.dispatchFetch("https://example.com/");
          expect(r1.status).toBe(200);
          expect(await r1.text()).toBe("Hello from MoonFlare + cf + Vite!");

          const r2 = await mf.dispatchFetch("https://example.com/json");
          expect(r2.status).toBe(200);
          expect(await r2.json()).toEqual({
            ok: true,
            greeting: "hello-from-cf-config",
          });

          const r3 = await mf.dispatchFetch("https://example.com/echo", {
            method: "POST",
            body: "cf-vite-roundtrip",
          });
          expect(r3.status).toBe(200);
          expect(await r3.text()).toBe("cf-vite-roundtrip");

          const r4 = await mf.dispatchFetch("https://example.com/missing");
          expect(r4.status).toBe(404);
        } finally {
          await mf.dispose();
        }
      },
      60_000,
    );
  }

  it(
    "validates examples/cf-vite-starter with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"], "js");
      expect(output).toContain("Build complete");
      expect(output).toContain("--dry-run");
    },
    60_000,
  );
});
