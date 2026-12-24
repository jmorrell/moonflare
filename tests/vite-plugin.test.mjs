import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { bindings } from "cf/config";
import { validateCloudflareDurableObjectExports } from "../vite-plugin/durable-objects.mjs";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const STARTER_DIR = path.join(ROOT, "examples", "cf-vite-starter");
const DO_RPC_DIR = path.join(ROOT, "examples", "cf-do-rpc");
const DO_SQLITE_DIR = path.join(ROOT, "examples", "cf-do-sqlite");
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

function runCf(args, target, cwd = STARTER_DIR) {
  const res = spawnSync(CF_BIN, args, {
    cwd,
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

function cleanupCloudflareOutput(exampleDir, hadCfDir) {
  const cfDir = path.join(exampleDir, ".cloudflare");
  fs.rmSync(path.join(cfDir, "output"), {
    recursive: true,
    force: true,
  });
  if (!hadCfDir) {
    // Non-recursive rmdir only removes `.cloudflare` when empty, guaranteeing
    // any concurrent `.cloudflare/state` creation is never deleted.
    try {
      fs.rmdirSync(cfDir);
    } catch {
      // ignore ENOTEMPTY / ENOENT
    }
  }
}

describe("moonflare/vite plugin with cf CLI + @cloudflare/vite-plugin v2", () => {
  const starterNodeModules = path.join(STARTER_DIR, "node_modules");
  let createdSymlink = false;
  let hadCfDir = false;

  beforeAll(() => {
    hadCfDir = fs.existsSync(path.join(STARTER_DIR, ".cloudflare"));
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
    cleanupCloudflareOutput(STARTER_DIR, hadCfDir);
  });

  for (const target of ["js", "wasm-gc"]) {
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
          // Minified native JS worker (incl. @router.Router) should stay tiny (under 14 KB gzip).
          expect(jsGzipKb).toBeLessThan(14);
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

describe("struct-based Durable Objects + Workers RPC (examples/cf-do-rpc)", () => {
  const doNodeModules = path.join(DO_RPC_DIR, "node_modules");
  let createdSymlink = false;
  let hadCfDir = false;

  beforeAll(() => {
    hadCfDir = fs.existsSync(path.join(DO_RPC_DIR, ".cloudflare"));
    if (!fs.existsSync(doNodeModules)) {
      fs.symlinkSync(path.join(ROOT, "node_modules"), doNodeModules, "dir");
      createdSymlink = true;
    }
  });

  afterAll(() => {
    if (createdSymlink) {
      fs.rmSync(doNodeModules, { recursive: true, force: true });
    }
    cleanupCloudflareOutput(DO_RPC_DIR, hadCfDir);
  });

  for (const target of ["js", "wasm-gc"]) {
    it(
      `builds examples/cf-do-rpc via \`cf build\` for ${target} and runs DO RPC + storage + in-memory state in workerd`,
      async () => {
        runCf(["build"], target, DO_RPC_DIR);

        const outputRoot = path.join(DO_RPC_DIR, ".cloudflare", "output", "v1");
        const bundleDir = path.join(
          outputRoot,
          "workers",
          "default",
          "bundle",
        );
        const entryPath = path.join(bundleDir, "index.js");
        expect(fs.existsSync(entryPath)).toBe(true);

        const jsBuf = fs.readFileSync(entryPath);
        const manifestModules = {
          "index.js": { type: "esm", contents: jsBuf.toString("utf8") },
        };
        if (target !== "js") {
          const assetsDir = path.join(bundleDir, "assets");
          const wasmFiles = fs.existsSync(assetsDir)
            ? fs.readdirSync(assetsDir).filter((f) => f.endsWith(".wasm"))
            : [];
          expect(wasmFiles.length).toBeGreaterThan(0);
          for (const f of wasmFiles) {
            manifestModules[`assets/${f}`] = {
              type: "wasm",
              contents: new Uint8Array(fs.readFileSync(path.join(assetsDir, f))),
            };
          }
        }

        const workerName = `cf-do-rpc-${target}`;
        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: workerName,
                compatibilityDate: "2026-03-01",
                compatibilityFlags:
                  target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
                env: {
                  ENV_TAG: bindings.text("do-rpc-demo"),
                  COUNTER: {
                    type: "durable-object",
                    worker: workerName,
                    exportName: "Counter",
                  },
                },
                exports: {
                  Counter: {
                    type: "durable-object",
                    storage: "sqlite",
                  },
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
          // 1. Increment room "alpha" via Workers RPC from worker.mbt -> Counter::increment
          const r1 = await mf.dispatchFetch(
            "https://example.com/rooms/alpha/inc?by=3",
            { method: "POST" },
          );
          expect(r1.status).toBe(200);
          expect(await r1.json()).toEqual({ room: "alpha", count: 3 });

          // 2. Increment again: verifies persistent storage + per-instance in-memory state
          const r2 = await mf.dispatchFetch(
            "https://example.com/rooms/alpha/inc?by=2",
            { method: "POST" },
          );
          expect(r2.status).toBe(200);
          expect(await r2.json()).toEqual({ room: "alpha", count: 5 });

          // 3. Read count via zero-arg RPC Counter::get_count
          const r3 = await mf.dispatchFetch("https://example.com/rooms/alpha");
          expect(r3.status).toBe(200);
          expect(await r3.json()).toEqual({ room: "alpha", count: 5 });

          // 4. Read stats via string-arg RPC Counter::get_stats (checks storage + in-memory + env)
          const r4 = await mf.dispatchFetch(
            "https://example.com/rooms/alpha/stats?label=check",
          );
          expect(r4.status).toBe(200);
          expect(await r4.json()).toEqual({
            label: "check",
            count: 5,
            in_memory_calls: 2,
            env_tag: "do-rpc-demo",
          });

          // 5. Verify DO instance isolation on a different room "beta"
          const r5 = await mf.dispatchFetch("https://example.com/rooms/beta");
          expect(r5.status).toBe(200);
          expect(await r5.json()).toEqual({ room: "beta", count: 0 });

          // 6. Invalid ?by query param returns HTTP 400; omitted ?by defaults to 1
          const badBy = await mf.dispatchFetch(
            "https://example.com/rooms/alpha/inc?by=abc",
            { method: "POST" },
          );
          expect(badBy.status).toBe(400);

          const defaultBy = await mf.dispatchFetch(
            "https://example.com/rooms/alpha/inc",
            { method: "POST" },
          );
          expect(defaultBy.status).toBe(200);
          expect(await defaultBy.json()).toEqual({ room: "alpha", count: 6 });

          // 7. Verify direct JS/TS Workers RPC from outside the Worker
          const ns = await mf.getDurableObjectNamespace("COUNTER");
          const directStub = ns.get(ns.idFromName("alpha"));
          expect(await directStub.increment(10)).toBe(16);
          expect(await directStub.get_count()).toBe(16);
        } finally {
          await mf.dispose();
        }
      },
      60_000,
    );
  }

  it(
    "validates examples/cf-do-rpc with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"], "js", DO_RPC_DIR);
      expect(output).toContain("Build complete");
      expect(output).toContain("--dry-run");
    },
    60_000,
  );
});

describe("SQLite-backed Durable Objects (examples/cf-do-sqlite)", () => {
  const sqliteNodeModules = path.join(DO_SQLITE_DIR, "node_modules");
  let createdSymlink = false;
  let hadCfDir = false;

  beforeAll(() => {
    hadCfDir = fs.existsSync(path.join(DO_SQLITE_DIR, ".cloudflare"));
    if (!fs.existsSync(sqliteNodeModules)) {
      fs.symlinkSync(path.join(ROOT, "node_modules"), sqliteNodeModules, "dir");
      createdSymlink = true;
    }
  });

  afterAll(() => {
    if (createdSymlink) {
      fs.rmSync(sqliteNodeModules, { recursive: true, force: true });
    }
    cleanupCloudflareOutput(DO_SQLITE_DIR, hadCfDir);
  });

  for (const target of ["js", "wasm-gc"]) {
    it(
      `builds examples/cf-do-sqlite via \`cf build\` for ${target} and executes SQLite queries in workerd`,
      async () => {
        runCf(["build"], target, DO_SQLITE_DIR);

        const outputRoot = path.join(
          DO_SQLITE_DIR,
          ".cloudflare",
          "output",
          "v1",
        );
        const bundleDir = path.join(
          outputRoot,
          "workers",
          "default",
          "bundle",
        );
        const entryPath = path.join(bundleDir, "index.js");
        expect(fs.existsSync(entryPath)).toBe(true);

        const jsBuf = fs.readFileSync(entryPath);
        const manifestModules = {
          "index.js": { type: "esm", contents: jsBuf.toString("utf8") },
        };
        if (target !== "js") {
          const assetsDir = path.join(bundleDir, "assets");
          const wasmFiles = fs.existsSync(assetsDir)
            ? fs.readdirSync(assetsDir).filter((f) => f.endsWith(".wasm"))
            : [];
          expect(wasmFiles.length).toBeGreaterThan(0);
          for (const f of wasmFiles) {
            manifestModules[`assets/${f}`] = {
              type: "wasm",
              contents: new Uint8Array(fs.readFileSync(path.join(assetsDir, f))),
            };
          }
        }

        const workerName = `cf-do-sqlite-${target}`;
        const mf = new Miniflare({
          workers: [
            {
              config: {
                name: workerName,
                compatibilityDate: "2026-03-01",
                compatibilityFlags:
                  target === "wasm-gc" ? ["wasm_esm_integration_builtins"] : [],
                env: {
                  NOTES: {
                    type: "durable-object",
                    worker: workerName,
                    exportName: "Notes",
                  },
                },
                exports: {
                  Notes: {
                    type: "durable-object",
                    storage: "sqlite",
                  },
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
          // 1. Insert two notes on board "work"
          const c1 = await mf.dispatchFetch(
            "https://example.com/boards/work/notes",
            {
              method: "POST",
              headers: { "content-type": "application/json" },
              body: JSON.stringify({
                title: "Ship SQLite DO",
                body: "Works on JS, WasmGC, and Wasm",
              }),
            },
          );
          expect(c1.status).toBe(201);
          expect(await c1.json()).toEqual({
            id: 1,
            title: "Ship SQLite DO",
            body: "Works on JS, WasmGC, and Wasm",
            done: 0,
          });

          const c2 = await mf.dispatchFetch(
            "https://example.com/boards/work/notes",
            {
              method: "POST",
              headers: { "content-type": "application/json" },
              body: JSON.stringify({ title: "Write docs", body: "Add SQL example" }),
            },
          );
          expect(c2.status).toBe(201);
          expect((await c2.json()).id).toBe(2);

          // 2. Toggle note 1 -> done = 1, and verify missing toggle -> 404
          const t1 = await mf.dispatchFetch(
            "https://example.com/boards/work/notes/1/toggle",
            { method: "POST" },
          );
          expect(t1.status).toBe(200);
          expect((await t1.json()).done).toBe(1);

          const tMissing = await mf.dispatchFetch(
            "https://example.com/boards/work/notes/999/toggle",
            { method: "POST" },
          );
          expect(tMissing.status).toBe(404);

          // 2b. Typed RPC `find_note` (GET /boards/work/notes/:id) + missing 404
          const find1 = await mf.dispatchFetch(
            "https://example.com/boards/work/notes/1",
          );
          expect(find1.status).toBe(200);
          expect(await find1.json()).toEqual({
            id: 1,
            title: "Ship SQLite DO",
            body: "Works on JS, WasmGC, and Wasm",
            done: 1,
          });

          const findMissing = await mf.dispatchFetch(
            "https://example.com/boards/work/notes/999",
          );
          expect(findMissing.status).toBe(404);

          // 2c. Typed RPC `all_notes` ordering + bounded pagination
          const typedAll = await mf.dispatchFetch(
            "https://example.com/boards/work/notes-typed",
          );
          expect(typedAll.status).toBe(200);
          const typedNotes = await typedAll.json();
          expect(typedNotes.map((n) => n.id)).toEqual([1, 2]);
          expect(typedNotes[0].title).toBe("Ship SQLite DO");
          expect(typedNotes[1].title).toBe("Write docs");

          const typedPage = await mf.dispatchFetch(
            "https://example.com/boards/work/notes-typed?limit=1&offset=1",
          );
          expect(typedPage.status).toBe(200);
          expect((await typedPage.json()).map((n) => n.id)).toEqual([2]);

          // 2d. Malformed JSON -> HTTP 400 (not 500) + invalid pagination -> HTTP 400
          const badJson = await mf.dispatchFetch(
            "https://example.com/boards/work/notes",
            {
              method: "POST",
              headers: { "content-type": "application/json" },
              body: "{bad-json",
            },
          );
          expect(badJson.status).toBe(400);
          expect((await badJson.json()).error).toBeTruthy();

          const badLimit = await mf.dispatchFetch(
            "https://example.com/boards/work/notes?limit=999",
          );
          expect(badLimit.status).toBe(400);

          // 3. List notes on "work" (including pagination) vs isolated board "personal"
          const listWork = await mf.dispatchFetch(
            "https://example.com/boards/work/notes",
          );
          expect(listWork.status).toBe(200);
          const listWorkBody = await listWork.json();
          expect(listWorkBody.notes.map((n) => n.id)).toEqual([1, 2]);

          const listWorkPage = await mf.dispatchFetch(
            "https://example.com/boards/work/notes?limit=1&offset=0",
          );
          expect(listWorkPage.status).toBe(200);
          expect((await listWorkPage.json()).notes.map((n) => n.id)).toEqual([1]);

          const listPersonal = await mf.dispatchFetch(
            "https://example.com/boards/personal/notes",
          );
          expect(listPersonal.status).toBe(200);
          expect((await listPersonal.json()).notes).toEqual([]);

          // 4. Stats query + SQLite database_size()
          const statsResp = await mf.dispatchFetch(
            "https://example.com/boards/work/stats",
          );
          expect(statsResp.status).toBe(200);
          const stats = await statsResp.json();
          expect(stats.total).toBe(2);
          expect(stats.completed).toBe(1);
          expect(stats.database_bytes).toBeGreaterThan(0);

          // 5. Delete note 2 and verify count drops to 1
          const del = await mf.dispatchFetch(
            "https://example.com/boards/work/notes/2",
            { method: "DELETE" },
          );
          expect(del.status).toBe(200);
          expect(await del.json()).toEqual({ deleted: true });

          const afterList = await mf.dispatchFetch(
            "https://example.com/boards/work/notes",
          );
          expect((await afterList.json()).notes.length).toBe(1);

          // 6. Direct JS/TS Workers RPC into the SQLite DO
          const ns = await mf.getDurableObjectNamespace("NOTES");
          const directStub = ns.get(ns.idFromName("work"));
          const rpcCreated = await directStub.create_note("From JS RPC", "Direct call");
          expect(rpcCreated.title).toBe("From JS RPC");
        } finally {
          await mf.dispose();
        }
      },
      60_000,
    );
  }

  it("fails loudly if cloudflare.config.ts declares a DO export missing its DurableObject trait impl", async () => {
    await expect(
      validateCloudflareDurableObjectExports({
        pkgDir: DO_SQLITE_DIR,
        allDoNames: [],
      }),
    ).rejects.toThrow(/declares Durable Object export "Notes"/);
    await expect(
      validateCloudflareDurableObjectExports({
        pkgDir: DO_SQLITE_DIR,
        allDoNames: ["Notes"],
      }),
    ).resolves.toBeUndefined();
  });
});
