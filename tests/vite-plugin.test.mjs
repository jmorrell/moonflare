import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { bindings } from "cf/config";
import { build as esbuild } from "esbuild";
import { validateCloudflareConfigExports } from "../vite-plugin/durable-objects.mjs";
import { moonflare } from "../vite-plugin/index.mjs";
import { compileMoonbitPackage } from "../vite-plugin/shared.mjs";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const STARTER_DIR = path.join(ROOT, "examples", "cf-vite-starter");
const DO_RPC_DIR = path.join(ROOT, "examples", "cf-do-rpc");
const DO_SQLITE_DIR = path.join(ROOT, "examples", "cf-do-sqlite");
const CF_BIN = path.join(ROOT, "node_modules", ".bin", "cf");

function cfEnv() {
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
  };
}

function runCf(args, cwd = STARTER_DIR) {
  const res = spawnSync(CF_BIN, args, {
    cwd,
    env: cfEnv(),
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
  });
  if (res.status !== 0) {
    throw new Error(
      `cf ${args.join(" ")} failed (exit ${res.status}):\n${res.stdout}\n${res.stderr}`,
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

  it(
    "builds examples/cf-vite-starter via `cf build` for js and runs the Build Output in workerd",
    async () => {
      runCf(["build"]);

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
      const jsText = jsBuf.toString("utf8");
      const jsGzipKb = zlib.gzipSync(jsBuf).byteLength / 1024;
      // Minified native JS worker (incl. @router.Router) should stay tiny (under 16 KB gzip).
      expect(jsGzipKb).toBeLessThan(16);

      // Default release builds emit full chained .mbt -> .js -> bundled Worker sourcemaps.
      expect(jsText).toMatch(/\/\/# sourceMappingURL=index\.js\.map\s*$/);
      const mapPath = path.join(bundleDir, "index.js.map");
      expect(fs.existsSync(mapPath)).toBe(true);
      const sourceMap = JSON.parse(fs.readFileSync(mapPath, "utf8"));
      expect(sourceMap.version).toBe(3);
      expect(sourceMap.mappings.length).toBeGreaterThan(0);
      const mbtSources = sourceMap.sources.filter((s) => s.endsWith(".mbt"));
      expect(mbtSources.length).toBeGreaterThan(0);
      const workerMapIndices = sourceMap.sources
        .map((s, i) => [s, i])
        .filter(([s]) => /(^|\/)src\/worker\.mbt$/.test(s));
      expect(workerMapIndices.length).toBe(1);
      const workerSourceContent = sourceMap.sourcesContent[workerMapIndices[0][1]];
      expect(workerSourceContent).toContain("pub async fn fetch(");
      expect(workerSourceContent).toContain("Hello from Moonflare + cf + Vite!");
      expect(workerSourceContent).not.toContain("import * as __mf_cf_workers");

      const workerCfgPath = path.join(
        outputRoot,
        "workers",
        "default",
        "worker.config.json",
      );
      const workerCfg = JSON.parse(fs.readFileSync(workerCfgPath, "utf8"));
      expect(workerCfg.manifest?.mainModule).toBe("index.js");
      expect(["partial", "full"]).toContain(workerCfg.manifest?.type);
      if (workerCfg.manifest?.type === "full") {
        expect(workerCfg.manifest?.modules?.["index.js.map"]?.type).toBe(
          "sourcemap",
        );
      }

      const manifestModules = {
        "index.js": { type: "esm", contents: jsText },
      };

      const mf = new Miniflare({
        workers: [
          {
            config: {
              name: "cf-starter-js",
              compatibilityDate: "2026-03-01",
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
        expect(await r1.text()).toBe("Hello from Moonflare + cf + Vite!");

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

  it(
    "validates examples/cf-vite-starter with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"]);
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

  it(
    "builds examples/cf-do-rpc via `cf build` for js and runs DO RPC + storage + in-memory state in workerd",
    async () => {
      runCf(["build"], DO_RPC_DIR);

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

      const workerName = "cf-do-rpc-js";
      const mf = new Miniflare({
        workers: [
          {
            config: {
              name: workerName,
              compatibilityDate: "2026-03-01",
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

  it(
    "validates examples/cf-do-rpc with `cf deploy --dry-run`",
    () => {
      const output = runCf(["deploy", "--dry-run"], DO_RPC_DIR);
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

  it(
    "builds examples/cf-do-sqlite via `cf build` for js and executes SQLite queries in workerd",
    async () => {
      runCf(["build"], DO_SQLITE_DIR);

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

      const workerName = "cf-do-sqlite-js";
      const mf = new Miniflare({
        workers: [
          {
            config: {
              name: workerName,
              compatibilityDate: "2026-03-01",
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
              body: "Works natively on JS",
            }),
          },
        );
        expect(c1.status).toBe(201);
        expect(await c1.json()).toEqual({
          id: 1,
          title: "Ship SQLite DO",
          body: "Works natively on JS",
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
          body: "Works natively on JS",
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

  it("fails loudly if cloudflare.config.ts declares a DO export missing its DurableObject trait impl", async () => {
    await expect(
      validateCloudflareConfigExports({
        pkgDir: DO_SQLITE_DIR,
        allDoNames: [],
      }),
    ).rejects.toThrow(/declares Durable Object export "Notes"/);
    await expect(
      validateCloudflareConfigExports({
        pkgDir: DO_SQLITE_DIR,
        allDoNames: ["Notes"],
      }),
    ).resolves.toBeUndefined();
  });
});

describe("SqlStorage::exec_raw (Miniflare 5 / workerd SQLite DO)", () => {
  it(
    "executes duplicate-column JOIN, SqlValue types, lossless BLOB round-trip, empty rows, and errors via exec_raw in real workerd on js",
    async () => {
      const target = "js";
      const workDir = fs.mkdtempSync(
        path.join(os.tmpdir(), "moonflare-sql-exec-raw-js-"),
      );
        try {
          fs.symlinkSync(
            path.join(ROOT, "node_modules"),
            path.join(workDir, "node_modules"),
            "dir",
          );
          const appDir = path.join(workDir, "app");
          fs.mkdirSync(appDir, { recursive: true });
          fs.writeFileSync(
            path.join(workDir, "moon.work"),
            [
              "members = [",
              `  ${JSON.stringify(path.join(ROOT, "packages", "cf_sys"))},`,
              `  ${JSON.stringify(path.join(ROOT, "packages", "moonflare"))},`,
              '  "./app",',
              "]",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "moon.mod"),
            [
              'name = "sql_exec_raw_worker"',
              'version = "0.1.0"',
              "import {",
              '  "jmorrell/moonflare@0.1.0",',
              "}",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "moon.pkg"),
            [
              "import {",
              '  "jmorrell/moonflare/http",',
              '  "jmorrell/moonflare/workers",',
              '  "moonbitlang/core/json",',
              "}",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "cloudflare.config.ts"),
            [
              'import { bindings, defineConfig, exports } from "cf/config";',
              "export default defineConfig({",
              "  worker: {",
              `    name: "sql-exec-raw-${target}",`,
              '    compatibilityDate: "2026-03-01",',
              "    env: {",
              '      RAW_SQL: bindings.durableObject({ exportName: "RawSqlDo" }),',
              "    },",
              "    exports: {",
              '      RawSqlDo: exports.durableObject({ storage: "sqlite" }),',
              "    },",
              "  },",
              "});",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "worker.mbt"),
            [
              "///|",
              "pub struct RawSqlDo {",
              "  ctx : @workers.DurableObjectContext",
              "}",
              "",
              "///|",
              "pub impl @workers.DurableObject for RawSqlDo",
              "",
              "///|",
              "pub fn RawSqlDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> RawSqlDo raise Error {",
              "  let create_studios =",
              "    #| CREATE TABLE IF NOT EXISTS studios (",
              "    #|   id INTEGER PRIMARY KEY,",
              "    #|   name TEXT NOT NULL",
              "    #| )",
              "  let _ = ctx.storage.sql.exec_raw(create_studios)",
              "  let create_people =",
              "    #| CREATE TABLE IF NOT EXISTS people (",
              "    #|   id INTEGER PRIMARY KEY,",
              "    #|   name TEXT NOT NULL,",
              "    #|   studio_id INTEGER NOT NULL,",
              "    #|   note TEXT,",
              "    #|   score REAL",
              "    #| )",
              "  let _ = ctx.storage.sql.exec_raw(create_people)",
              "  let create_blobs =",
              "    #| CREATE TABLE IF NOT EXISTS blobs (",
              "    #|   id INTEGER PRIMARY KEY,",
              "    #|   data BLOB",
              "    #| )",
              "  let _ = ctx.storage.sql.exec_raw(create_blobs)",
              "  { ctx, }",
              "}",
              "",
              "///|",
              "fn raw_rows_to_json(rows : Array[Array[Json]]) -> Json {",
              "  let out : Array[Json] = []",
              "  for row in rows {",
              "    out.push(Json::array(row))",
              "  }",
              "  Json::array(out)",
              "}",
              "",
              "///|",
              "fn strings_to_json(items : Array[String]) -> Json {",
              "  let out : Array[Json] = []",
              "  for s in items {",
              "    out.push(Json::string(s))",
              "  }",
              "  Json::array(out)",
              "}",
              "",
              "///|",
              "pub fn RawSqlDo::seed_and_join(self : RawSqlDo) -> Json raise Error {",
              '  let ins1 = self.ctx.storage.sql.exec_raw("INSERT INTO studios (id, name) VALUES (?, ?)", params=[@workers.SqlValue::Int(1L), @workers.SqlValue::Text("Waltz House")])',
              '  let ins2 = self.ctx.storage.sql.exec_raw("INSERT INTO people (id, name, studio_id, note, score) VALUES (?, ?, ?, ?, ?)", params=[@workers.SqlValue::Int(1L), @workers.SqlValue::Text("Ann"), @workers.SqlValue::Int(1L), @workers.SqlValue::Null, @workers.SqlValue::Real(9.75)])',
              "  let join_sql =",
              "    #| SELECT people.name, studios.name",
              "    #| FROM people",
              "    #| JOIN studios ON studios.id = people.studio_id",
              "  let res = self.ctx.storage.sql.exec_raw(join_sql)",
              '  let exact_match = res.rows == [[@workers.SqlValue::Text("Ann"), @workers.SqlValue::Text("Waltz House")]]',
              "  let first_json : Json = match res.one() {",
              "    Some(row) => Json::array(row.map(fn(v) { v.to_json() }))",
              "    None => Json::null()",
              "  }",
              "  {",
              '    "insert_rows_written": Json::number((ins1.rows_written + ins2.rows_written).to_double()),',
              '    "insert_rows_len": ins1.rows.length() + ins2.rows.length(),',
              '    "column_names": strings_to_json(res.column_names),',
              '    "exact_match": exact_match,',
              '    "rows_json": raw_rows_to_json(res.rows_json()),',
              '    "one": first_json,',
              '    "rows_read": Json::number(res.rows_read.to_double()),',
              '    "rows_written": Json::number(res.rows_written.to_double()),',
              "  }",
              "}",
              "",
              "///|",
              "pub fn RawSqlDo::param_and_empty(self : RawSqlDo, target_name : String) -> Json raise Error {",
              "  let sql =",
              "    #| SELECT people.id, people.name, studios.name, people.note, people.score",
              "    #| FROM people",
              "    #| JOIN studios ON studios.id = people.studio_id",
              "    #| WHERE people.name = ?",
              "  let res = self.ctx.storage.sql.exec_raw(sql, params=[@workers.SqlValue::from_json(Json::string(target_name))])",
              "  let helpers_ok = match res.one() {",
              "    Some(row) =>",
              '      row[0].as_int() == Some(1L) && row[1].as_text() == Some("Ann") && row[2].as_text() == Some("Waltz House") && row[3].is_null() && row[4].as_real() == Some(9.75) && row[0].as_real() == None',
              "    None => true",
              "  }",
              "  let first_json : Json = match res.one() {",
              "    Some(row) => Json::array(row.map(fn(v) { v.to_json() }))",
              "    None => Json::null()",
              "  }",
              "  {",
              '    "column_names": strings_to_json(res.column_names),',
              '    "rows_json": raw_rows_to_json(res.rows_json()),',
              '    "one": first_json,',
              '    "helpers_ok": helpers_ok,',
              '    "rows_read": Json::number(res.rows_read.to_double()),',
              '    "rows_written": Json::number(res.rows_written.to_double()),',
              "  }",
              "}",
              "",
              "///|",
              "pub fn RawSqlDo::blob_roundtrip(self : RawSqlDo) -> Json raise Error {",
              '  let payload1 : Bytes = b"\\xde\\xbe\\xef\\xff"',
              '  let payload2 : Bytes = b"\\x00\\x01\\x7f\\x80\\xfe\\xff"',
              '  let payload3 : Bytes = b""',
              '  let _ = self.ctx.storage.sql.exec_raw("INSERT INTO blobs (id, data) VALUES (?, ?)", params=[@workers.SqlValue::Int(1L), @workers.SqlValue::Blob(payload1)])',
              '  let _ = self.ctx.storage.sql.exec_raw("INSERT INTO blobs (id, data) VALUES (?, ?)", params=[@workers.SqlValue::Int(2L), @workers.SqlValue::Blob(payload2)])',
              '  let _ = self.ctx.storage.sql.exec_raw("INSERT INTO blobs (id, data) VALUES (?, ?)", params=[@workers.SqlValue::Int(3L), @workers.SqlValue::Blob(payload3)])',
              '  let _ = self.ctx.storage.sql.exec_raw("INSERT INTO blobs (id, data) VALUES (?, ?)", params=[@workers.SqlValue::Int(4L), @workers.SqlValue::Null])',
              '  let res = self.ctx.storage.sql.exec_raw("SELECT id, data FROM blobs ORDER BY id")',
              "  let exact_match =",
              "    res.rows.length() == 4 &&",
              "    res.rows[0] == [@workers.SqlValue::Int(1L), @workers.SqlValue::Blob(payload1)] &&",
              "    res.rows[1] == [@workers.SqlValue::Int(2L), @workers.SqlValue::Blob(payload2)] &&",
              "    res.rows[2] == [@workers.SqlValue::Int(3L), @workers.SqlValue::Blob(payload3)] &&",
              "    res.rows[3] == [@workers.SqlValue::Int(4L), @workers.SqlValue::Null] &&",
              "    res.rows[0][1].as_blob() == Some(payload1) &&",
              "    res.rows[1][1].as_blob() == Some(payload2) &&",
              "    res.rows[2][1].as_blob() == Some(payload3) &&",
              "    res.rows[3][1].is_null()",
              "  {",
              '    "exact_match": exact_match,',
              '    "rows_json": raw_rows_to_json(res.rows_json()),',
              "  }",
              "}",
              "",
              "///|",
              "pub fn RawSqlDo::bad_sql(self : RawSqlDo) -> String {",
              '  let _ = self.ctx.storage.sql.exec_raw("SELECT * FROM missing_table") catch {',
              "    err => return err.message()",
              "  }",
              '  "unexpected-ok"',
              "}",
              "",
              "///|",
              "pub async fn fetch(",
              "  req : @http.Request,",
              "  env : AppEnv,",
              "  _ctx : @workers.ExecutionContext,",
              ") -> @http.Response raise Error {",
              '  let stub = env.raw_sql().get_by_name("room-1")',
              "  match req.url.pathname {",
              '    "/seed-and-join" => @http.Response::json(stub.seed_and_join())',
              '    "/param" => @http.Response::json(stub.param_and_empty(req.query("name").unwrap_or("")))',
              '    "/blob-roundtrip" => @http.Response::json(stub.blob_roundtrip())',
              '    "/bad-sql" => @http.Response::text(stub.bad_sql())',
              "    _ => @http.Response::not_found()",
              "  }",
              "}",
              "",
            ].join("\n"),
          );

          const workerMbt = path.join(appDir, "worker.mbt");
          const plugin = moonflare({ release: false });
          const pluginCtx = { addWatchFile() {} };
          const entrySource = await plugin.load.call(pluginCtx, workerMbt);
          expect(entrySource).toBeTruthy();

          const manifestModules = {};
          const bundled = await esbuild({
            stdin: {
              contents: entrySource,
              resolveDir: appDir,
              sourcefile: "worker-entry.mjs",
            },
            bundle: true,
            format: "esm",
            target: "es2022",
            platform: "neutral",
            write: false,
            external: ["cloudflare:workers"],
          });
          manifestModules["index.js"] = {
            type: "esm",
            contents: bundled.outputFiles[0].text,
          };

          const workerName = `sql-exec-raw-${target}`;
          const mf = new Miniflare({
            workers: [
              {
                config: {
                  name: workerName,
                  compatibilityDate: "2026-03-01",
                  env: {
                    RAW_SQL: {
                      type: "durable-object",
                      worker: workerName,
                      exportName: "RawSqlDo",
                    },
                  },
                  exports: {
                    RawSqlDo: {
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
            // 1. Seed tables and execute duplicate-column JOIN via exec_raw
            const joinResp = await mf.dispatchFetch(
              "https://example.com/seed-and-join",
            );
            expect(joinResp.status).toBe(200);
            const joinData = await joinResp.json();
            expect(joinData.insert_rows_written).toBeGreaterThanOrEqual(2);
            expect(joinData.insert_rows_len).toBe(0);
            expect(joinData.column_names).toEqual(["name", "name"]);
            expect(joinData.exact_match).toBe(true);
            expect(joinData.rows_json).toEqual([["Ann", "Waltz House"]]);
            expect(joinData.one).toEqual(["Ann", "Waltz House"]);
            expect(joinData.rows_read).toBeGreaterThan(0);
            expect(joinData.rows_written).toBe(0);

            // 2. Parameterized query with Int, Text, Null, Real + SqlValue helpers
            const paramHit = await mf.dispatchFetch(
              "https://example.com/param?name=Ann",
            );
            expect(paramHit.status).toBe(200);
            const paramHitData = await paramHit.json();
            expect(paramHitData.column_names).toEqual([
              "id",
              "name",
              "name",
              "note",
              "score",
            ]);
            expect(paramHitData.helpers_ok).toBe(true);
            expect(paramHitData.rows_json).toEqual([
              [1, "Ann", "Waltz House", null, 9.75],
            ]);
            expect(paramHitData.one).toEqual([
              1,
              "Ann",
              "Waltz House",
              null,
              9.75,
            ]);
            expect(paramHitData.rows_read).toBeGreaterThan(0);
            expect(paramHitData.rows_written).toBe(0);

            // 3. Empty result set preserves column_names and returns one() == None
            const paramMiss = await mf.dispatchFetch(
              "https://example.com/param?name=Nobody",
            );
            expect(paramMiss.status).toBe(200);
            const paramMissData = await paramMiss.json();
            expect(paramMissData.column_names).toEqual([
              "id",
              "name",
              "name",
              "note",
              "score",
            ]);
            expect(paramMissData.rows_json).toEqual([]);
            expect(paramMissData.one).toBeNull();
            expect(paramMissData.rows_written).toBe(0);

            // 4. Lossless SQLite BLOB round-trip (0x00..0xFF + empty + NULL)
            const blobResp = await mf.dispatchFetch(
              "https://example.com/blob-roundtrip",
            );
            expect(blobResp.status).toBe(200);
            const blobData = await blobResp.json();
            expect(blobData.exact_match).toBe(true);
            expect(blobData.rows_json).toEqual([
              [1, [0xde, 0xbe, 0xef, 0xff]],
              [2, [0x00, 0x01, 0x7f, 0x80, 0xfe, 0xff]],
              [3, []],
              [4, null],
            ]);

            // 5. SQLite error propagates cleanly as @workers.CfError
            const badResp = await mf.dispatchFetch(
              "https://example.com/bad-sql",
            );
            expect(badResp.status).toBe(200);
            expect(await badResp.text()).toMatch(/no such table: missing_table/i);
          } finally {
            await mf.dispose();
          }
        } finally {
          fs.rmSync(workDir, { recursive: true, force: true });
        }
      },
      60_000,
    );
});

describe("DurableObjectStorage & JSON/Structured bridge Miniflare 5 E2E (JS)", () => {
  it(
    "round-trips null parity, bytes, StructuredValue, strict JSON, and list pagination inside real workerd (js)",
    async () => {
      const target = "js";
      const workDir = fs.mkdtempSync(
        path.join(os.tmpdir(), "mf-do-codecs-js-"),
      );
        try {
          fs.symlinkSync(
            path.join(ROOT, "node_modules"),
            path.join(workDir, "node_modules"),
            "dir",
          );
          const appDir = path.join(workDir, "app");
          fs.mkdirSync(appDir, { recursive: true });
          fs.writeFileSync(
            path.join(workDir, "moon.work"),
            [
              "members = [",
              `  ${JSON.stringify(path.join(ROOT, "packages", "cf_sys"))},`,
              `  ${JSON.stringify(path.join(ROOT, "packages", "moonflare"))},`,
              '  "./app",',
              "]",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "moon.mod"),
            [
              'name = "do_codecs_e2e_worker"',
              'version = "0.1.0"',
              "import {",
              '  "jmorrell/moonflare@0.1.0",',
              "}",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "moon.pkg"),
            [
              "import {",
              '  "jmorrell/moonflare/http",',
              '  "jmorrell/moonflare/workers",',
              '  "moonbitlang/core/json",',
              "}",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "cloudflare.config.ts"),
            [
              'import { bindings, defineConfig, exports } from "cf/config";',
              "export default defineConfig({",
              "  worker: {",
              `    name: "do-codecs-${target}",`,
              '    compatibilityDate: "2026-03-01",',
              "    env: {",
              '      BRIDGE_DO: bindings.durableObject({ exportName: "BridgeDo" }),',
              "    },",
              "    exports: {",
              '      BridgeDo: exports.durableObject({ storage: "sqlite" }),',
              "    },",
              "  },",
              "});",
              "",
            ].join("\n"),
          );
          fs.writeFileSync(
            path.join(appDir, "worker.mbt"),
            [
              "///|",
              "pub struct BridgeDo {",
              "  ctx : @workers.DurableObjectContext",
              "}",
              "",
              "///|",
              "pub impl @workers.DurableObject for BridgeDo",
              "",
              "///|",
              "pub fn BridgeDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> BridgeDo raise Error {",
              '  let _ = ctx.storage.sql.exec("CREATE TABLE IF NOT EXISTS b (id INTEGER PRIMARY KEY, raw BLOB)")',
              "  { ctx, }",
              "}",
              "",
              "///|",
              "fn make_all_256_bytes() -> Bytes {",
              "  let arr = FixedArray::make(256, b'\\x00')",
              "  for i = 0; i < 256; i = i + 1 {",
              "    arr[i] = i.to_byte()",
              "  }",
              "  Bytes::from_array(arr[:])",
              "}",
              "",
              "///|",
              "pub async fn BridgeDo::test_null_and_delete(self : BridgeDo) -> Json raise Error {",
              "  let s = self.ctx.storage",
              "  let kv = s.kv",
              '  let missing_async = s.get("absent") == None',
              '  let missing_kv = kv.get("absent") == None',
              '  s.put("k_null", Json::null())',
              '  let async_null = s.get("k_null") == Some(Json::null())',
              '  let kv_null = kv.get("k_null") == Some(Json::null())',
              '  let del_present = s.delete("k_null")',
              '  let del_missing = s.delete("k_null")',
              '  let after_del = s.get("k_null") == None',
              "  {",
              '    "missing_async": missing_async,',
              '    "missing_kv": missing_kv,',
              '    "async_null": async_null,',
              '    "kv_null": kv_null,',
              '    "del_present": del_present,',
              '    "del_missing": del_missing,',
              '    "after_del": after_del,',
              "  }",
              "}",
              "",
              "///|",
              "pub async fn BridgeDo::test_bytes(self : BridgeDo) -> Json raise Error {",
              "  let s = self.ctx.storage",
              "  let kv = s.kv",
              "  let all256 = make_all_256_bytes()",
              '  s.put_bytes("bin:async", all256)',
              '  kv.put_bytes("bin:sync", all256)',
              '  s.put_bytes("bin:empty", b"")',
              '  kv.put_bytes("bin:kv_empty", b"")',
              '  let async_ok = s.get_bytes("bin:async") == Some(all256)',
              '  let sync_ok = kv.get_bytes("bin:sync") == Some(all256)',
              '  let cross_ok = kv.get_bytes("bin:async") == Some(all256) && s.get_bytes("bin:sync") == Some(all256)',
              '  let empty_ok = s.get_bytes("bin:empty") == Some(b"") && kv.get_bytes("bin:kv_empty") == Some(b"")',
              '  let missing_ok = s.get_bytes("bin:missing") == None && kv.get_bytes("bin:missing") == None',
              '  let json_on_bin_err : String = match (Some(s.get("bin:async")) catch { _ => None }) {',
              '    Some(_) => "unexpected-ok"',
              '    None => "err"',
              "  }",
              '  let mut json_on_bin_msg = ""',
              '  let _ = Some(s.get("bin:async")) catch { e => { json_on_bin_msg = e.message(); None } }',
              '  let mut kv_json_on_bin_msg = ""',
              '  let _ = Some(kv.get("bin:sync")) catch { e => { kv_json_on_bin_msg = e.message(); None } }',
              '  s.put("plain:str", Json::string("hello"))',
              '  s.put("plain:null", Json::null())',
              '  let mut bytes_on_str_msg = ""',
              '  let _ = Some(s.get_bytes("plain:str")) catch { e => { bytes_on_str_msg = e.message(); None } }',
              '  let mut kv_bytes_on_null_msg = ""',
              '  let _ = Some(kv.get_bytes("plain:null")) catch { e => { kv_bytes_on_null_msg = e.message(); None } }',
              "  {",
              '    "async_ok": async_ok,',
              '    "sync_ok": sync_ok,',
              '    "cross_ok": cross_ok,',
              '    "empty_ok": empty_ok,',
              '    "missing_ok": missing_ok,',
              '    "json_on_bin_err": json_on_bin_err,',
              '    "json_on_bin_msg": json_on_bin_msg,',
              '    "kv_json_on_bin_msg": kv_json_on_bin_msg,',
              '    "bytes_on_str_msg": bytes_on_str_msg,',
              '    "kv_bytes_on_null_msg": kv_bytes_on_null_msg,',
              "  }",
              "}",
              "",
              "///|",
              "pub async fn BridgeDo::test_structured_and_json_bridge(self : BridgeDo) -> Json raise Error {",
              "  let s = self.ctx.storage",
              "  let kv = s.kv",
              "  let all256 = make_all_256_bytes()",
              "  let huge_pos = 1234567890123456789012345678901234567890N",
              "  let huge_neg = -999999999999999999999999999999999999N",
              "  let payload = @workers.StructuredValue::Object({",
              '    "null": @workers.StructuredValue::Null,',
              '    "bool": @workers.StructuredValue::Bool(true),',
              '    "big": @workers.StructuredValue::BigInt(9007199254740993N),',
              '    "max": @workers.StructuredValue::BigInt(9223372036854775807N),',
              '    "min": @workers.StructuredValue::BigInt(-9223372036854775808N),',
              '    "huge_pos": @workers.StructuredValue::BigInt(huge_pos),',
              '    "huge_neg": @workers.StructuredValue::BigInt(huge_neg),',
              '    "num": @workers.StructuredValue::Number(3.14),',
              '    "inf": @workers.StructuredValue::Number(1.0 / 0.0),',
              '    "ninf": @workers.StructuredValue::Number(-1.0 / 0.0),',
              '    "str": @workers.StructuredValue::String("structured"),',
              '    "bytes": @workers.StructuredValue::Bytes(all256),',
              '    "date": @workers.StructuredValue::Date(1735689600123L),',
              '    "pre1970": @workers.StructuredValue::Date(-86400000L),',
              '    "arr": @workers.StructuredValue::Array([@workers.StructuredValue::Number(1.0), @workers.StructuredValue::String("two")]),',
              '    "map": @workers.StructuredValue::Map([',
              '      (@workers.StructuredValue::BigInt(9007199254740993N), @workers.StructuredValue::String("big-key")),',
              '      (@workers.StructuredValue::BigInt(huge_pos), @workers.StructuredValue::BigInt(huge_neg)),',
              '      (@workers.StructuredValue::Date(0L), @workers.StructuredValue::Bytes(b"\\xde\\xad")),',
              "    ]),",
              '    "set": @workers.StructuredValue::Set([',
              '      @workers.StructuredValue::String("alpha"),',
              '      @workers.StructuredValue::BigInt(42N),',
              '      @workers.StructuredValue::BigInt(huge_neg),',
              "    ]),",
              '    "literal_mf": @workers.StructuredValue::Object({',
              '      "$mf": @workers.StructuredValue::String("bigint"),',
              '      "v": @workers.StructuredValue::String("literal"),',
              "    }),",
              "  })",
              '  s.put_structured("sv:async", payload)',
              '  kv.put_structured("sv:sync", payload)',
              '  let async_match = s.get_structured("sv:async") == Some(payload)',
              '  let sync_match = kv.get_structured("sv:sync") == Some(payload)',
              '  s.put_structured("sv:nan", @workers.StructuredValue::Number(0.0 / 0.0))',
              "  let nan_structured_ok = match s.get_structured(\"sv:nan\") {",
              "    Some(@workers.StructuredValue::Number(d)) => d.is_nan()",
              "    _ => false",
              "  }",
              '  s.put_structured("sv:date", @workers.StructuredValue::Date(1735689600123L))',
              '  s.put_structured("sv:inf", @workers.StructuredValue::Number(1.0 / 0.0))',
              '  s.put_structured("sv:ninf", @workers.StructuredValue::Number(-1.0 / 0.0))',
              '  s.put_structured("sv:big", @workers.StructuredValue::BigInt(9007199254740993N))',
              '  s.put_structured("sv:map", @workers.StructuredValue::Map([(@workers.StructuredValue::String("a"), @workers.StructuredValue::Number(1.0))]))',
              '  s.put_structured("sv:set", @workers.StructuredValue::Set([@workers.StructuredValue::String("a")]))',
              '  let date_as_json = s.get("sv:date").unwrap_or(Json::null())',
              '  let nan_as_json = s.get("sv:nan") == Some(Json::null())',
              '  let inf_as_json = s.get("sv:inf") == Some(Json::null())',
              '  let ninf_as_json = s.get("sv:ninf") == Some(Json::null())',
              '  let mut big_json_err = ""',
              '  let _ = Some(s.get("sv:big")) catch { e => { big_json_err = e.message(); None } }',
              '  let mut map_json_err = ""',
              '  let _ = Some(s.get("sv:map")) catch { e => { map_json_err = e.message(); None } }',
              '  let mut set_json_err = ""',
              '  let _ = Some(s.get("sv:set")) catch { e => { set_json_err = e.message(); None } }',
              '  let _ = s.sql.exec_raw("INSERT OR REPLACE INTO b (id, raw) VALUES (?, ?)", params=[@workers.SqlValue::Int(1L), @workers.SqlValue::Blob(b"\\x01\\x02\\x03")])',
              '  let mut sql_blob_err = ""',
              '  let _ = Some(s.sql.exec("SELECT raw FROM b WHERE id = 1")) catch { e => { sql_blob_err = e.message(); None } }',
              '  let sql_ok = s.sql.exec("SELECT id FROM b WHERE id = 1")',
              "  {",
              '    "async_match": async_match,',
              '    "sync_match": sync_match,',
              '    "nan_structured_ok": nan_structured_ok,',
              '    "date_as_json": date_as_json,',
              '    "nan_as_json": nan_as_json,',
              '    "inf_as_json": inf_as_json,',
              '    "ninf_as_json": ninf_as_json,',
              '    "big_json_err": big_json_err,',
              '    "map_json_err": map_json_err,',
              '    "set_json_err": set_json_err,',
              '    "sql_blob_err": sql_blob_err,',
              '    "sql_rows_read": Json::number(sql_ok.rows_read.to_double()),',
              "  }",
              "}",
              "",
              "///|",
              "fn keys_json(entries : Array[(String, Json)]) -> Json {",
              "  Json::array(entries.map(fn(e) { Json::string(e.0) }))",
              "}",
              "",
              "///|",
              "pub async fn BridgeDo::test_list_pagination(self : BridgeDo) -> Json raise Error {",
              "  let s = self.ctx.storage",
              "  let kv = s.kv",
              '  s.put("page:1", Json::number(1.0))',
              '  s.put("page:2", Json::number(2.0))',
              '  s.put("page:3", Json::number(3.0))',
              '  s.put("page:4", Json::number(4.0))',
              '  s.put("page:5", Json::number(5.0))',
              '  let async_range = s.list(prefix="page:", start="page:2", end="page:5", allow_concurrency=true, no_cache=true)',
              '  let async_after_rev = s.list(prefix="page:", start_after="page:1", end="page:5", reverse=true, limit=2)',
              '  let kv_range = kv.list(prefix="page:", start="page:2", end="page:4")',
              '  let kv_after_rev = kv.list(prefix="page:", start_after="page:1", end="page:5", reverse=true, limit=3)',
              "  {",
              '    "async_range": keys_json(async_range),',
              '    "async_after_rev": keys_json(async_after_rev),',
              '    "kv_range": keys_json(kv_range),',
              '    "kv_after_rev": keys_json(kv_after_rev),',
              "  }",
              "}",
              "",
              "///|",
              "pub async fn fetch(",
              "  req : @http.Request,",
              "  env : AppEnv,",
              "  _ctx : @workers.ExecutionContext,",
              ") -> @http.Response raise Error {",
              '  let stub = env.bridge_do().get_by_name("bridge-1")',
              "  match req.url.pathname {",
              '    "/null-delete" => @http.Response::json(stub.test_null_and_delete())',
              '    "/bytes" => @http.Response::json(stub.test_bytes())',
              '    "/structured" => @http.Response::json(stub.test_structured_and_json_bridge())',
              '    "/list" => @http.Response::json(stub.test_list_pagination())',
              "    _ => @http.Response::not_found()",
              "  }",
              "}",
              "",
            ].join("\n"),
          );

          const workerMbt = path.join(appDir, "worker.mbt");
          const plugin = moonflare({ release: false });
          const pluginCtx = { addWatchFile() {} };
          const entrySource = await plugin.load.call(pluginCtx, workerMbt);
          expect(entrySource).toBeTruthy();

          const manifestModules = {};
          const bundled = await esbuild({
            stdin: {
              contents: entrySource,
              resolveDir: appDir,
              sourcefile: "worker-entry.mjs",
            },
            bundle: true,
            format: "esm",
            target: "es2022",
            platform: "neutral",
            write: false,
            external: ["cloudflare:workers"],
          });
          manifestModules["index.js"] = {
            type: "esm",
            contents: bundled.outputFiles[0].text,
          };

          const workerName = `do-codecs-${target}`;
          const mf = new Miniflare({
            workers: [
              {
                config: {
                  name: workerName,
                  compatibilityDate: "2026-03-01",
                  env: {
                    BRIDGE_DO: {
                      type: "durable-object",
                      worker: workerName,
                      exportName: "BridgeDo",
                    },
                  },
                  exports: {
                    BridgeDo: {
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
            const nullResp = await mf.dispatchFetch(
              "https://example.com/null-delete",
            );
            expect(nullResp.status).toBe(200);
            expect(await nullResp.json()).toEqual({
              missing_async: true,
              missing_kv: true,
              async_null: true,
              kv_null: true,
              del_present: true,
              del_missing: false,
              after_del: true,
            });

            const bytesResp = await mf.dispatchFetch(
              "https://example.com/bytes",
            );
            expect(bytesResp.status).toBe(200);
            const bytesData = await bytesResp.json();
            expect(bytesData.async_ok).toBe(true);
            expect(bytesData.sync_ok).toBe(true);
            expect(bytesData.cross_ok).toBe(true);
            expect(bytesData.empty_ok).toBe(true);
            expect(bytesData.missing_ok).toBe(true);
            expect(bytesData.json_on_bin_err).toBe("err");
            expect(bytesData.json_on_bin_msg).toMatch(/get_bytes/);
            expect(bytesData.kv_json_on_bin_msg).toMatch(/get_bytes/);
            expect(bytesData.bytes_on_str_msg).toMatch(/expected binary/);
            expect(bytesData.kv_bytes_on_null_msg).toMatch(/expected binary/);

            const structResp = await mf.dispatchFetch(
              "https://example.com/structured",
            );
            expect(structResp.status).toBe(200);
            const structData = await structResp.json();
            expect(structData.async_match).toBe(true);
            expect(structData.sync_match).toBe(true);
            expect(structData.nan_structured_ok).toBe(true);
            expect(structData.date_as_json).toBe("2025-01-01T00:00:00.123Z");
            expect(structData.nan_as_json).toBe(true);
            expect(structData.inf_as_json).toBe(true);
            expect(structData.ninf_as_json).toBe(true);
            expect(structData.big_json_err).toMatch(/get_structured/);
            expect(structData.map_json_err).toMatch(/get_structured/);
            expect(structData.set_json_err).toMatch(/get_structured/);
            expect(structData.sql_blob_err).toMatch(/exec_raw/);
            expect(structData.sql_rows_read).toBeGreaterThan(0);

            const listResp = await mf.dispatchFetch("https://example.com/list");
            expect(listResp.status).toBe(200);
            expect(await listResp.json()).toEqual({
              async_range: ["page:2", "page:3", "page:4"],
              async_after_rev: ["page:4", "page:3"],
              kv_range: ["page:2", "page:3"],
              kv_after_rev: ["page:4", "page:3", "page:2"],
            });
          } finally {
            await mf.dispose();
          }
        } finally {
          fs.rmSync(workDir, { recursive: true, force: true });
        }
      },
      60_000,
    );
});

describe("moonflare sourcemap defaults and opt-out", () => {
  it("enables build.sourcemap on Worker environments by default and respects opt-outs", () => {
    const def = moonflare();
    const defCfg = def.config({}, { command: "build" });
    expect(defCfg.environments?.ssr?.build?.sourcemap).toBe(true);
    expect(def.configEnvironment("ssr", { build: { ssr: true } })?.build).toEqual({
      sourcemap: true,
    });
    expect(
      def.configEnvironment("aux_worker", { build: { ssr: true } })?.build,
    ).toEqual({ sourcemap: true });
    expect(
      def.configEnvironment("client", { build: { ssr: false } }),
    ).toBeUndefined();

    // Plugin-level opt-out: `sourcemap: false`
    const off = moonflare({ sourcemap: false });
    const offCfg = off.config({}, { command: "build" });
    expect(offCfg.environments?.ssr?.build?.sourcemap).toBeUndefined();
    expect(
      off.configEnvironment("ssr", { build: { ssr: true } })?.build,
    ).toBeUndefined();
    expect(
      off.configEnvironment("aux_worker", { build: { ssr: true } })?.build,
    ).toBeUndefined();

    // User top-level `build.sourcemap: false`
    const userTopOff = moonflare();
    const userTopOffCfg = userTopOff.config(
      { build: { sourcemap: false } },
      { command: "build" },
    );
    expect(userTopOffCfg.environments?.ssr?.build?.sourcemap).toBeUndefined();
    expect(
      userTopOff.configEnvironment("ssr", { build: { ssr: true } })?.build,
    ).toBeUndefined();
    expect(
      userTopOff.configEnvironment("aux_worker", { build: { ssr: true } })?.build,
    ).toBeUndefined();

    // User top-level `build.sourcemap: "hidden"`
    const userHidden = moonflare();
    const userHiddenCfg = userHidden.config(
      { build: { sourcemap: "hidden" } },
      { command: "build" },
    );
    expect(userHiddenCfg.environments?.ssr?.build?.sourcemap).toBeUndefined();
    expect(
      userHidden.configEnvironment("ssr", { build: { ssr: true } })?.build,
    ).toBeUndefined();

    // User per-environment `environments.ssr.build.sourcemap: false`
    const userEnvOff = moonflare();
    const userEnvOffCfg = userEnvOff.config(
      { environments: { ssr: { build: { sourcemap: false } } } },
      { command: "build" },
    );
    expect(userEnvOffCfg.environments?.ssr?.build?.sourcemap).toBeUndefined();
    expect(
      userEnvOff.configEnvironment("ssr", { build: { ssr: true } })?.build,
    ).toBeUndefined();
    expect(
      userEnvOff.configEnvironment("aux_worker", { build: { ssr: true } })?.build,
    ).toEqual({ sourcemap: true });
  });

  it("passes --no-strip for release sourcemaps by default and omits it when sourcemap: false", () => {
    const pkgDir = path.join(ROOT, "benchmarks", "moonbit-worker");

    const withMap = compileMoonbitPackage({
      pkgDir,
      release: true,
      sourcemap: true,
    });
    const withMapJs = fs.readFileSync(withMap.artifact, "utf8");
    expect(withMapJs).toMatch(/\/\/# sourceMappingURL=moonbit-worker\.js\.map\s*$/);
    const mapPath = path.join(path.dirname(withMap.artifact), "moonbit-worker.js.map");
    expect(fs.existsSync(mapPath)).toBe(true);
    const parsed = JSON.parse(fs.readFileSync(mapPath, "utf8"));
    expect(parsed.version).toBe(3);
    expect(parsed.mappings.length).toBeGreaterThan(0);
    expect(parsed.sources.some((s) => s.endsWith("worker.mbt"))).toBe(true);

    const noMap = compileMoonbitPackage({
      pkgDir,
      release: true,
      sourcemap: false,
    });
    const noMapJs = fs.readFileSync(noMap.artifact, "utf8");
    expect(noMapJs).not.toMatch(/\/\/# sourceMappingURL=/);
  }, 60_000);
});
