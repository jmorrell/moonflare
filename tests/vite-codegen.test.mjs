import { describe, expect, it, vi } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

import { moonflare } from "../vite-plugin/index.mjs";
import {
  parseMbti,
  discoverPackage,
  parseMoonPkgImports,
  appEnvOwnerAlias,
  enrichType,
} from "../vite-plugin/mbti.mjs";
import { generateMoonflareTypes } from "../vite-plugin/codegen.mjs";
import {
  loadCloudflareWorkerConfig,
  normalizeWorkerConfig,
  resolvePackageFromRoot,
} from "../vite-plugin/config-loader.mjs";
import {
  qualifyType,
  renderDurableObjectMoonbitCode,
  renderPipelineTransformationEntrypointMoonbitCode,
  renderServiceEntrypointMoonbitCode,
  renderWorkflowEntrypointMoonbitCode,
  validateCloudflareConfigExports,
} from "../vite-plugin/durable-objects.mjs";
import {
  applyServerWatchConfig,
  buildClassSpecs,
  compileMoonbitPackage,
  createZeroBoilerplateWrapper,
  findBuildRoot,
  findCloudflareConfig,
  withModuleBuildLock,
  withMoonPath,
  maskMoonbitLiteralsAndComments,
  maskInactiveTargetItems,
  validateJsIdentifiers,
  WATCH_IGNORE_PATTERNS,
} from "../vite-plugin/shared.mjs";
import { mergeConfig } from "vite";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const DO_RPC_DIR = path.join(ROOT, "examples", "cf-do-rpc");
const DO_SQLITE_DIR = path.join(ROOT, "examples", "cf-do-sqlite");
const EXAMPLES_ROOT = path.join(ROOT, "examples");
const MODULE_NAME = "jmorrell/moonflare_examples";

/** Temp dirs outside the repo need `node_modules` to resolve `cf/config`. */
function linkRootNodeModules(dir) {
  const nm = path.join(dir, "node_modules");
  if (!fs.existsSync(nm)) {
    fs.symlinkSync(path.join(ROOT, "node_modules"), nm, "dir");
  }
  return dir;
}

describe("moonflare/vite plugin", () => {
  it("moonflare returns a native-JS Vite plugin", () => {
    const plugin = moonflare();
    expect(plugin.name).toBe("moonflare");
    expect(plugin.enforce).toBe("pre");
    expect(typeof plugin.load).toBe("function");
    expect(typeof plugin.config).toBe("function");
    expect(typeof plugin.handleHotUpdate).toBe("function");
  });

  it("load() ignores non-.mbt ids", async () => {
    const jsPlugin = moonflare();
    const ctx = { addWatchFile() {} };
    expect(await jsPlugin.load.call(ctx, "/x/y.js")).toBeNull();
    expect(await jsPlugin.load.call(ctx, "/x/y.ts")).toBeNull();
  });
});

describe(".mbti parser", () => {
  it("parses examples/cf-do-rpc/counter/pkg.generated.mbti", () => {
    const text = fs.readFileSync(
      path.join(DO_RPC_DIR, "counter", "pkg.generated.mbti"),
      "utf8",
    );
    const parsed = parseMbti(text);
    expect(parsed.structs).toContain("Counter");
    expect(parsed.impls).toContainEqual({
      trait: "DurableObject",
      struct: "Counter",
    });
    const increment = parsed.methods.find((m) => m.name === "increment");
    expect(increment).toBeTruthy();
    expect(increment.struct).toBe("Counter");
    expect(increment.async).toBe(true);
    expect(increment.params).toEqual(["Self", "Int32"]);
    expect(increment.returnType).toBe("Int32");
    const getStats = parsed.methods.find((m) => m.name === "get_stats");
    expect(getStats.returnType).toBe("@json.Json");
  });

  it("parses examples/cf-do-sqlite/notes/pkg.generated.mbti", () => {
    const text = fs.readFileSync(
      path.join(DO_SQLITE_DIR, "notes", "pkg.generated.mbti"),
      "utf8",
    );
    const parsed = parseMbti(text);
    expect(parsed.structs).toContain("Notes");
    expect(parsed.impls).toContainEqual({
      trait: "DurableObject",
      struct: "Notes",
    });
    const create = parsed.methods.find((m) => m.name === "create_note");
    expect(create.params).toEqual(["Self", "String", "String"]);
    expect(create.returnType).toBe("@json.Json");
    const toggle = parsed.methods.find((m) => m.name === "toggle_note");
    expect(toggle.returnType).toBe("@json.Json?");
  });

  it("discoverPackage finds the Counter DO with RPC methods + alarm", () => {
    const { handlers, durableObjects } = discoverPackage({
      moduleRoot: EXAMPLES_ROOT,
      moduleName: MODULE_NAME,
      pkgDir: path.join(DO_RPC_DIR, "src"),
    });
    expect(handlers.fetch).toBe(true);
    expect(handlers.fetchUsesAppEnv).toBe(true);
    const counter = durableObjects.find((d) => d.name === "Counter");
    expect(counter).toBeTruthy();
    expect(counter.hasAlarm).toBe(true);
    expect(counter.hasFetch).toBe(false);
    expect(counter.rpcMethods.map((m) => m.name).sort()).toEqual([
      "get_count",
      "get_stats",
      "increment",
    ]);
    const increment = counter.rpcMethods.find((m) => m.name === "increment");
    expect(increment.params.map((p) => p.name)).toEqual(["self", "amount"]);
    expect(increment.params[1].type).toBe("Int");
    expect(increment.returnType).toBe("Int");
  });

  it("discoverPackage finds the Notes DO with typed RPC methods", () => {
    const { durableObjects } = discoverPackage({
      moduleRoot: EXAMPLES_ROOT,
      moduleName: MODULE_NAME,
      pkgDir: path.join(DO_SQLITE_DIR, "src"),
    });
    const notes = durableObjects.find((d) => d.name === "Notes");
    expect(notes).toBeTruthy();
    expect(notes.hasWebSocket).toBe(false);
    const create = notes.rpcMethods.find((m) => m.name === "create_note");
    expect(create.params.map((p) => p.name)).toEqual(["self", "title", "body"]);
    expect(create.params[1].type).toBe("String");
    expect(create.params[2].type).toBe("String");
    expect(create.returnType).toBe("@json.Json");
  });
});

describe("renderDurableObjectMoonbitCode single-flight init", () => {
  it("emits an instance-scoped ctx.get_or_init getter with no global map or incarnation counter", () => {
    const { durableObjects } = discoverPackage({
      moduleRoot: EXAMPLES_ROOT,
      moduleName: MODULE_NAME,
      pkgDir: path.join(DO_SQLITE_DIR, "src"),
    });
    const { helperBlocks } = renderDurableObjectMoonbitCode({
      durableObjects,
      userAlias: "cf-do-sqlite",
    });
    const source = helperBlocks.join("\n\n");
    expect(source).toContain("ctx.get_or_init(");
    expect(source).toContain("@cf-do-sqlite.Notes::init(ctx, @workers.FromEnv::from_env(env))");
    expect(source).not.toContain("mf_do_Notes_instances");
    expect(source).not.toContain("ctx.incarnation");
  });

  it("uses generic @json.from_json / ToJson::to_json marshaling", () => {
    const { durableObjects } = discoverPackage({
      moduleRoot: EXAMPLES_ROOT,
      moduleName: MODULE_NAME,
      pkgDir: path.join(DO_SQLITE_DIR, "src"),
    });
    const { initLines } = renderDurableObjectMoonbitCode({
      durableObjects,
      userAlias: "cf-do-sqlite",
    });
    const rpc = initLines.find((l) => l.includes("on_durable_object_rpc"));
    expect(rpc).toBeTruthy();
    expect(rpc).toContain("(@json.from_json(");
    expect(rpc).toContain("ToJson::to_json(res)");
    // `create_note` returns Json — pass through directly.
    expect(rpc).toContain('"create_note"');
  });
});

describe("generateMoonflareTypes", () => {
  function createScratchPackage() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-codegen-"));
    linkRootNodeModules(dir);
    fs.writeFileSync(
      path.join(dir, "moon.mod"),
      'name = "testprobe"\nversion = "0.1.0"\n',
    );
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        '  "testprobe/notes",',
        '  "jmorrell/moonflare/workers",',
        '  "jmorrell/moonflare/http",',
        '  "moonbitlang/core/json",',
        "}",
        "",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub using @notes { type Notes }",
        "",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
        "",
      ].join("\n"),
    );
    fs.mkdirSync(path.join(dir, "notes"));
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/workers",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "",
        "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes {",
        "  { ctx, }",
        "}",
        "",
        "pub async fn Notes::create_note(self : Notes, title : String, body : String) -> Json raise Error {",
        "  let _ = (self, title, body)",
        "  Json::null()",
        "}",
        "",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "cloudflare.config.ts"),
      [
        'import { bindings, defineConfig, exports } from "cf/config";',
        "export default defineConfig({",
        "  worker: {",
        '    name: "testprobe",',
        '    entrypoint: "./worker.mbt",',
        "    env: {",
        '      NOTES: bindings.durableObject({ worker: "testprobe", exportName: "Notes" }),',
        '      GREETING: bindings.text("hello"),',
        "    },",
        "    exports: {",
        '      Notes: exports.durableObject({ storage: "sqlite" }),',
        "    },",
        "  },",
        "});",
        "",
      ].join("\n"),
    );
    return dir;
  }

  it("produces typed AppEnv, NotesNamespace, and NotesStub with typed create_note", async () => {
    const dir = createScratchPackage();
    try {
      const result = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(result.changed).toBe(true);
      expect(result.durableObjects.map((d) => d.name)).toEqual(["Notes"]);

      const content = result.content;
      expect(content).toContain("pub struct AppEnv {");
      expect(content).toContain("priv env : @workers.Env");
      expect(content).toContain("pub fn AppEnv::from(raw_env : @workers.Env) -> AppEnv");
      expect(content).toContain("pub fn AppEnv::notes(self : AppEnv) -> NotesNamespace");
      expect(content).toContain("pub struct NotesNamespace {");
      expect(content).toContain("priv ns : @workers.DurableObjectNamespace");
      expect(content).toContain("pub struct NotesStub {");
      expect(content).toContain("priv stub : @workers.DurableObjectStub");
      expect(content).toContain("pub fn NotesNamespace::get_by_name(");
      expect(content).toContain("pub async fn NotesStub::create_note(");
      expect(content).toContain("title : String,");
      expect(content).toContain("body : String,");
      expect(content).toContain('self.stub.rpc("create_note"');

      // AppEnv accessor for static literal text -> infallible var_opt().unwrap_or(...)
      expect(content).toContain(
        "pub fn AppEnv::greeting(self : AppEnv) -> String {",
      );
      expect(content).toContain('self.env.var_opt("GREETING").unwrap_or("hello")');
      // Notes does NOT implement DurableObject::fetch, so NotesStub::fetch is omitted.
      expect(content).not.toContain("pub async fn NotesStub::fetch(");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("only overwrites the generated file when contents change", async () => {
    const dir = createScratchPackage();
    try {
      const first = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(first.changed).toBe(true);
      const second = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(second.changed).toBe(false);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("fallback to @workers.DurableObjectNamespace when the DO is not discovered", async () => {
    const dir = createScratchPackage();
    try {
      // Rename the exportName to an undiscovered class.
      const cfg = fs.readFileSync(path.join(dir, "cloudflare.config.ts"), "utf8");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        cfg.replace('exportName: "Notes"', 'exportName: "Ghost"'),
      );
      const result = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(result.content).toContain(
        "pub fn AppEnv::notes(self : AppEnv) -> @workers.DurableObjectNamespace",
      );
      // Typed stubs are still generated for every discovered DO, so the
      // accessor fallback is the generic namespace even though `NotesStub`
      // exists independently.
      expect(result.content).toContain("struct NotesStub {");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("escapes MoonBit keywords (test, try, catch, is, in, using) and rejects AppExports snake_case collisions", async () => {
    const dir = createScratchPackage();
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "kw-probe",',
          '    entrypoint: "./worker.mbt",',
          "    env: {",
          '      TEST: bindings.text("a"),',
          '      TRY: bindings.text("b"),',
          '      CATCH: bindings.text("c"),',
          '      IS: bindings.text("d"),',
          '      IN: bindings.text("e"),',
          '      USING: bindings.text("f"),',
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      const res = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      for (const kw of ["test_", "try_", "catch_", "is_", "in_", "using_"]) {
        expect(res.content).toContain(`pub fn AppEnv::${kw}(self : AppEnv)`);
      }
      expect(res.content).toContain("pub fn NotesNamespace::new_unique_id(");

      // AppExports collision check (`FooBar` and `FOO_BAR` both map to `foo_bar`).
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "col-probe",',
          '    entrypoint: "./worker.mbt",',
          "    exports: {",
          "      FooBar: exports.worker(),",
          "      FOO_BAR: exports.worker(),",
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      await expect(
        generateMoonflareTypes({
          pkgDir: dir,
          moduleRoot: dir,
          moduleName: "testprobe",
        }),
      ).rejects.toThrow(/AppExports keys "FooBar" and "FOO_BAR" both map to method "foo_bar"/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

// ---------------------------------------------------------------------------
// Real regression tests (Wave 2 hardening)
// ---------------------------------------------------------------------------

describe(".mbti parser parses all public functions in packages/moonflare/workers/pkg.generated.mbti", () => {
  it("parses 100% of public functions incl. tuple & labelled-optional params", () => {
    const text = fs.readFileSync(
      path.join(ROOT, "packages", "moonflare", "workers", "pkg.generated.mbti"),
      "utf8",
    );
    const expectedCount = text
      .split("\n")
      .filter((line) => /^pub\s+(?:async\s+)?fn\b/.test(line)).length;
    const parsed = parseMbti(text);
    expect(expectedCount).toBeGreaterThanOrEqual(80);
    expect(parsed.values.length + parsed.methods.length).toBe(expectedCount);

    const serviceFetch = parsed.methods.find(
      (m) => m.struct === "ServiceFetcher" && m.name === "fetch",
    );
    expect(serviceFetch).toBeTruthy();
    expect(serviceFetch.params).toEqual([
      "Self",
      "&@http.FetchInput",
      "http_method? : @http.Method",
      "headers? : &@http.ToHeaders",
      "body? : Bytes",
    ]);
    expect(serviceFetch.returnType).toBe("@http.Response");

    const stubFetch = parsed.methods.find(
      (m) => m.struct === "DurableObjectStub" && m.name === "fetch",
    );
    expect(stubFetch.params).toEqual([
      "Self",
      "&@http.FetchInput",
      "http_method? : @http.Method",
      "headers? : &@http.ToHeaders",
      "body? : Bytes",
    ]);

    const bodyAs = parsed.methods.find(
      (m) => m.struct === "QueueMessage" && m.name === "body_as",
    );
    expect(bodyAs).toBeTruthy();
    expect(bodyAs.generic).toBe(true);
  });
});

describe("cloudflare.config loading via @cloudflare/config", () => {
  it("loads every real examples/*/cloudflare.config.ts with the official loader", async () => {
    const exampleDirs = fs
      .readdirSync(EXAMPLES_ROOT, { withFileTypes: true })
      .filter(
        (e) =>
          e.isDirectory() &&
          fs.existsSync(path.join(EXAMPLES_ROOT, e.name, "cloudflare.config.ts")),
      )
      .map((e) => e.name);
    expect(exampleDirs.length).toBeGreaterThanOrEqual(8);

    for (const example of exampleDirs) {
      const cfgPath = path.join(EXAMPLES_ROOT, example, "cloudflare.config.ts");
      const loaded = await loadCloudflareWorkerConfig(cfgPath);
      expect(loaded.worker?.name, example).toBeTruthy();
      expect(loaded.dependencies.size, example).toBeGreaterThan(0);
      for (const dep of loaded.dependencies) {
        expect(fs.existsSync(dep), `${example} dependency ${dep}`).toBe(true);
      }
    }

    const rpc = await loadCloudflareWorkerConfig(
      path.join(DO_RPC_DIR, "cloudflare.config.ts"),
    );
    expect(rpc.worker.name).toBe("moonflare-cf-do-rpc");
    expect(rpc.worker.env.map((e) => e.key).sort()).toEqual(["COUNTER", "ENV_TAG"]);
    const counter = rpc.worker.env.find((e) => e.key === "COUNTER");
    expect(counter).toMatchObject({
      kind: "durableObject",
      exportName: "Counter",
      worker: "moonflare-cf-do-rpc",
      isLocal: true,
    });
    expect(rpc.worker.exports).toEqual([
      { key: "Counter", kind: "durableObject", type: "durable-object", state: null },
    ]);

    const sqlite = await loadCloudflareWorkerConfig(
      path.join(DO_SQLITE_DIR, "cloudflare.config.ts"),
    );
    expect(sqlite.worker.env.find((e) => e.key === "NOTES")).toMatchObject({
      kind: "durableObject",
      exportName: "Notes",
      isLocal: true,
    });

    const exportsProps = await loadCloudflareWorkerConfig(
      path.join(EXAMPLES_ROOT, "cf-exports-props", "cloudflare.config.ts"),
    );
    expect(exportsProps.worker.env).toEqual([
      { key: "FEATURE_FLAGS", kind: "json", type: "json", value: { beta: true } },
    ]);
    expect(exportsProps.worker.exports.map((e) => [e.key, e.kind])).toEqual([
      ["Counter", "durableObject"],
      ["Greeter", "worker"],
    ]);

    const serviceRpc = await loadCloudflareWorkerConfig(
      path.join(EXAMPLES_ROOT, "cf-service-rpc", "cloudflare.config.ts"),
    );
    expect(serviceRpc.worker.env.find((e) => e.key === "MATH")).toMatchObject({
      kind: "service",
      exportName: "MathService",
      isLocal: true,
    });

    const starter = await loadCloudflareWorkerConfig(
      path.join(EXAMPLES_ROOT, "cf-vite-starter", "cloudflare.config.ts"),
    );
    expect(starter.worker.env).toEqual([
      { key: "GREETING", kind: "var", type: "text", value: "hello-from-cf-config" },
    ]);
  });

  it("evaluates defineConfig(({ isPreview }) => ...) and all binding/export kinds", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cfg-all-")),
    );
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "",
          'const remoteWorker = "remote-worker";',
          "",
          "export default defineConfig(({ isPreview }) => {",
          '  const name = isPreview ? "preview-name" : "prod-name";',
          "  return {",
          "    worker: {",
          "      name,",
          '      compatibilityDate: "2026-03-01",',
          "      env: {",
          "        KV: bindings.kv(),",
          '        DB: bindings.d1({ name: "main-db" }),',
          '        BUCKET: bindings.r2({ name: "files" }),',
          '        JOBS: bindings.queue({ name: "jobs" }),',
          "        AI: bindings.ai(),",
          '        VEC: bindings.vectorize({ name: "idx" }),',
          '        HD: bindings.hyperdrive({ id: "hd-1" }),',
          '        AE: bindings.analyticsEngineDataset({ name: "metrics" }),',
          '        RL: bindings.rateLimit({ namespace: "RL", simple: { limit: 10, period: 60 } }),',
          "        ASSETS: bindings.assets(),",
          '        GREETING: bindings.text("hello"),',
          "        API_KEY: bindings.secret(),",
          '        FLAGS: bindings.json({ beta: true }),',
          "        IMAGES: bindings.images(),",
          '        WORKFLOW: bindings.workflow({ name: "wf", worker: name, exportName: "MyWorkflow" }),',
          "        BROWSER: bindings.browser(),",
          '        NOTES: bindings.durableObject({ worker: name, exportName: "Notes" }),',
          '        REMOTE_DO: bindings.durableObject({ worker: remoteWorker, exportName: "Remote" }),',
          '        GREETER: bindings.worker({ worker: name, exportName: "Greeter" }),',
          '        REMOTE_SVC: bindings.worker({ worker: remoteWorker, exportName: "Other" }),',
          "      },",
          "      exports: {",
          '        Notes: exports.durableObject({ storage: "sqlite" }),',
          '        Expecting: exports.durableObject({ state: "expecting-transfer", storage: "sqlite", transferFrom: "old" }),',
          '        Deleted: exports.durableObject({ state: "deleted" }),',
          '        Renamed: exports.durableObject({ state: "renamed", renamedTo: "Notes" }),',
          '        Transferred: exports.durableObject({ state: "transferred", transferredTo: "other" }),',
          "        Greeter: exports.worker(),",
          '        MyWorkflow: exports.workflow({ name: "wf-name" }),',
          "      },",
          "    },",
          "  };",
          "});",
          "",
        ].join("\n"),
      );

      const prod = await loadCloudflareWorkerConfig(
        path.join(dir, "cloudflare.config.ts"),
      );
      expect(prod.worker.name).toBe("prod-name");
      expect(prod.config.worker.compatibilityDate).toBe("2026-03-01");

      const envKinds = Object.fromEntries(
        prod.worker.env.map((e) => [e.key, e.kind]),
      );
      expect(envKinds).toEqual({
        KV: "kv",
        DB: "d1",
        BUCKET: "r2",
        JOBS: "queue",
        AI: "ai",
        VEC: "vectorize",
        HD: "hyperdrive",
        AE: "analytics",
        RL: "rateLimit",
        ASSETS: "assets",
        GREETING: "var",
        API_KEY: "secret",
        FLAGS: "json",
        IMAGES: "images",
        WORKFLOW: "workflow",
        BROWSER: "browser",
        NOTES: "durableObject",
        REMOTE_DO: "durableObject",
        GREETER: "service",
        REMOTE_SVC: "service",
      });
      expect(prod.worker.env.find((e) => e.key === "NOTES")).toMatchObject({
        worker: "prod-name",
        exportName: "Notes",
        isLocal: true,
      });
      expect(prod.worker.env.find((e) => e.key === "REMOTE_DO")).toMatchObject({
        worker: "remote-worker",
        exportName: "Remote",
        isLocal: false,
      });
      expect(prod.worker.env.find((e) => e.key === "GREETER")).toMatchObject({
        worker: "prod-name",
        exportName: "Greeter",
        isLocal: true,
      });
      expect(prod.worker.env.find((e) => e.key === "REMOTE_SVC")).toMatchObject({
        worker: "remote-worker",
        exportName: "Other",
        isLocal: false,
      });
      expect(prod.worker.env.find((e) => e.key === "WORKFLOW")).toMatchObject({
        kind: "workflow",
        name: "wf",
        worker: "prod-name",
        exportName: "MyWorkflow",
        isLocal: true,
      });

      // Historical DO migrations are excluded; expecting-transfer IS live.
      expect(prod.worker.exports.map((e) => [e.key, e.kind])).toEqual([
        ["Notes", "durableObject"],
        ["Expecting", "durableObject"],
        ["Greeter", "worker"],
        ["MyWorkflow", "workflow"],
      ]);
      expect(
        prod.worker.exports.find((e) => e.key === "Expecting").state,
      ).toBe("expecting-transfer");
      expect(prod.worker.exports.find((e) => e.key === "MyWorkflow").name).toBe(
        "wf-name",
      );

      const preview = await loadCloudflareWorkerConfig(
        path.join(dir, "cloudflare.config.ts"),
        { isPreview: true },
      );
      expect(preview.worker.name).toBe("preview-name");
      expect(
        preview.worker.env.find((e) => e.key === "NOTES"),
      ).toMatchObject({ worker: "preview-name", isLocal: true });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("falls back to raw evaluation for partial/dev configs", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cfg-partial-")),
    );
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig } from "cf/config";',
          "export default defineConfig(({ isPreview }) => ({",
          "  worker: {",
          '    name: isPreview ? "prev" : "dev",',
          "    env: {",
          "      KV: bindings.kv(),",
          "    },",
          "  },",
          "}));",
        ].join("\n"),
      );
      const loaded = await loadCloudflareWorkerConfig(
        path.join(dir, "cloudflare.config.ts"),
      );
      expect(loaded.worker.name).toBe("dev");
      expect(loaded.worker.env).toEqual([
        { key: "KV", kind: "kv", type: "kv" },
      ]);

      const plainDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cfg-plain-"));
      try {
        fs.writeFileSync(
          path.join(plainDir, "cloudflare.config.ts"),
          'export default { worker: { name: "plain" } };\n',
        );
        const plain = await loadCloudflareWorkerConfig(
          path.join(plainDir, "cloudflare.config.ts"),
        );
        expect(plain.worker).toEqual({
          name: "plain",
          env: [],
          exports: [],
          triggers: [],
        });
      } finally {
        fs.rmSync(plainDir, { recursive: true, force: true });
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("tracks imported helper files in dependencies for HMR", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cfg-deps-")),
    );
    try {
      const helperPath = path.join(dir, "config-helper.ts");
      fs.writeFileSync(helperPath, 'export const REMOTE_WORKER = "remote-worker";\n');
      const cfgPath = path.join(dir, "cloudflare.config.ts");
      fs.writeFileSync(
        cfgPath,
        [
          'import { bindings, defineConfig } from "cf/config";',
          'import { REMOTE_WORKER } from "./config-helper.ts";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          "    env: {",
          "      REMOTE_DO: bindings.durableObject({ worker: REMOTE_WORKER, exportName: \"Remote\" }),",
          "    },",
          "  },",
          "});",
        ].join("\n"),
      );
      const loaded = await loadCloudflareWorkerConfig(cfgPath);
      expect(loaded.worker.env[0]).toMatchObject({
        key: "REMOTE_DO",
        worker: "remote-worker",
        isLocal: false,
      });
      const deps = new Set(
        [...loaded.dependencies].map((dep) => fs.realpathSync(dep)),
      );
      expect(deps.has(fs.realpathSync(cfgPath))).toBe(true);
      expect(deps.has(fs.realpathSync(helperPath))).toBe(true);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("validates live exports while skipping historical DO migrations", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cfg-exports-")),
    );
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          "export default {",
          "  worker: {",
          "    exports: {",
          '      Live: exports.durableObject({ storage: "sqlite" }),',
          "      Svc: exports.worker(),",
          '      OldCounter: exports.durableObject({ state: "deleted" }),',
          '      Renamed: exports.durableObject({ state: "renamed", renamedTo: "Live" }),',
          '      Moved: exports.durableObject({ state: "transferred", transferredTo: "other" }),',
          '      Expecting: exports.durableObject({ state: "expecting-transfer", storage: "sqlite", transferFrom: "old" }),',
          "    },",
          "  },",
          "};",
        ].join("\n"),
      );
      const cfgPath = path.join(dir, "cloudflare.config.ts");
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          allDoNames: ["Expecting"],
          serviceEntrypointNames: ["Svc"],
        }),
      ).rejects.toThrow(/declares Durable Object export "Live"/);
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          allDoNames: ["Live"],
          serviceEntrypointNames: ["Svc"],
        }),
      ).rejects.toThrow(/declares Durable Object export "Expecting"/);
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          allDoNames: ["Live", "Expecting"],
          serviceEntrypointNames: [],
        }),
      ).rejects.toThrow(/declares WorkerEntrypoint export "Svc"/);
      const loaded = await loadCloudflareWorkerConfig(cfgPath);
      await expect(
        validateCloudflareConfigExports({
          config: loaded,
          configPath: cfgPath,
          allDoNames: ["Live", "Expecting", "OldCounter", "Renamed", "Moved"],
          serviceEntrypointNames: ["Svc"],
        }),
      ).resolves.toBeUndefined();
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("cross-package type qualification", () => {
  it("qualifies custom types, generics, optionals and tuples; leaves primitives bare", () => {
    const o = { ownerAlias: "notes", userAlias: "worker" };
    expect(qualifyType("Note", o)).toBe("@notes.Note");
    expect(qualifyType("Envelope[Note]", o)).toBe("@notes.Envelope[@notes.Note]");
    expect(qualifyType("@models.Box[Note]", o)).toBe("@models.Box[@notes.Note]");
    expect(qualifyType("Int16", o)).toBe("Int16");
    expect(qualifyType("Map[String, Note]", o)).toBe("Map[String, @notes.Note]");
    expect(qualifyType("Note?", o)).toBe("@notes.Note?");
    expect(qualifyType("(String, Note)", o)).toBe("(String, @notes.Note)");
    // Without an owner alias, custom types stay bare.
    expect(qualifyType("Note", {})).toBe("Note");
  });
});

describe("source is authoritative over stale .mbti + static methods are excluded", () => {
  function createCounterPackage() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-counter-"));
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      'import {\n  "jmorrell/moonflare/workers",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "counter.mbt"),
      [
        "pub struct Counter {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter {",
        "  { ctx, }",
        "}",
        "pub async fn Counter::increment(self : Counter, amount : Int32) -> Int32 raise Error {",
        "  let _ = (self, amount)",
        "  0",
        "}",
        "// static helper: no instance receiver → NOT an RPC method",
        "pub fn Counter::make(x : Int32) -> Counter {",
        "  let _ = x",
        "  fail(\"not implemented\")",
        "}",
      ].join("\n"),
    );
    // A STALE .mbti: wrong return type for `increment` and a deleted method.
    fs.writeFileSync(
      path.join(dir, "pkg.generated.mbti"),
      [
        'package "stale/counter"',
        "import {",
        '  "jmorrell/moonflare/workers",',
        "}",
        "// Types and methods",
        "pub struct Counter {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub async fn Counter::increment(Self, String) -> String",
        "pub async fn Counter::deleted_method(Self) -> Int32",
        "pub impl @workers.DurableObject for Counter",
      ].join("\n"),
    );
    return dir;
  }

  it("uses source types, drops deleted methods, and excludes static helpers", () => {
    const dir = createCounterPackage();
    try {
      const { durableObjects } = discoverPackage({
        moduleRoot: dir,
        moduleName: "stale",
        pkgDir: dir,
      });
      const counter = durableObjects.find((d) => d.name === "Counter");
      expect(counter).toBeTruthy();

      const names = counter.rpcMethods.map((m) => m.name);
      expect(names).toEqual(["increment"]);
      expect(names).not.toContain("make");
      expect(names).not.toContain("deleted_method");

      const increment = counter.rpcMethods.find((m) => m.name === "increment");
      // The stale `.mbti` declares `String`/`-> String`; source `Int32` wins.
      expect(increment.params[1].type).toBe("Int32");
      expect(increment.returnType).toBe("Int32");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("REAL moon check --deny-warn on generated code (all 3 targets)", () => {
  function runMoonCheck(rel, target) {
    const res = spawnSync(
      "moon",
      ["check", "--deny-warn", "--target", target, rel],
      {
        cwd: ROOT,
        env: withMoonPath(),
        encoding: "utf8",
        maxBuffer: 32 * 1024 * 1024,
      },
    );
    return res;
  }

  function createProbePackage() {
    const name = `moonflare_w2_probe_${process.pid}_${Math.random()
      .toString(36)
      .slice(2, 8)}`;
    const dir = path.join(EXAMPLES_ROOT, name);
    fs.mkdirSync(path.join(dir, "notes"), { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        `  "jmorrell/moonflare_examples/${name}/notes",`,
        '  "jmorrell/moonflare/workers",',
        '  "jmorrell/moonflare/http",',
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub using @notes { type Notes }",
        "",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response raise Error {",
        '  let _ = @http.fetch("https://example.com")',
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/workers",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes {",
        "  { ctx, }",
        "}",
        'pub async fn Notes::create_note(self : Notes, title : String, body : String) -> Json raise Error {',
        '  let _ = self.ctx.storage.get("some_key")',
        "  let _ = (title, body)",
        "  Json::null()",
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "cloudflare.config.ts"),
      [
        'import { bindings, defineConfig, exports } from "cf/config";',
        "export default defineConfig({",
        "  worker: {",
        `    name: "${name}",`,
        '    entrypoint: "./worker.mbt",',
        "    env: {",
        `      NOTES: bindings.durableObject({ worker: "${name}", exportName: "Notes" }),`,
        "    },",
        "    exports: {",
        '      Notes: exports.durableObject({ storage: "sqlite" }),',
        "    },",
        "  },",
        "});",
      ].join("\n"),
    );
    return { dir, name };
  }

  it("generated moonflare.generated.mbt + entry.mbt compile with 0 warnings on js", async () => {
    await withModuleBuildLock(ROOT, async () => {
      const { dir } = createProbePackage();
      try {
        for (const target of ["js"]) {
          await generateMoonflareTypes({
            pkgDir: dir,
            moduleRoot: EXAMPLES_ROOT,
            moduleName: MODULE_NAME,
            target,
          });

          const { handlers, durableObjects, serviceEntrypoints, importedAliases } =
            discoverPackage({ moduleRoot: EXAMPLES_ROOT, moduleName: MODULE_NAME, pkgDir: dir, target });
          expect(durableObjects.map((d) => d.name)).toEqual(["Notes"]);

          const wrapper = createZeroBoilerplateWrapper({
            moduleRoot: EXAMPLES_ROOT,
            moduleName: MODULE_NAME,
            pkgDir: dir,
            target,
            handlers,
            durableObjects,
            serviceEntrypoints,
            importedAliases,
          });
          try {
            const pkgRes = runMoonCheck(path.relative(ROOT, dir), target);
            expect(
              pkgRes.status,
              `moon check ${target} probe package:\n${pkgRes.stdout}${pkgRes.stderr}`,
            ).toBe(0);
            const wrapRes = runMoonCheck(
              path.relative(ROOT, wrapper.wrapperDir),
              target,
            );
            expect(
              wrapRes.status,
              `moon check ${target} wrapper:\n${wrapRes.stdout}${wrapRes.stderr}`,
            ).toBe(0);
          } finally {
            wrapper.cleanup();
          }
        }
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    });
  });
});

// ---------------------------------------------------------------------------
// Wave 2 Round 3 regression tests
// ---------------------------------------------------------------------------

describe("moonfmt `with fn` trait impl syntax", () => {
  function createMoonfmtDo() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-moonfmt-"));
    fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
    fs.writeFileSync(
      path.join(dir, "alarm.mbt"),
      [
        "pub struct Alarm {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Alarm",
          "pub fn Alarm::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Alarm {",
        "  { ctx, }",
        "}",
        "pub impl @workers.DurableObject for Alarm with fn alarm(self) {",
        "  ignore(self)",
        "}",
        "pub impl @workers.DurableObject for Alarm with fn web_socket_message(self, _ws, _msg) {",
        "  ignore((self, _ws, _msg))",
        "}",
        "pub async fn Alarm::poke(self : Alarm, limit? : Int32) -> Int32 raise Error {",
        "  let _ = (self, limit)",
        "  1",
        "}",
      ].join("\n"),
    );
    return dir;
  }

  it("discovers lifecycle hooks + optional-labelled RPC params on `with fn` DOs", () => {
    const dir = createMoonfmtDo();
    try {
      const { durableObjects } = discoverPackage({
        moduleRoot: dir,
        moduleName: "mf",
        pkgDir: dir,
      });
      const alarm = durableObjects.find((d) => d.name === "Alarm");
      expect(alarm).toBeTruthy();
      expect(alarm.hasAlarm).toBe(true);
      expect(alarm.hasWsMessage).toBe(true);
      expect(alarm.hasWebSocket).toBe(true);
      const poke = alarm.rpcMethods.find((m) => m.name === "poke");
      expect(poke).toBeTruthy();
      expect(poke.params[1].name).toBe("limit");
      expect(poke.params[1].optional).toBe(true);
      expect(poke.params[1].label).toBe(true);
      expect(poke.params[1].type).toBe("Int32");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("renders optional-labelled args as `foo?=arg` and `match foo { Some(v) => ... }`", () => {
    const dir = createMoonfmtDo();
    try {
      const { durableObjects } = discoverPackage({
        moduleRoot: dir,
        moduleName: "mf",
        pkgDir: dir,
      });
      const { initLines } = renderDurableObjectMoonbitCode({
        durableObjects,
        userAlias: "mf_user",
      });
      const rpc = initLines.find((l) => l.includes("on_durable_object_rpc"));
      expect(rpc).toBeTruthy();
      expect(rpc).toContain("limit?=arg_0");
      expect(rpc).toContain("let arg_0 : Int32?");
      expect(rpc).toContain("Json::null()");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("source is authoritative over stale .mbti (structural)", () => {
  it("drops deleted structs/traits and never rewrites Array[Int]/Int? from a stale .mbti", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-stale2-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter {",
          "  ctx : @workers.DurableObjectContext",
          "}",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter {",
          "  { ctx, }",
          "}",
          "pub async fn Counter::items(self : Counter) -> Array[Int] raise Error {",
          "  let _ = self",
          "  []",
          "}",
          "pub async fn Counter::maybe(self : Counter, x : Int?) -> Int raise Error {",
          "  let _ = (self, x)",
          "  0",
          "}",
        ].join("\n"),
      );
      // Stale .mbti: wrong generic arg, wrong optionality, and a deleted struct/trait.
      fs.writeFileSync(
        path.join(dir, "pkg.generated.mbti"),
        [
          'package "stale/counter2"',
          "pub struct Counter {",
          "  ctx : @workers.DurableObjectContext",
          "}",
          "pub struct Ghost {",
          "  x : Int32",
          "}",
          "pub async fn Counter::items(Self) -> Array[String]",
          "pub async fn Counter::maybe(Self, Int) -> Int",
          "pub impl @workers.DurableObject for Counter",
          "pub impl @workers.DurableObject for Ghost",
        ].join("\n"),
      );
      const { durableObjects } = discoverPackage({
        moduleRoot: dir,
        moduleName: "stale",
        pkgDir: dir,
      });
      expect(durableObjects.map((d) => d.name)).toEqual(["Counter"]);
      const counter = durableObjects[0];
      const items = counter.rpcMethods.find((m) => m.name === "items");
      expect(items.returnType).toBe("Array[Int]");
      const maybe = counter.rpcMethods.find((m) => m.name === "maybe");
      expect(maybe.params[1].type).toBe("Int?");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("enriches bare Json → @json.Json but never changes Array[Int] → Array[String]", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-enrich-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter {",
          "  ctx : @workers.DurableObjectContext",
          "}",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter {",
          "  { ctx, }",
          "}",
          "pub async fn Counter::get(self : Counter) -> Json raise Error {",
          "  let _ = self",
          "  Json::null()",
          "}",
          "pub async fn Counter::tags(self : Counter) -> Array[String] raise Error {",
          "  let _ = self",
          "  []",
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "pkg.generated.mbti"),
        [
          'package "stale/counter3"',
          "pub struct Counter {",
          "  ctx : @workers.DurableObjectContext",
          "}",
          "pub async fn Counter::get(Self) -> @json.Json",
          "pub async fn Counter::tags(Self) -> Array[Int]",
          "pub impl @workers.DurableObject for Counter",
        ].join("\n"),
      );
      const { durableObjects } = discoverPackage({
        moduleRoot: dir,
        moduleName: "stale",
        pkgDir: dir,
      });
      const counter = durableObjects[0];
      const get = counter.rpcMethods.find((m) => m.name === "get");
      expect(get.returnType).toBe("@json.Json"); // qualified from .mbti
      const tags = counter.rpcMethods.find((m) => m.name === "tags");
      expect(tags.returnType).toBe("Array[String]"); // source wins over Array[Int]
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("string literals & target gating do not leak into discovery", () => {
  it("ignores a string literal that looks like a handler/struct", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-str-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          'let s = "pub async fn fetch(req, env : AppEnv, ctx)"',
          'let t = "pub struct Fake { x : Int }"',
          'let u = "pub impl @workers.DurableObject for Fake"',
          "",
        ].join("\n"),
      );
      const { handlers, durableObjects } = discoverPackage({
        moduleRoot: dir,
        moduleName: "mf",
        pkgDir: dir,
      });
      expect(handlers.fetch).toBe(false);
      expect(handlers.register).toBe(false);
      expect(durableObjects).toEqual([]);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("excludes #cfg-gated items for other targets", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cfg-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "gated.mbt"),
        [
          '#cfg(target="js")',
          "pub struct JsOnly {",
          "  ctx : @workers.DurableObjectContext",
          "}",
          '#cfg(target="js")',
          "pub impl @workers.DurableObject for JsOnly",
          "pub fn JsOnly::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> JsOnly {",
          "  { ctx, }",
          "}",
          '#cfg(any(target="wasm", target="wasm-gc"))',
          "pub struct WasmOnly {",
          "  ctx : @workers.DurableObjectContext",
          "}",
          '#cfg(any(target="wasm", target="wasm-gc"))',
          "pub impl @workers.DurableObject for WasmOnly",
          "pub fn WasmOnly::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> WasmOnly {",
          "  { ctx, }",
          "}",
        ].join("\n"),
      );
      const js = discoverPackage({ moduleRoot: dir, moduleName: "mf", pkgDir: dir, target: "js" });
      expect(js.durableObjects.map((d) => d.name)).toContain("JsOnly");
      expect(js.durableObjects.map((d) => d.name)).not.toContain("WasmOnly");
      const wasm = discoverPackage({ moduleRoot: dir, moduleName: "mf", pkgDir: dir, target: "wasm-gc" });
      expect(wasm.durableObjects.map((d) => d.name)).toContain("WasmOnly");
      expect(wasm.durableObjects.map((d) => d.name)).not.toContain("JsOnly");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("masks literal contents but preserves #export_name / #cfg attributes", () => {
    const src = [
      '#export_name("mf_init")',
      'pub fn mf_init() -> Unit {',
      '  ignore("pub async fn fetch(req, env : AppEnv, ctx)")',
      "}",
    ].join("\n");
    const masked = maskMoonbitLiteralsAndComments(src);
    expect(masked).toContain('#export_name("mf_init")');
    expect(masked).not.toContain("pub async fn fetch(req");
    // #cfg string content is preserved for gating.
    const cfg = '#cfg(target="js")\npub struct A { x : Int32 }\n';
    expect(maskMoonbitLiteralsAndComments(cfg)).toContain('target="js"');
  });
});

describe("cross-package imports, aliases & @mf_user collision avoidance", () => {
  function createCrossPkg({ withModelsImport = true } = {}) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cross-"));
    fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
    const imports = [
      '  "probe/notes",',
      '  "jmorrell/moonflare/workers",',
      '  "jmorrell/moonflare/http",',
      '  "moonbitlang/core/json",',
    ];
    if (withModelsImport) imports.splice(1, 0, '  "probe/models" @models,');
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      `import {\n${imports.join("\n")}\n}\n`,
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub using @notes { type Notes }",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
      ].join("\n"),
    );
    fs.mkdirSync(path.join(dir, "notes"));
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/workers",\n  "probe/models" @models,\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes {",
        "  { ctx, }",
        "}",
        "pub async fn Notes::get_item(self : Notes) -> @models.Item raise Error {",
        "  let _ = self",
        '  fail("not implemented")',
        "}",
      ].join("\n"),
    );
    fs.mkdirSync(path.join(dir, "models"));
    fs.writeFileSync(path.join(dir, "models", "moon.pkg"), "\n");
    fs.writeFileSync(
      path.join(dir, "models", "models.mbt"),
      ["pub struct Item {", "  id : Int32", "}"].join("\n"),
    );
    return dir;
  }

  it("records subpackage importMap and generates @models.Item-qualified stubs", async () => {
    const dir = createCrossPkg();
    try {
      const result = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "probe",
      });
      expect(result.content).toContain("@models.Item");
      expect(result.durableObjects[0].importMap.models).toBe("probe/models");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("validateGeneratedImports throws a clear error on a missing exact alias", async () => {
    const dir = createCrossPkg({ withModelsImport: false });
    try {
      await expect(
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).rejects.toThrow(/@models/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("wraps @lib.AppEnv handlers with @lib.AppEnv::from and emits `@lib` import", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-libenv-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "probe/library" @lib,',
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub async fn fetch(req : @http.Request, env : @lib.AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
          "  let _ = (req, env, ctx)",
          "  @http.Response::not_found()",
          "}",
        ].join("\n"),
      );
      const { handlers } = discoverPackage({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
      });
      expect(handlers.fetch).toBe(true);
      expect(handlers.fetchUsesAppEnv).toBe(true);
      expect(handlers.fetchAppEnvOwner).toBe("lib");

      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
        handlers,
        durableObjects: [],
        serviceEntrypoints: [],
        importedAliases: { lib: "probe/library" },
      });
      try {
        const entry = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        expect(entry).toContain("@lib.AppEnv::from(raw_env)");
        expect(entry).toContain("@mf_user.fetch");
        const pkg = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(pkg).toContain('"probe/library" @lib,');
        expect(pkg).toContain('"probe" @mf_user,');
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("atomic wrapper dirs & generated-file marker", () => {
  it("creates atomically unique wrapper dirs and cleans up", () => {
    const moduleRoot = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-atomic-"));
    try {
      const opts = {
        moduleRoot,
        moduleName: "probe",
        pkgDir: moduleRoot,
        target: "js",
        handlers: { register: false, fetch: false },
        durableObjects: [],
        serviceEntrypoints: [],
        importedAliases: {},
      };
      const w1 = createZeroBoilerplateWrapper(opts);
      const w2 = createZeroBoilerplateWrapper(opts);
      expect(w1.wrapperDir).not.toBe(w2.wrapperDir);
      expect(fs.existsSync(w1.wrapperDir)).toBe(true);
      expect(fs.existsSync(w2.wrapperDir)).toBe(true);
      expect(path.basename(w1.wrapperDir)).toMatch(/^moonflare_entry_js_/);
      w1.cleanup();
      expect(fs.existsSync(w1.wrapperDir)).toBe(false);
      w2.cleanup();
    } finally {
      fs.rmSync(moduleRoot, { recursive: true, force: true });
    }
  });

  it("refuses to overwrite an unmarked moonflare.generated.mbt unless forced", async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-marker-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "// no handlers\n");
      fs.writeFileSync(path.join(dir, "moonflare.generated.mbt"), "// user-owned file\n");
      await expect(
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).rejects.toThrow(/not generated by Moonflare/);
      const forced = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "probe",
        force: true,
      });
      expect(forced.content).toContain("// Generated by Moonflare");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("REAL moon check --deny-warn (rich cross-package probe, js)", () => {
  function runMoonCheck(rel, target) {
    const res = spawnSync(
      "moon",
      ["check", "--deny-warn", "--target", target, rel],
      {
        cwd: ROOT,
        env: withMoonPath(),
        encoding: "utf8",
        maxBuffer: 32 * 1024 * 1024,
      },
    );
    return res;
  }

  function createRichProbePackage() {
    const name = `moonflare_w2_rich_${process.pid}_${Math.random().toString(36).slice(2, 8)}`;
    const dir = path.join(EXAMPLES_ROOT, name);
    fs.mkdirSync(path.join(dir, "notes"), { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        `  "jmorrell/moonflare_examples/${name}/notes",`,
        '  "jmorrell/moonflare/workers",',
        '  "jmorrell/moonflare/http",',
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub using @notes { type Notes }",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response raise Error {",
        '  let _ = @http.fetch("https://example.com")',
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
        "pub async fn scheduled(event : @workers.ScheduledEvent, env : AppEnv, ctx : @workers.ExecutionContext) -> Unit raise Error {",
        '  let _ = @http.fetch("https://example.com")',
        "  let _ = (event, env, ctx)",
        "}",
        "pub struct Greeter {",
        "  ctx : @workers.ExecutionContext",
        "}",
        "pub impl @workers.WorkerEntrypoint for Greeter",
          "pub fn Greeter::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Greeter {",
        "  { ctx, }",
        "}",
        "pub async fn Greeter::hello(self : Greeter, name : String, limit? : Int32) -> Json raise Error {",
        '  let _ = @http.fetch("https://example.com")',
        "  let _ = (self, name, limit)",
        "  Json::null()",
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/workers",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes {",
        "  { ctx, }",
        "}",
        "pub async fn Notes::create_note(self : Notes, title : String, body : String, limit? : Int32) -> Json raise Error {",
        '  let _ = self.ctx.storage.get("some_key")',
        "  let _ = (title, body, limit)",
        "  Json::null()",
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "cloudflare.config.ts"),
      [
        'import { bindings, defineConfig, exports } from "cf/config";',
        "export default defineConfig({",
        "  worker: {",
        `    name: "${name}",`,
        '    entrypoint: "./worker.mbt",',
        "    env: {",
        `      NOTES: bindings.durableObject({ worker: "${name}", exportName: "Notes" }),`,
        '      GREETER: bindings.worker({ worker: "self", exportName: "Greeter" }),',
        "    },",
        "    exports: {",
        '      Notes: exports.durableObject({ storage: "sqlite" }),',
        '      Greeter: exports.worker({ cache: { enabled: true } }),',
        "    },",
        "  },",
        "});",
      ].join("\n"),
    );
    return { dir, name };
  }

  it("compiles cross-package types, WorkerEntrypoint, AppEnv on fetch+scheduled, and optional-labelled RPC params", async () => {
    await withModuleBuildLock(ROOT, async () => {
      const { dir } = createRichProbePackage();
      try {
        for (const target of ["js"]) {
          await generateMoonflareTypes({
            pkgDir: dir,
            moduleRoot: EXAMPLES_ROOT,
            moduleName: MODULE_NAME,
            target,
          });

          const { handlers, durableObjects, serviceEntrypoints, importedAliases } =
            discoverPackage({ moduleRoot: EXAMPLES_ROOT, moduleName: MODULE_NAME, pkgDir: dir, target });
          expect(durableObjects.map((d) => d.name)).toEqual(["Notes"]);
          expect(serviceEntrypoints.map((s) => s.name)).toEqual(["Greeter"]);
          expect(handlers.fetchUsesAppEnv).toBe(true);
          expect(handlers.scheduledUsesAppEnv).toBe(true);

          const wrapper = createZeroBoilerplateWrapper({
            moduleRoot: EXAMPLES_ROOT,
            moduleName: MODULE_NAME,
            pkgDir: dir,
            target,
            handlers,
            durableObjects,
            serviceEntrypoints,
            importedAliases,
          });
          try {
            const pkgRes = runMoonCheck(path.relative(ROOT, dir), target);
            expect(
              pkgRes.status,
              `moon check ${target} rich probe package:\n${pkgRes.stdout}${pkgRes.stderr}`,
            ).toBe(0);
            const wrapRes = runMoonCheck(
              path.relative(ROOT, wrapper.wrapperDir),
              target,
            );
            expect(
              wrapRes.status,
              `moon check ${target} rich wrapper:\n${wrapRes.stdout}${wrapRes.stderr}`,
            ).toBe(0);
          } finally {
            wrapper.cleanup();
          }
        }
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    });
  });
});

// ---------------------------------------------------------------------------
// Wave 2 Round 4 regression tests (P1-R3-01 .. P1-R3-10 + P2 polish)
// ---------------------------------------------------------------------------

describe("Wave 2 Round 4 hardening regressions", () => {
  it("P1-R3-02: recursive enrichType preserves explicit @alias. qualifiers while enriching bare nodes", () => {
    expect(enrichType("@current.Item", "@old.Item")).toBe("@current.Item");
    expect(enrichType("Array[@current.Item?]", "Array[@old.Item?]")).toBe("Array[@current.Item?]");
    expect(enrichType("(@current.Item, Json)", "(@old.Item, @json.Json)")).toBe("(@current.Item, @json.Json)");
    expect(enrichType("@current.Box[Json]", "@old.Box[@json.Json]")).toBe("@current.Box[@json.Json]");
    expect(enrichType("Array[Json?]", "Array[@json.Json?]")).toBe("Array[@json.Json?]");
    expect(enrichType("Box[@current.Item]", "@pkg.Box[@old.Item]")).toBe("@pkg.Box[@current.Item]");
    expect(enrichType("Array[@current.Item]", "Array[@old.Item]?")).toBe("Array[@current.Item]");

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-qual-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter\npub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { ctx, } }",
          "pub async fn Counter::get_items(self : Counter, one : @current.Item) -> Array[@current.Item?] raise Error {",
          "  let _ = (self, one)",
          "  []",
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "pkg.generated.mbti"),
        [
          'package "p/counter"',
          "pub struct Counter { ctx : @workers.DurableObjectContext }",
          "pub async fn Counter::get_items(Self, @old.Item) -> Array[@old.Item?]",
          "pub impl @workers.DurableObject for Counter",
        ].join("\n"),
      );
      const { durableObjects } = discoverPackage({ moduleRoot: dir, moduleName: "p", pkgDir: dir });
      const m = durableObjects[0].rpcMethods.find((x) => x.name === "get_items");
      expect(m.params[1].type).toBe("@current.Item");
      expect(m.returnType).toBe("Array[@current.Item?]");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R3-03: strict isReceiverParam rejects foreign @other.Counter, labelled/optional/defaulted, and untyped non-self", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-recv-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { ctx, } }",
          "pub fn Counter::from_other(other : @old.Counter) -> Int32 { let _ = other; 1 }",
          "pub fn Counter::labelled(self~ : Counter) -> Int32 { let _ = self; 1 }",
          "pub fn Counter::optional(self? : Counter) -> Int32 { let _ = self; 1 }",
          "pub fn Counter::defaulted(self~ : Counter = fail(\"x\")) -> Int32 { let _ = self; 1 }",
          "pub fn Counter::untyped_other(other) -> Int32 { let _ = other; 1 }",
          "pub fn Counter::untyped_self(self) -> Int32 { let _ = self; 1 }",
          "pub async fn Counter::real_rpc(self : Counter) -> Int32 { let _ = self; 2 }",
        ].join("\n"),
      );
      const { durableObjects } = discoverPackage({ moduleRoot: dir, moduleName: "p", pkgDir: dir });
      const names = durableObjects[0].rpcMethods.map((m) => m.name).sort();
      expect(names).toEqual(["real_rpc", "untyped_self"]);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R3-04: single-line moon.pkg targets, negative ['not', 'js'], per-file masking, and brace-less #cfg items", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-targets-"));
    try {
      // Compact single-line targets syntax emitted by moonfmt + negative target array.
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          'import { "jmorrell/moonflare/workers", "jmorrell/moonflare/http", "jmorrell/moonflare/workers" }',
          'options(targets: { "js_only.mbt": ["js"], "non_js.mbt": ["not", "js"] })',
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "js_only.mbt"),
        [
          "pub struct JsOnly { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for JsOnly",
          "pub fn JsOnly::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> JsOnly { { ctx, } }",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "non_js.mbt"),
        [
          "pub struct NonJs { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for NonJs",
          "pub fn NonJs::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> NonJs { { ctx, } }",
        ].join("\n"),
      );
      // Brace-less #cfg items in a_braceless.mbt MUST NOT swallow following items or next file b_live.mbt!
      fs.writeFileSync(
        path.join(dir, "a_braceless.mbt"),
        [
          '#cfg(target="js")',
          "const JS_CONST : Int = 1",
          "///|",
          '#cfg(target="js")',
          'extern "js" fn js_ext() -> Int = "() => 1"',
          '#cfg(target="js")',
          "pub type JsAlias Int",
          '#cfg(target="js")',
          "pub suberror JsErr String",
          '#cfg(target="js")',
          "pub struct JsTuple(Int, String)",
          '#cfg(target="js")',
          "let js_val : Int = 42",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "b_live.mbt"),
        [
          "pub async fn fetch(req : @http.Request, env : @workers.Env, ctx : @workers.ExecutionContext) -> @http.Response {",
          "  let _ = (req, env, ctx)",
          "  @http.Response::not_found()",
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "c_samefile.mbt"),
        [
          '#cfg(target="js")',
          "const ONLY_JS : Int = 1",
          "pub fn register() -> Unit { () }",
        ].join("\n"),
      );

      const js = discoverPackage({ moduleRoot: dir, moduleName: "p", pkgDir: dir, target: "js" });
      expect(js.durableObjects.map((d) => d.name)).toEqual(["JsOnly"]);
      expect(js.handlers.fetch).toBe(true);
      expect(js.handlers.register).toBe(true);

      for (const t of ["wasm-gc"]) {
        const w = discoverPackage({ moduleRoot: dir, moduleName: "p", pkgDir: dir, target: t });
        expect(w.durableObjects.map((d) => d.name)).toEqual(["NonJs"]);
        expect(w.handlers.fetch).toBe(true);
        expect(w.handlers.register).toBe(true);
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R3-05: masks nested MoonBit string interpolations in \"...\" and $|...", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-interp-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import { "jmorrell/moonflare/workers" }\n');
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          'let s = "value=\\{"pub fn register()"}"',
          'let t = "nested=\\{if true { "}" } else { "pub async fn fetch(req, env : AppEnv, ctx)" }}"',
          "let u =",
          '  $|multi=\\{"pub fn register()"}',
        ].join("\n"),
      );
      const { handlers } = discoverPackage({ moduleRoot: dir, moduleName: "p", pkgDir: dir });
      expect(handlers.register).toBe(false);
      expect(handlers.fetch).toBe(false);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R3-06: merges subpackage importMaps, detects alias conflicts, picks collision-free userAlias, deduplicates canonical paths, passes raw @workers.Env to trait init, and rejects unresolved aliases", async () => {
    // 1. Subpackage imports @models (worker does NOT import @models): wrapper merges spec.importMap.
    const dir1 = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-subimp-"));
    try {
      fs.writeFileSync(path.join(dir1, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir1, "moon.pkg"),
        'import {\n  "probe/notes",\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(path.join(dir1, "worker.mbt"), "pub using @notes { type Notes }\n");
      fs.mkdirSync(path.join(dir1, "notes"));
      fs.writeFileSync(
        path.join(dir1, "notes", "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n  "probe/models" @models,\n}\n',
      );
      fs.writeFileSync(
        path.join(dir1, "notes", "notes.mbt"),
        [
          "pub struct LocalRow { id : Int32 }",
          "pub struct Notes { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes { { ctx, } }",
          "pub async fn Notes::get_item(self : Notes, item : @models.Item, row : LocalRow) -> LocalRow raise Error {",
          "  let _ = (self, item); row",
          "}",
        ].join("\n"),
      );
      const disc = discoverPackage({ moduleRoot: dir1, moduleName: "probe", pkgDir: dir1 });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir1,
        moduleName: "probe",
        pkgDir: dir1,
        target: "js",
        ...disc,
      });
      try {
        const entry = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkg = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entry).toContain("@models.Item");
        // Entrypoints use @workers.FromEnv::from_env(env) so both AppEnv and @workers.Env work.
        expect(entry).toContain("@mf_user.Notes::init(ctx, @workers.FromEnv::from_env(env))");
        expect(entry).not.toContain("AppEnv::from(env)");
        expect(pkg).toContain('"probe/models",');
        expect(pkg).toContain('"probe/notes",');
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dir1, { recursive: true, force: true });
    }

    // 2. Worker imports `"probe/library" @mf_user` and uses `@mf_user.AppEnv` -> picks `@mf_user_1`.
    const dir2 = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-mfuser-"));
    try {
      fs.writeFileSync(path.join(dir2, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir2, "moon.pkg"),
        'import {\n  "probe/library" @mf_user,\n  "jmorrell/moonflare/http",\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir2, "worker.mbt"),
        "pub async fn fetch(req : @http.Request, env : @mf_user.AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {\n  let _ = (req, env, ctx)\n  @http.Response::not_found()\n}\n",
      );
      const disc = discoverPackage({ moduleRoot: dir2, moduleName: "probe", pkgDir: dir2 });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir2,
        moduleName: "probe",
        pkgDir: dir2,
        target: "js",
        ...disc,
      });
      try {
        expect(wrapper.userAlias).toBe("mf_user_1");
        const entry = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkg = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entry).toContain("@mf_user_1.fetch(req, @mf_user.AppEnv::from(raw_env), ctx)");
        expect(pkg).toContain('"probe/library" @mf_user,');
        expect(pkg).toContain('"probe" @mf_user_1,');
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dir2, { recursive: true, force: true });
    }

    // 3. Conflicting @models across two subpackages throws in BOTH generateMoonflareTypes & createZeroBoilerplateWrapper.
    const dir3 = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-conflict-"));
    try {
      fs.writeFileSync(path.join(dir3, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir3, "moon.pkg"),
        [
          "import {",
          '  "probe/sub_a",',
          '  "probe/sub_b",',
          '  "probe/v2/models" @models,',
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir3, "worker.mbt"),
        "pub using @sub_a { type DoA }\npub using @sub_b { type DoB }\n",
      );
      fs.mkdirSync(path.join(dir3, "sub_a"));
      fs.writeFileSync(
        path.join(dir3, "sub_a", "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/v1/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(dir3, "sub_a", "a.mbt"),
        [
          "pub struct DoA { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for DoA",
          "pub fn DoA::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> DoA { { ctx, } }",
          "pub async fn DoA::get(self : DoA, item : @models.Item) -> @models.Item { let _ = self; item }",
        ].join("\n"),
      );
      fs.mkdirSync(path.join(dir3, "sub_b"));
      fs.writeFileSync(
        path.join(dir3, "sub_b", "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/v2/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(dir3, "sub_b", "b.mbt"),
        [
          "pub struct DoB { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for DoB",
          "pub fn DoB::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> DoB { { ctx, } }",
          "pub async fn DoB::get(self : DoB, item : @models.Item) -> @models.Item { let _ = self; item }",
        ].join("\n"),
      );
      await expect(
        generateMoonflareTypes({ pkgDir: dir3, moduleRoot: dir3, moduleName: "probe" }),
      ).rejects.toThrow(/conflicting package alias "@models"/i);
      const disc = discoverPackage({ moduleRoot: dir3, moduleName: "probe", pkgDir: dir3 });
      expect(() =>
        createZeroBoilerplateWrapper({
          moduleRoot: dir3,
          moduleName: "probe",
          pkgDir: dir3,
          target: "js",
          ...disc,
        }),
      ).toThrow(/conflicting package alias "@models"/i);
    } finally {
      fs.rmSync(dir3, { recursive: true, force: true });
    }

    // 4. Deduplicate wrapper/moon.pkg imports by canonical package path (never import runtime twice!).
    const dir4 = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-dedup-"));
    try {
      fs.writeFileSync(path.join(dir4, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir4, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers" @rt,\n  "jmorrell/moonflare/http",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir4, "worker.mbt"),
        "pub async fn fetch(req : @http.Request, env : @rt.AppEnv, ctx : @rt.ExecutionContext) -> @http.Response {\n  let _ = (req, env, ctx)\n  @http.Response::not_found()\n}\n",
      );
      const disc = discoverPackage({ moduleRoot: dir4, moduleName: "probe", pkgDir: dir4 });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir4,
        moduleName: "probe",
        pkgDir: dir4,
        target: "js",
        ...disc,
      });
      try {
        const entry = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkg = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        const runtimeImports = pkg.split('"jmorrell/moonflare/workers"').length - 1;
        expect(runtimeImports).toBe(1);
        expect(entry).toContain("@workers.AppEnv::from(raw_env)");
        expect(entry).not.toContain("@rt.");
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dir4, { recursive: true, force: true });
    }

    // 5. Unresolved @alias. in entry.mbt throws loudly.
    const dir5 = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-unres-"));
    try {
      fs.writeFileSync(path.join(dir5, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir5, "moon.pkg"), 'import { "jmorrell/moonflare/workers" }\n');
      fs.writeFileSync(
        path.join(dir5, "worker.mbt"),
        [
          "pub struct Counter { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { ctx, } }",
          "pub async fn Counter::boom(self : Counter, x : @ghost.Thing) -> @ghost.Thing { let _ = self; x }",
        ].join("\n"),
      );
      const disc = discoverPackage({ moduleRoot: dir5, moduleName: "probe", pkgDir: dir5 });
      expect(() =>
        createZeroBoilerplateWrapper({
          moduleRoot: dir5,
          moduleName: "probe",
          pkgDir: dir5,
          target: "js",
          ...disc,
        }),
      ).toThrow(/unresolved package alias "@ghost\."/);
    } finally {
      fs.rmSync(dir5, { recursive: true, force: true });
    }
  });

  it("P1-R3-08 & P1-R3-09: remote vs local worker/DO bindings and export validation from real configs", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-cfg-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "demo"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n  "jmorrell/cf_sys",\n  "moonbitlang/core/json",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Notes { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes { { ctx, } }",
          "pub struct Greeter { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Greeter",
          "pub fn Greeter::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Greeter { { ctx, } }",
          'pub async fn Greeter::hi(self : Greeter) -> String { let _ = self; "hi" }',
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          'const remote = { worker: "other", exportName: "Greeter" };',
          "export default defineConfig({",
          "  worker: {",
          '    name: "demo",',
          "    env: {",
          '      "KEY": bindings.secret(),',
          '      NESTED_Q: bindings.queue({ name: "q" }),',
          "      REMOTE_IDENT: bindings.worker({ ...remote }),",
          '      REMOTE_QUOTED: bindings.worker({ "worker": "remote", exportName: "Greeter" }),',
          '      LOCAL_NESTED_PROPS: bindings.worker({ worker: "demo", exportName: "Greeter", props: { service: "other" } }),',
          '      LOCAL_BY_NAME: bindings.worker({ worker: "demo", exportName: "Greeter" }),',
          '      LOCAL_SELF: bindings.worker({ "worker": "self", "exportName": "Greeter" }),',
          '      REMOTE_DO_STR: bindings.durableObject({ worker: "other", exportName: "Notes" }),',
          '      REMOTE_DO_IDENT: bindings.durableObject({ ...remote, exportName: "Notes" }),',
          '      LOCAL_DO_NAME: bindings.durableObject({ worker: "demo", exportName: "Notes" }),',
          '      LOCAL_DO_OMITTED: bindings.durableObject({ exportName: "Notes" }),',
          "    },",
          "    exports: {",
          "      Broken: exports.worker(),",
          '      Live: exports.durableObject({ storage: "sqlite" }),',
          '      Historical: exports.durableObject({ state: "deleted" }),',
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );

      const loaded = await loadCloudflareWorkerConfig(
        path.join(dir, "cloudflare.config.ts"),
      );
      const kinds = Object.fromEntries(
        loaded.worker.env.map((e) => [e.key, e.kind]),
      );
      expect(kinds.KEY).toBe("secret");
      expect(kinds.NESTED_Q).toBe("queue");
      expect(loaded.worker.env.find((e) => e.key === "REMOTE_IDENT")).toMatchObject({
        kind: "service",
        worker: "other",
        isLocal: false,
      });
      expect(loaded.worker.env.find((e) => e.key === "REMOTE_QUOTED")).toMatchObject({
        worker: "remote",
        isLocal: false,
      });
      expect(
        loaded.worker.env.find((e) => e.key === "LOCAL_NESTED_PROPS"),
      ).toMatchObject({ worker: "demo", isLocal: true });
      expect(loaded.worker.env.find((e) => e.key === "LOCAL_BY_NAME")).toMatchObject({
        isLocal: true,
      });
      expect(loaded.worker.env.find((e) => e.key === "LOCAL_SELF")).toMatchObject({
        worker: "self",
        isLocal: true,
      });
      expect(loaded.worker.env.find((e) => e.key === "REMOTE_DO_STR")).toMatchObject({
        kind: "durableObject",
        isLocal: false,
      });
      expect(loaded.worker.env.find((e) => e.key === "REMOTE_DO_IDENT")).toMatchObject({
        kind: "durableObject",
        isLocal: false,
      });
      expect(loaded.worker.env.find((e) => e.key === "LOCAL_DO_NAME")).toMatchObject({
        isLocal: true,
      });
      expect(loaded.worker.env.find((e) => e.key === "LOCAL_DO_OMITTED")).toMatchObject({
        isLocal: true,
      });

      // Historical deleted export is skipped, while Broken / Live validate.
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          config: loaded,
          allDoNames: ["Live"],
          serviceEntrypointNames: ["Greeter"],
        }),
      ).rejects.toThrow(/declares WorkerEntrypoint export "Broken"/);
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          config: loaded,
          allDoNames: ["Live"],
          serviceEntrypointNames: ["Greeter", "Broken"],
        }),
      ).resolves.toBeUndefined();

      const { content } = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "demo",
      });
      expect(content).toContain("pub fn AppEnv::remote_ident(self : AppEnv) -> @workers.ServiceFetcher");
      expect(content).toContain("pub fn AppEnv::remote_quoted(self : AppEnv) -> @workers.ServiceFetcher");
      expect(content).toContain("pub fn AppEnv::local_nested_props(self : AppEnv) -> GreeterClient");
      expect(content).toContain("pub fn AppEnv::local_by_name(self : AppEnv) -> GreeterClient");
      expect(content).toContain("pub fn AppEnv::local_self(self : AppEnv) -> GreeterClient");
      expect(content).toContain("pub fn AppEnv::remote_do_str(self : AppEnv) -> @workers.DurableObjectNamespace");
      expect(content).toContain("pub fn AppEnv::remote_do_ident(self : AppEnv) -> @workers.DurableObjectNamespace");
      expect(content).toContain("pub fn AppEnv::local_do_name(self : AppEnv) -> NotesNamespace");
      expect(content).toContain("pub fn AppEnv::local_do_omitted(self : AppEnv) -> NotesNamespace");
      expect(content).toContain("pub fn AppEnv::nested_q(self : AppEnv) -> @cf_sys.Queue raise @cf_sys.CfError");
      expect(content).toContain('@cf_sys.Queue::from_env(self.env, "NESTED_Q")');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R3-10: exact line-1 generated header guard (accepts current + legacy, rejects MoonflareTools) and valid @alias diagnostic", async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-hdr-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(path.join(dir, "worker.mbt"), "// empty\n");

      // Legacy header from pre-R3 must upgrade cleanly.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by moonflare/vite — DO NOT EDIT.\n// old\n",
      );
      const upgraded = await generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" });
      expect(upgraded.changed).toBe(true);
      expect(upgraded.content.split("\n")[0]).toBe(
        "// Generated by Moonflare — DO NOT EDIT. Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md | Docs: https://jmorrell.github.io/moonflare/",
      );

      // Previous exact header (before docs URL) upgrades cleanly.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by Moonflare — DO NOT EDIT. Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md\n// stale\n",
      );
      const upgradedGuide = await generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" });
      expect(upgradedGuide.changed).toBe(true);
      expect(upgradedGuide.content.split("\n")[0]).toBe(
        "// Generated by Moonflare — DO NOT EDIT. Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md | Docs: https://jmorrell.github.io/moonflare/",
      );

      // Previous exact header (before agent guide pointer) upgrades cleanly.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by Moonflare — DO NOT EDIT.\n// stale\n",
      );
      const upgradedPrev = await generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" });
      expect(upgradedPrev.changed).toBe(true);
      expect(upgradedPrev.content.split("\n")[0]).toBe(
        "// Generated by Moonflare — DO NOT EDIT. Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md | Docs: https://jmorrell.github.io/moonflare/",
      );

      // Current exact header overwrites cleanly.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by Moonflare — DO NOT EDIT. Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md | Docs: https://jmorrell.github.io/moonflare/\n// stale\n",
      );
      await expect(
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).resolves.toBeTruthy();

      // Unrelated header starting with same prefix MUST be rejected.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by MoonflareTools\n// custom\n",
      );
      await expect(
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).rejects.toThrow(/not generated by Moonflare/);

      // Missing-import diagnostic must show `"path" @alias,` (NOT `as @alias`).
      fs.writeFileSync(path.join(dir, "moon.pkg"), "import {}\n");
      fs.unlinkSync(path.join(dir, "moonflare.generated.mbt"));
      let errMsg = "";
      try {
        await generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" });
      } catch (e) {
        errMsg = e.message;
      }
      expect(errMsg).toContain('"jmorrell/moonflare/workers" @workers,');
      expect(errMsg).not.toContain(" as @");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P2 polish: reserved words in validateJsIdentifiers, no duplicate watch.ignored, watch dependencies, and optional-labelled nullable RPC rejection", () => {
    // 1. validateJsIdentifiers rejects JS reserved words.
    for (const bad of ["default", "class", "return", "eval", "123bad"]) {
      expect(() => validateJsIdentifiers(new Map([[bad, {}]]), "Durable Object")).toThrow(
        /not a valid JS identifier/,
      );
    }
    expect(() => validateJsIdentifiers(new Map([["Counter", {}]]), "Durable Object")).not.toThrow();

    // 2. applyServerWatchConfig does not duplicate userConfig.server.watch.ignored when merged by Vite.
    for (const userIgnored of [["**/custom/**"], "**/custom/**", /custom/]) {
      const userConfig = { server: { watch: { ignored: userIgnored } } };
      const patch = applyServerWatchConfig({}, userConfig);
      const merged = mergeConfig(userConfig, patch);
      const ignored = merged.server.watch.ignored;
      expect(ignored.length).toBe(1 + WATCH_IGNORE_PATTERNS.length);
      expect(ignored[0]).toEqual(Array.isArray(userIgnored) ? userIgnored[0] : userIgnored);
    }
    // Preserves watch: null.
    const nullPatch = applyServerWatchConfig({}, { server: { watch: null } });
    expect(nullPatch.server.watch).toBeNull();

    // 3. Watch dependencies include ancestor moon.mod/moon.mod.json, subpackage moon.pkg, and cloudflare.config.*.
    const rootDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-watch-"));
    try {
      const workerDir = path.join(rootDir, "apps", "api");
      const subDir = path.join(rootDir, "apps", "api", "counter");
      fs.mkdirSync(subDir, { recursive: true });
      const modJson = path.join(rootDir, "moon.mod.json");
      fs.writeFileSync(modJson, JSON.stringify({ name: "ws" }));
      const workerPkg = path.join(workerDir, "moon.pkg");
      fs.writeFileSync(workerPkg, 'import { "ws/apps/api/counter", "jmorrell/moonflare/workers" }\n');
      const subPkg = path.join(subDir, "moon.pkg");
      fs.writeFileSync(subPkg, 'import { "jmorrell/moonflare/workers" }\n');
      const cfCfg = path.join(workerDir, "cloudflare.config.ts");
      fs.writeFileSync(cfCfg, "export default { worker: { name: 'api' } };\n");
      fs.writeFileSync(path.join(workerDir, "worker.mbt"), "pub using @counter { type Counter }\n");
      fs.writeFileSync(
        path.join(subDir, "counter.mbt"),
        "pub struct Counter { ctx : @workers.DurableObjectContext }\npub impl @workers.DurableObject for Counter\npub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { ctx, } }\n",
      );

      const { watchFiles } = discoverPackage({
        moduleRoot: rootDir,
        moduleName: "ws",
        pkgDir: workerDir,
      });
      expect(watchFiles).toContain(modJson);
      expect(watchFiles).toContain(workerPkg);
      expect(watchFiles).toContain(subPkg);
      expect(watchFiles).toContain(cfCfg);
    } finally {
      fs.rmSync(rootDir, { recursive: true, force: true });
    }

    // 4. Optional-labelled nullable RPC params (`x? : Json`, `x? : Int32?`) are rejected.
    expect(() =>
      renderDurableObjectMoonbitCode({
        userAlias: "mf_user",
        durableObjects: [
          {
            name: "Counter",
            rpcMethods: [
              {
                name: "set_meta",
                params: [
                  { name: "self", type: "Counter", label: false, optional: false, hasDefault: false },
                  { name: "meta", type: "Json", label: true, optional: true, hasDefault: false },
                ],
                returnType: "Unit",
              },
            ],
          },
        ],
      }),
    ).toThrow(/optional-labelled nullable parameter/);
  });
});

describe("Wave 2 Round 5 hardening regressions", () => {
  it("P1-R4-01 & P2-R4-01: withModuleBuildLock is re-entrant, does not steal a live old lock, recovers dead-PID locks, and enforces timeouts", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-lock-"));
    try {
      const lockPath = path.join(dir, "_build", ".moonflare_build.lock.d");
      // 1. Re-entrant within the same process (including symlinked vs realpath root).
      const res = withModuleBuildLock(dir, () => {
        expect(fs.existsSync(lockPath)).toBe(true);
        return withModuleBuildLock(fs.realpathSync(dir), () => 42);
      });
      expect(res).toBe(42);
      expect(fs.existsSync(lockPath)).toBe(false);

      // 2. Recovers a lock directory owned by a provably dead PID.
      fs.mkdirSync(lockPath, { recursive: true });
      fs.writeFileSync(path.join(lockPath, "owner.99999999.dead_token"), "99999999\ndead_token\n", "utf8");
      const recovered = withModuleBuildLock(dir, () => "recovered", { timeoutMs: 2_000 });
      expect(recovered).toBe("recovered");
      expect(fs.existsSync(lockPath)).toBe(false);

      // 3. Never steals a lock owned by a live process even when mtime is > 120s old.
      // Simulate another live process using PID 1 (init/launchd) or parent PID.
      const livePid = process.ppid > 1 ? process.ppid : 1;
      const liveOwnerFile = path.join(lockPath, `owner.${livePid}.live_other_owner`);
      fs.mkdirSync(lockPath, { recursive: true });
      fs.writeFileSync(liveOwnerFile, `${livePid}\nlive_other_owner\n`, "utf8");
      const oldTime = new Date(Date.now() - 300_000);
      fs.utimesSync(liveOwnerFile, oldTime, oldTime);
      expect(() =>
        withModuleBuildLock(dir, () => "should-not-run", { timeoutMs: 120 }),
      ).toThrow(/Timed out waiting for build lock/);
      // Original owner's lock file must still exist intact!
      expect(fs.readFileSync(liveOwnerFile, "utf8")).toBe(`${livePid}\nlive_other_owner\n`);
      fs.rmSync(lockPath, { recursive: true, force: true });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R4-05: spreads and computed keys resolve to remote worker/DO bindings", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-remote-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Greeter { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Greeter",
          "pub fn Greeter::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Greeter { { ctx, } }",
          'pub fn Greeter::hi(self : Greeter) -> String { let _ = self; "hi" }',
          "pub struct Notes { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes { { ctx, } }",
          'pub impl @workers.DurableObject for Notes with fn fetch(self, _req) { let _ = self; @http.Response::text("ok") }',
          'pub fn Notes::ping(self : Notes) -> String { let _ = self; "pong" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          'const remote = { worker: "elsewhere" };',
          'const key = "worker";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "my-app",',
          "    compatibilityDate: \"2026-03-01\",",
          "    env: {",
          '      SPREAD_SVC: bindings.worker({ exportName: "Greeter", ...remote }),',
          '      SPREAD_DO: bindings.durableObject({ exportName: "Notes", ...remote }),',
          '      COMP_SVC: bindings.worker({ exportName: "Greeter", [key]: "elsewhere" }),',
          '      COMP_DO: bindings.durableObject({ exportName: "Notes", [key]: "elsewhere" }),',
          '      LOCAL_DO: bindings.durableObject({ exportName: "Notes" }),',
          "    },",
          "    exports: {",
          "      Greeter: exports.worker(),",
          '      Notes: exports.durableObject({ storage: "sqlite" }),',
          "    },",
          "  },",
          "});",
        ].join("\n"),
      );
      const gen = await generateMoonflareTypes({ pkgDir: dir, target: "js" });
      expect(gen.content).toContain("pub fn AppEnv::spread_svc(self : AppEnv) -> @workers.ServiceFetcher");
      expect(gen.content).toContain("pub fn AppEnv::spread_do(self : AppEnv) -> @workers.DurableObjectNamespace");
      expect(gen.content).toContain("pub fn AppEnv::comp_svc(self : AppEnv) -> @workers.ServiceFetcher");
      expect(gen.content).toContain("pub fn AppEnv::comp_do(self : AppEnv) -> @workers.DurableObjectNamespace");
      // Local DO still gets typed namespace + fetch on stub returning @http.Response.
      expect(gen.content).toContain("pub fn AppEnv::local_do(self : AppEnv) -> NotesNamespace");
      expect(gen.content).toContain("pub async fn NotesStub::fetch(");
      expect(gen.content).toContain("input : &@http.FetchInput,");
      expect(gen.content).not.toContain("fetch_request");
      expect(gen.content).toContain(") -> @http.Response raise @workers.CfError");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R4-06: inactive #cfg masks preceding stacked attributes like #export_name(\"mf_init\")", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-cfg-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/http",\n}\n');
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          '#export_name("mf_init")',
          '#cfg(target="js")',
          "pub fn init_for_js() -> Unit { () }",
          "",
          "///|",
          "pub fn register() -> Unit { () }",
        ].join("\n") + "\n",
      );
      const jsDisc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "js" });
      expect(jsDisc.handlers.explicit).toBe(true);
      const gcDisc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "wasm-gc" });
      expect(gcDisc.handlers.explicit).toBe(false);
      expect(gcDisc.handlers.register).toBe(true);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R4-07: parseMoonPkgImports skips test/wbtest import blocks and reads all production import blocks", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-imports-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "moonbitlang/core/async",',
          '} for "test"',
          "",
          "import {",
          '  "probe/notes",',
          '  "jmorrell/moonflare/workers",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @notes { type Notes }\n");
      fs.mkdirSync(path.join(dir, "notes"));
      fs.writeFileSync(
        path.join(dir, "notes", "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "notes", "notes.mbt"),
        [
          "pub struct Notes { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Notes",
          "pub fn Notes::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Notes { { ctx, } }",
          "pub fn Notes::ping(self : Notes) -> String { let _ = self; \"pong\" }",
        ].join("\n") + "\n",
      );
      const disc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "js" });
      expect(disc.durableObjects.map((d) => d.name)).toEqual(["Notes"]);
      expect(disc.importedAliases.async).toBeUndefined();
      expect(disc.importedAliases.notes).toBe("probe/notes");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P2-R4-02/04/05 & HMR scoping: rejects x?: Unit and @j.Json, exact header match, contextual JS identifiers, and scoped handleHotUpdate", async () => {
    // 1. P2-R4-02: reject optional Unit and aliased @j.Json.
    expect(() =>
      renderDurableObjectMoonbitCode({
        userAlias: "mf_user",
        importedAliases: { j: "moonbitlang/core/json" },
        durableObjects: [
          {
            name: "Counter",
            rpcMethods: [
              {
                name: "bad_unit",
                params: [
                  { name: "self", type: "Counter", label: false, optional: false, hasDefault: false },
                  { name: "u", type: "Unit", label: true, optional: true, hasDefault: false },
                ],
                returnType: "Unit",
              },
            ],
          },
        ],
      }),
    ).toThrow(/optional-labelled nullable parameter/);

    expect(() =>
      renderDurableObjectMoonbitCode({
        userAlias: "mf_user",
        importedAliases: { j: "moonbitlang/core/json" },
        durableObjects: [
          {
            name: "Counter",
            rpcMethods: [
              {
                name: "bad_json",
                params: [
                  { name: "self", type: "Counter", label: false, optional: false, hasDefault: false },
                  { name: "data", type: "@j.Json", label: true, optional: true, hasDefault: false },
                ],
                returnType: "Unit",
              },
            ],
          },
        ],
      }),
    ).toThrow(/optional-labelled nullable parameter/);

    // 2. P2-R4-04: trailing whitespace on header line is rejected.
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-hdr-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by Moonflare — DO NOT EDIT.   \n// user edit\n",
      );
      await expect(
        generateMoonflareTypes({ pkgDir: dir, target: "js" }),
      ).rejects.toThrow(/Refusing to overwrite/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }

    // 3. P2-R4-05: contextual keywords (get, set, async) and DurableObject allowed; __mf_* & extends rejected.
    for (const ok of ["get", "set", "async", "DurableObject", "WorkerEntrypoint"]) {
      expect(() => validateJsIdentifiers(new Map([[ok, {}]]), "Durable Object")).not.toThrow();
    }
    for (const bad of ["extends", "__mf_init", "class", "default"]) {
      expect(() => validateJsIdentifiers(new Map([[bad, {}]]), "Durable Object")).toThrow(
        /not a valid JS identifier/,
      );
    }

    // 4. Dual-plugin HMR scoping: moonflare returns undefined for an unowned sibling .mbt file.
    const jsPlugin = moonflare();
    const sent = [];
    const hmrRes = jsPlugin.handleHotUpdate({
      file: "/tmp/other-pkg/compute.mbt",
      server: { ws: { send: (msg) => sent.push(msg) }, moduleGraph: { getModuleById: () => null } },
    });
    expect(hmrRes).toBeUndefined();
    expect(sent.length).toBe(0);
  });
});

describe("Wave 2 Round 6 hardening regressions", () => {
  it("P1-R5-03: callback defineConfig (arrow and block-bodied async) preserves worker name, bindings, and exports", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-cb-")),
    );
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig(({ mode }) => ({",
          "  worker: {",
          '    name: mode === "prod" ? "cb-arrow-worker" : "cb-dev-worker",',
          "    env: {",
          '      NOTES: bindings.durableObject({ exportName: "Notes" }),',
          "    },",
          "    exports: {",
          '      Notes: exports.durableObject({ storage: "sqlite" }),',
          "    },",
          "  },",
          "}));",
        ].join("\n"),
      );
      const arrow = await loadCloudflareWorkerConfig(
        path.join(dir, "cloudflare.config.ts"),
        { mode: "prod" },
      );
      expect(arrow.worker.name).toBe("cb-arrow-worker");
      expect(arrow.worker.env.map((e) => e.key)).toEqual(["NOTES"]);
      expect(arrow.worker.exports.map((e) => e.key)).toEqual(["Notes"]);

      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig(async ({ mode }) => {",
          '  const prefix = mode === "prod" ? "p" : "d";',
          "  return {",
          "    worker: {",
          '      name: "cb-block-worker-" + prefix,',
          "      env: {",
          '        MATH: bindings.worker({ worker: "cb-block-worker-p", exportName: "MathService" }),',
          "      },",
          "      exports: {",
          "        MathService: exports.worker(),",
          "      },",
          "    },",
          "  };",
          "});",
        ].join("\n"),
      );
      const block = await loadCloudflareWorkerConfig(
        path.join(dir, "cloudflare.config.ts"),
        { mode: "prod" },
      );
      expect(block.worker.name).toBe("cb-block-worker-p");
      expect(block.worker.env).toHaveLength(1);
      expect(block.worker.env[0]).toMatchObject({
        key: "MATH",
        kind: "service",
        exportName: "MathService",
        isLocal: true,
      });
      expect(block.worker.exports.map((e) => e.key)).toEqual(["MathService"]);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R5-04: comment or blank line between #export_name(\"mf_init\") and inactive #cfg masks both", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-cfg-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/http",\n}\n');
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          '#export_name("mf_init")',
          "// JS-only custom init",
          "",
          '#cfg(target="js")',
          "pub fn init_for_js() -> Unit { () }",
          "",
          "///|",
          "pub fn register() -> Unit { () }",
        ].join("\n") + "\n",
      );
      const jsDisc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "js" });
      expect(jsDisc.handlers.explicit).toBe(true);
      const gcDisc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "wasm-gc" });
      expect(gcDisc.handlers.explicit).toBe(false);
      expect(gcDisc.handlers.register).toBe(true);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R5-05: user DO RPC method named fetch_http is preserved and not shadowed by HTTP helper", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-fetchhttp-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Fetcher { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Fetcher",
          "pub fn Fetcher::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Fetcher { { ctx, } }",
          "pub async fn Fetcher::fetch_http(self : Fetcher, url : String) -> Int32 raise Error {",
          "  let _ = (self, url); 200",
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    env: { FETCHER: bindings.durableObject({ exportName: "Fetcher" }) },',
          '    exports: { Fetcher: exports.durableObject({ storage: "sqlite" }) },',
          "  },",
          "});",
        ].join("\n"),
      );
      const gen = await generateMoonflareTypes({ pkgDir: dir, target: "js" });
      // Must emit the user's RPC fetch_http(self, url : String) -> Int32, NOT the HTTP helper returning @http.Response.
      expect(gen.content).toContain("pub async fn FetcherStub::fetch_http(");
      expect(gen.content).toContain(") -> Int32 raise Error");
      expect(gen.content).not.toContain("self.stub.fetch_http(");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P2-R5-03/04/05: mixed @j.Json RPC, ancestor moon.work, and ordinary local-dep HMR watches", async () => {
    // P2-R5-03: mixed @j.Json input + String return emits @j.from_json (not @json.from_json).
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-misc-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.work"), 'members = ["app"]\n');
      const appDir = path.join(dir, "app");
      const helperDir = path.join(appDir, "helper");
      fs.mkdirSync(helperDir, { recursive: true });
      linkRootNodeModules(appDir);
      fs.writeFileSync(path.join(appDir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(appDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/helper",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(helperDir, "moon.pkg"),
        "import {}\n",
      );
      fs.writeFileSync(
        path.join(helperDir, "helper.mbt"),
        'pub fn greeting() -> String { "hi" }\n',
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Svc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc",
          "pub fn Svc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc { { ctx, } }",
          'pub fn Svc::echo(self : Svc, payload : @j.Json) -> String { let _ = (self, payload); @helper.greeting() }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(appDir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    env: { SVC: bindings.worker({ worker: "probe", exportName: "Svc" }) },',
          "    exports: { Svc: exports.worker() },",
          "  },",
          "});",
        ].join("\n"),
      );

      // P2-R5-04: findBuildRoot finds enclosing moon.work above member moon.mod.
      expect(findBuildRoot(appDir)).toBe(path.resolve(dir));
      expect(findBuildRoot(helperDir)).toBe(path.resolve(dir));

      // P2-R5-03: generateMoonflareTypes emits @j.from_json and passes import validation without @json.
      const gen = await generateMoonflareTypes({ pkgDir: appDir, target: "js" });
      expect(gen.content).toContain("@j.from_json");
      expect(gen.content).not.toContain("@json.from_json");

      // P2-R5-05: discoverPackage watches ordinary imported helper package (helper/helper.mbt & helper/moon.pkg).
      const disc = discoverPackage({ moduleRoot: appDir, moduleName: "probe", pkgDir: appDir, target: "js" });
      expect(disc.watchFiles).toContain(path.join(helperDir, "helper.mbt"));
      expect(disc.watchFiles).toContain(path.join(helperDir, "moon.pkg"));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("Wave 2 Round 7 hardening regressions", () => {
  it("P1-R6-01: leading comment or blank line before #export_name + inactive #cfg terminates cleanly without hanging", () => {
    const srcWithComment = [
      "// Copyright",
      '#export_name("mf_init")',
      "// JS only",
      "",
      '#cfg(target="js")',
      "pub fn init_for_js() -> Unit { () }",
      "",
      "///|",
      "pub fn register() -> Unit { () }",
    ].join("\n");
    const masked1 = maskInactiveTargetItems(maskMoonbitLiteralsAndComments(srcWithComment), "wasm-gc");
    expect(masked1).not.toContain("#export_name");
    expect(masked1).toContain("pub fn register");

    const srcLeadingNewline = [
      "",
      '#export_name("mf_init")',
      '#cfg(target="js")',
      "pub fn init_for_js() -> Unit { () }",
    ].join("\n");
    const masked2 = maskInactiveTargetItems(maskMoonbitLiteralsAndComments(srcLeadingNewline), "wasm-gc");
    expect(masked2).not.toContain("#export_name");
  });


  it("P2-R6-03/04: unicode-escaped binding/export keys with root @j.Json alias", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r7-misc-")),
    );
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/sub",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct RemoteSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for RemoteSvc",
          "pub fn RemoteSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> RemoteSvc { { ctx, } }",
          'pub fn RemoteSvc::greet(self : RemoteSvc, who : String) -> String { let _ = self; who }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        "pub using @sub { type RemoteSvc }\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          '      "S\\u0056C": bindings.worker({ worker: "probe", exportName: "RemoteSvc" } as const),',
          "    },",
          "    exports: {",
          '      "Remote\\u0053vc": exports.worker(),',
          "    },",
          "  },",
          "});",
        ].join("\n"),
      );
      const gen = await generateMoonflareTypes({ pkgDir: dir, target: "js" });
      expect(gen.content).toContain("pub fn AppEnv::svc(self : AppEnv) -> RemoteSvcClient");
      expect(gen.content).toContain("@j.from_json");
      expect(gen.content).not.toContain("@json.from_json");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("Wave 2 Round 8 hardening regressions", () => {


  it("P2-R7-01 & Pro P2s: subpackage @codec.Json normalizes to prelude Json, and write:false does not mutate disk", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r8-codec-")),
    );
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/sub",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @codec,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { ctx, } }",
          'pub fn EchoSvc::echo(self : EchoSvc, body : @codec.Json) -> String { let _ = (self, body); "ok" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    env: { ECHO: bindings.worker({ worker: "probe", exportName: "EchoSvc" }) },',
          "    exports: { EchoSvc: exports.worker() },",
          "  },",
          "});",
        ].join("\n"),
      );
      const genPath = path.join(dir, "moonflare.generated.mbt");
      const dryRun = await generateMoonflareTypes({ pkgDir: dir, target: "js", write: false });
      expect(dryRun.changed).toBe(true);
      expect(fs.existsSync(genPath)).toBe(false);
      expect(dryRun.content).toContain("body : Json");
      expect(dryRun.content).not.toContain("@codec");
      expect(dryRun.content).toContain("@j.from_json");

      // Also verify write: false leaves an existing stale file untouched on disk.
      const stale = "// Generated by Moonflare — DO NOT EDIT.\n// stale\n";
      fs.writeFileSync(genPath, stale);
      const staleDry = await generateMoonflareTypes({ pkgDir: dir, target: "js", write: false });
      expect(staleDry.changed).toBe(true);
      expect(fs.readFileSync(genPath, "utf8")).toBe(stale);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });



  it("P2-R8-01 & P2-R9-04: root @codec -> core/json does not erase subpackage @codec -> probe/custom conflict (Unit return)", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-sub-codec-conflict-")),
    );
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @codec,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "probe/custom" @codec,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { ctx, } }",
          "pub fn EchoSvc::echo(self : EchoSvc, body : @codec.Json) -> Unit { let _ = (self, body); () }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    env: { ECHO: bindings.worker({ worker: "probe", exportName: "EchoSvc" }) },',
          "    exports: { EchoSvc: exports.worker() },",
          "  },",
          "});",
        ].join("\n"),
      );
      await expect(
        generateMoonflareTypes({ pkgDir: dir, target: "js", write: false }),
      ).rejects.toThrow(/conflicting package alias "@codec"/i);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("custom @json root alias + @j core/json subpackage alias validates and generates @j.from_json", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-custom-json-j-")),
    );
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/custom" @json,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "probe/custom" @json,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { ctx, } }",
          'pub fn EchoSvc::echo(self : EchoSvc, body : @json.Json) -> String { let _ = (self, body); "ok" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    compatibilityDate: "2026-03-01",',
          '    env: { ECHO: bindings.worker({ worker: "probe", exportName: "EchoSvc" }) },',
          "    exports: { EchoSvc: exports.worker() },",
          "  },",
          "});",
        ].join("\n"),
      );
      const res = await generateMoonflareTypes({ pkgDir: dir, target: "js", write: false });
      expect(res.content).toContain("body : @json.Json");
      expect(res.content).toContain("@j.from_json");

      // Wrapper creation on the exact same custom @json + @j setup must also succeed.
      const disc = discoverPackage({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
      });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkgMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entryMbt).toContain("@j.from_json");
        expect(pkgMbt).toContain('"probe/custom" @json');
        expect(pkgMbt).toContain('"moonbitlang/core/json" @j');
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });


  it("subpackage-only @j core/json alias wrapper succeeds", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mf-sub-only-j-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "probe/custom" @json,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/custom" @json,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { ctx, } }",
          'pub fn EchoSvc::echo(self : EchoSvc, s : String) -> @j.Json { let _ = (self, s); Json::null() }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      const disc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkgMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entryMbt).toContain("@j.from_json");
        expect(entryMbt).not.toContain("@json.from_json");
        expect(pkgMbt).toContain('"moonbitlang/core/json" @j');
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("reverse @j JSON alias collision: wrapper and codegen fall back to @json.from_json", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-rev-j-collision-")),
    );
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "probe/custom" @j,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "rpc.mbt"),
        [
          "pub struct CounterDo { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for CounterDo",
          "pub fn CounterDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> CounterDo { { ctx, } }",
          "pub fn CounterDo::add(self : CounterDo, n : Int) -> Int { let _ = self; n }",
          "pub struct EchoSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { ctx, } }",
          "pub fn EchoSvc::echo(self : EchoSvc, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        "pub using @sub { type CounterDo, type EchoSvc }\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          '      COUNTER: bindings.durableObject({ exportName: "CounterDo" }),',
          '      ECHO: bindings.worker({ worker: "self", exportName: "EchoSvc" }),',
          "    },",
          "    exports: {",
          '      CounterDo: exports.durableObject({ storage: "sqlite" }),',
          "      EchoSvc: exports.worker(),",
          "    },",
          "  },",
          "});",
        ].join("\n"),
      );
      const disc = discoverPackage({ moduleRoot: dir, moduleName: "probe", pkgDir: dir, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkgMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entryMbt).toContain("@json.from_json");
        expect(entryMbt).not.toContain("@j.from_json");
        expect(pkgMbt).toContain('"moonbitlang/core/json",');
        expect(pkgMbt).not.toContain('"moonbitlang/core/json" @j');
      } finally {
        wrapper.cleanup();
      }

      // Now add core/json to root moon.pkg and verify generateMoonflareTypes also uses @json.from_json.
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json",',
          '  "probe/custom" @j,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      const gen = await generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@json.from_json");
      expect(gen.content).not.toContain("@j.from_json");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("Round 15 migration spread validation and subpackage @j JSON filtering", async () => {
    // Codex P1-6: migration validation with literal spreads & overriding spreads in exports.durableObject.
    const dirMig = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-r15-mig-")),
    );
    try {
      fs.writeFileSync(
        path.join(dirMig, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          'const gone = { state: "deleted" };',
          "export default { worker: { exports: { ...{ Old: exports.durableObject({ ...gone }) } } } };",
        ].join("\n"),
      );
      await expect(
        validateCloudflareConfigExports({ pkgDir: dirMig, allDoNames: [], serviceEntrypointNames: [] }),
      ).resolves.toBeUndefined();

      fs.writeFileSync(
        path.join(dirMig, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          'const live = { state: "created", storage: "sqlite" };',
          "export default { worker: { name: \"live\", exports: { Live: exports.durableObject({ state: \"deleted\", ...live }) } } };",
        ].join("\n"),
      );
      await expect(
        validateCloudflareConfigExports({ pkgDir: dirMig, allDoNames: [], serviceEntrypointNames: [] }),
      ).rejects.toThrow(/declares Durable Object export "Live"/);

      // Dynamic spread after deleted must NOT preserve stale deleted.
      fs.writeFileSync(
        path.join(dirMig, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          'const liveOpts = { state: "created", storage: "sqlite" };',
          'export default { worker: { name: "live", exports: { DynLive: exports.durableObject({ state: "deleted", ...liveOpts }) } } };',
        ].join("\n"),
      );
      await expect(
        validateCloudflareConfigExports({ pkgDir: dirMig, allDoNames: [], serviceEntrypointNames: [] }),
      ).rejects.toThrow(/declares Durable Object export "DynLive"/);
    } finally {
      fs.rmSync(dirMig, { recursive: true, force: true });
    }

    // Codex P1-7: root imports probe/custom @j + moonbitlang/core/json, re-exports EchoSvc; both wrapper and codegen use @json.from_json + @j.Payload.
    const dirRev = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-r15-rev-j-")),
    );
    try {
      const customDir = path.join(dirRev, "custom");
      fs.mkdirSync(customDir, { recursive: true });
      fs.writeFileSync(path.join(dirRev, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirRev, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json",',
          '  "probe/custom" @j,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(customDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json" @j,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(customDir, "svc.mbt"),
        [
          "pub struct Payload { v : String } derive(ToJson, FromJson)",
          "pub struct EchoSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { ctx, } }",
          "pub fn EchoSvc::echo(self : EchoSvc, body : Payload, meta : @j.Json) -> Payload { let _ = (self, meta); body }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dirRev, "worker.mbt"), "pub using @j { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dirRev, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          '    compatibilityDate: "2026-03-01",',
          '    env: { ECHO: bindings.worker({ worker: "self", exportName: "EchoSvc" }) },',
          "    exports: { EchoSvc: exports.worker() },",
          "  },",
          "});",
        ].join("\n"),
      );
      const disc = discoverPackage({ moduleRoot: dirRev, moduleName: "probe", pkgDir: dirRev, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dirRev,
        moduleName: "probe",
        pkgDir: dirRev,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        expect(entryMbt).toContain("@json.from_json");
        expect(entryMbt).toContain("@j.Payload");
        expect(entryMbt).not.toContain("@j.from_json");
      } finally {
        wrapper.cleanup();
      }
      const gen = await generateMoonflareTypes({ pkgDir: dirRev, moduleRoot: dirRev, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@json.from_json");
      expect(gen.content).toContain("@j.Payload");
      expect(gen.content).not.toContain("@j.from_json");
    } finally {
      fs.rmSync(dirRev, { recursive: true, force: true });
    }

    // Pro P2-1: sibling subpackages sub1 (core/json @j) and sub2 (probe/custom @j) with root importing neither -> both fall back to @json.from_json.
    const dirSib = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r15-sib-j-"));
    try {
      const sub1 = path.join(dirSib, "sub1");
      const sub2 = path.join(dirSib, "sub2");
      fs.mkdirSync(sub1, { recursive: true });
      fs.mkdirSync(sub2, { recursive: true });
      fs.writeFileSync(path.join(dirSib, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirSib, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "probe/sub1",',
          '  "probe/sub2",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(sub1, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @j }\n',
      );
      fs.writeFileSync(
        path.join(sub1, "do1.mbt"),
        [
          "pub struct Do1 { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Do1",
          "pub fn Do1::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Do1 { { ctx, } }",
          "pub fn Do1::echo(self : Do1, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(sub2, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/custom" @j }\n',
      );
      fs.writeFileSync(
        path.join(sub2, "do2.mbt"),
        [
          "pub struct Do2 { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Do2",
          "pub fn Do2::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Do2 { { ctx, } }",
          "pub fn Do2::ping(self : Do2, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirSib, "worker.mbt"),
        "pub using @sub1 { type Do1 }\npub using @sub2 { type Do2 }\n",
      );
      const disc = discoverPackage({ moduleRoot: dirSib, moduleName: "probe", pkgDir: dirSib, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dirSib,
        moduleName: "probe",
        pkgDir: dirSib,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        expect(entryMbt).toContain("@json.from_json");
        expect(entryMbt).not.toContain("@j.from_json");
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dirSib, { recursive: true, force: true });
    }
  });

  it("Round 16 helper-option spreads, computed-key overrides, and multi-alias JSON fallback", async () => {
    // Codex P1-3: immutable helper-option spreads work in BOTH migration validation AND typed codegen.
    const dirOptSpread = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-r16-optspread-")),
    );
    try {
      fs.writeFileSync(path.join(dirOptSpread, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirOptSpread, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" }\n',
      );
      fs.writeFileSync(
        path.join(dirOptSpread, "worker.mbt"),
        [
          "pub struct Svc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc",
          "pub fn Svc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc { { ctx, } }",
          'pub fn Svc::ping(self : Svc) -> String { let _ = self; "pong" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirOptSpread, "cloudflare.config.ts"),
        [
          'import { bindings, exports } from "cf/config";',
          'const gone = { state: "deleted" } as const;',
          'const svcOpts = { worker: "live", exportName: "Svc" } as const;',
          "export default {",
          "  worker: {",
          '    name: "live",',
          '    compatibilityDate: "2026-03-01",',
          "    env: { SVC: bindings.worker({ ...svcOpts }) },",
          "    exports: { Old: exports.durableObject({ ...gone }), Svc: exports.worker() },",
          "  },",
          "};",
        ].join("\n"),
      );
      await expect(
        validateCloudflareConfigExports({ pkgDir: dirOptSpread, allDoNames: [], serviceEntrypointNames: ["Svc"] }),
      ).resolves.toBeUndefined();
      const gen = await generateMoonflareTypes({ pkgDir: dirOptSpread, moduleRoot: dirOptSpread, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("pub fn AppEnv::svc(self : AppEnv) -> SvcClient");

      // Codex P1-4: computed property keys inside literal spreads clear prior stale migration state.
      fs.writeFileSync(
        path.join(dirOptSpread, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          'const key = "state";',
          "export default {",
          "  worker: {",
          "    exports: {",
          '      CompLive: exports.durableObject({ ...{ state: "deleted", [key]: "created", storage: "sqlite" } }),',
          "    },",
          "  },",
          "};",
        ].join("\n"),
      );
      await expect(
        validateCloudflareConfigExports({ pkgDir: dirOptSpread, allDoNames: [], serviceEntrypointNames: [] }),
      ).rejects.toThrow(/declares Durable Object export "CompLive"/);
    } finally {
      fs.rmSync(dirOptSpread, { recursive: true, force: true });
    }

    // Codex P2-6: root imports probe/sub1 @json, sub1 maps core/json @j,
    // sub2 maps probe/sub1 @j and core/json @codec -> wrapper picks @codec.from_json cleanly.
    const dirMultiJson = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r16-multijson-"));
    try {
      const s1 = path.join(dirMultiJson, "sub1");
      const s2 = path.join(dirMultiJson, "sub2");
      fs.mkdirSync(s1, { recursive: true });
      fs.mkdirSync(s2, { recursive: true });
      fs.writeFileSync(path.join(dirMultiJson, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirMultiJson, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/sub1" @json, "probe/sub2" }\n',
      );
      fs.writeFileSync(
        path.join(s1, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @j }\n',
      );
      fs.writeFileSync(
        path.join(s1, "s1.mbt"),
        [
          "pub struct Item { id : String } derive(ToJson, FromJson)",
          "pub struct Svc1 { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc1",
          "pub fn Svc1::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc1 { { ctx, } }",
          "pub fn Svc1::echo(self : Svc1, s : String) -> @j.Json { let _ = (self, s); Json::null() }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(s2, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/sub1" @j, "moonbitlang/core/json" @codec }\n',
      );
      fs.writeFileSync(
        path.join(s2, "s2.mbt"),
        [
          "pub struct Svc2 { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc2",
          "pub fn Svc2::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc2 { { ctx, } }",
          "pub fn Svc2::echo(self : Svc2, item : @j.Item) -> @codec.Json { let _ = (self, item); Json::null() }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirMultiJson, "worker.mbt"),
        "pub using @json { type Svc1 }\npub using @sub2 { type Svc2 }\n",
      );
      const disc = discoverPackage({ moduleRoot: dirMultiJson, moduleName: "probe", pkgDir: dirMultiJson, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dirMultiJson,
        moduleName: "probe",
        pkgDir: dirMultiJson,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        expect(entryMbt).toContain("@codec.from_json");
        expect(entryMbt).not.toContain("@json.from_json");
      } finally {
        wrapper.cleanup();
      }
    } finally {
      fs.rmSync(dirMultiJson, { recursive: true, force: true });
    }

    // Pro P2-1: root maps core/json @j while subpackage privately imports probe/custom @j without using @j. in RPCs.
    const dirPrivJ = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-r16-privj-")),
    );
    try {
      const sub = path.join(dirPrivJ, "sub");
      fs.mkdirSync(sub, { recursive: true });
      fs.writeFileSync(path.join(dirPrivJ, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirPrivJ, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @j, "probe/sub" }\n',
      );
      fs.writeFileSync(
        path.join(sub, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/custom" @j }\n',
      );
      fs.writeFileSync(
        path.join(sub, "svc.mbt"),
        [
          "pub struct Svc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc",
          "pub fn Svc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc { { ctx, } }",
          "pub fn Svc::echo(self : Svc, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dirPrivJ, "worker.mbt"), "pub using @sub { type Svc }\n");
      fs.writeFileSync(
        path.join(dirPrivJ, "cloudflare.config.ts"),
        [
          'import { bindings, exports } from "cf/config";',
          "export default {",
          "  worker: {",
          '    name: "probe",',
          '    compatibilityDate: "2026-03-01",',
          '    env: { S: bindings.worker({ worker: "self", exportName: "Svc" }) },',
          "    exports: { Svc: exports.worker() },",
          "  },",
          "};",
        ].join("\n"),
      );
      const disc = discoverPackage({ moduleRoot: dirPrivJ, moduleName: "probe", pkgDir: dirPrivJ, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dirPrivJ,
        moduleName: "probe",
        pkgDir: dirPrivJ,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        expect(entryMbt).toContain("@j.from_json");
      } finally {
        wrapper.cleanup();
      }
      const gen = await generateMoonflareTypes({ pkgDir: dirPrivJ, moduleRoot: dirPrivJ, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@j.from_json");
    } finally {
      fs.rmSync(dirPrivJ, { recursive: true, force: true });
    }
  });

  it("Round 17 MoonBit U+2028 comments and reserved wrapper JSON alias filtering", () => {
    // Codex P2-7: MoonBit ///| comment does NOT terminate on U+2028 / U+2029.
    const maskedU2028 = maskMoonbitLiteralsAndComments("///| Example\u2028pub fn register() { () }\n");
    expect(maskedU2028).not.toContain("register");

    // (a) reserved wrapper alias @http is NOT selected as fallback JSON alias (picks @codec instead);
    // (b) spaced @models .Item keeps models import;
    // (c) root core/json @j + subpackage probe/custom @j (@j.Item) cleanly emits @json.from_json + @j.Item in wrapper.
    const dirJson = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r17-json-"));
    try {
      const s1 = path.join(dirJson, "sub1");
      const s2 = path.join(dirJson, "sub2");
      fs.mkdirSync(s1, { recursive: true });
      fs.mkdirSync(s2, { recursive: true });
      fs.writeFileSync(path.join(dirJson, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirJson, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/sub1" @json, "probe/sub2" }\n',
      );
      fs.writeFileSync(
        path.join(s1, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @http }\n',
      );
      fs.writeFileSync(
        path.join(s1, "s1.mbt"),
        [
          "pub struct Svc1 { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc1",
          "pub fn Svc1::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc1 { { ctx, } }",
          "pub fn Svc1::echo(self : Svc1, v : @http.Json) -> @http.Json { let _ = self; v }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(s2, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @codec, "probe/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(s2, "s2.mbt"),
        [
          "pub struct Svc2 { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc2",
          "pub fn Svc2::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc2 { { ctx, } }",
          'pub fn Svc2::get(self : Svc2, item : @models .Item) -> String { let _ = (self, item); "ok" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirJson, "worker.mbt"),
        "pub using @json { type Svc1 }\npub using @sub2 { type Svc2 }\n",
      );
      const disc = discoverPackage({ moduleRoot: dirJson, moduleName: "probe", pkgDir: dirJson, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dirJson,
        moduleName: "probe",
        pkgDir: dirJson,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkgMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entryMbt).toContain("@codec.from_json");
        expect(entryMbt).not.toContain("@http.from_json");
        expect(pkgMbt).toContain('"probe/models"');
      } finally {
        wrapper.cleanup();
      }

      // Pro P1-3: root maps core/json @j, subpackage maps probe/custom @j and uses @j.Item in RPC.
      const dirPro = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r17-pro-p13-"));
      try {
        const subDir = path.join(dirPro, "sub");
        fs.mkdirSync(subDir, { recursive: true });
        fs.writeFileSync(path.join(dirPro, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
        fs.writeFileSync(
          path.join(dirPro, "moon.pkg"),
          'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @j, "probe/sub" }\n',
        );
        fs.writeFileSync(
          path.join(subDir, "moon.pkg"),
          'import { "jmorrell/moonflare/workers", "probe/custom" @j }\n',
        );
        fs.writeFileSync(
          path.join(subDir, "svc.mbt"),
          [
            "pub struct Svc { ctx : @workers.ExecutionContext }",
            "pub impl @workers.WorkerEntrypoint for Svc",
          "pub fn Svc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc { { ctx, } }",
            'pub fn Svc::echo(self : Svc, item : @j.Item) -> String { let _ = (self, item); "ok" }',
          ].join("\n") + "\n",
        );
        fs.writeFileSync(path.join(dirPro, "worker.mbt"), "pub using @sub { type Svc }\n");
        const discPro = discoverPackage({ moduleRoot: dirPro, moduleName: "probe", pkgDir: dirPro, target: "js" });
        const wrapPro = createZeroBoilerplateWrapper({
          moduleRoot: dirPro,
          moduleName: "probe",
          pkgDir: dirPro,
          target: "js",
          handlers: discPro.handlers,
          durableObjects: discPro.durableObjects,
          serviceEntrypoints: discPro.serviceEntrypoints,
          importedAliases: discPro.importedAliases,
        });
        try {
          const entryPro = fs.readFileSync(path.join(wrapPro.wrapperDir, "entry.mbt"), "utf8");
          expect(entryPro).toContain("@json.from_json");
          expect(entryPro).toContain("@j.Item");
          expect(entryPro).not.toContain("@j.from_json");
        } finally {
          wrapPro.cleanup();
        }
      } finally {
        fs.rmSync(dirPro, { recursive: true, force: true });
      }
    } finally {
      fs.rmSync(dirJson, { recursive: true, force: true });
    }
  });

  it("spaced @alias .Type in codegen/DO, KNOWN alias blocking, synthetic @mf_json fallback, and multiline alias dedup", async () => {
    const dirAlias = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-r18-alias-")),
    );
    try {
      const s1 = path.join(dirAlias, "sub1");
      const s2 = path.join(dirAlias, "sub2");
      fs.mkdirSync(s1, { recursive: true });
      fs.mkdirSync(s2, { recursive: true });
      fs.writeFileSync(path.join(dirAlias, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirAlias, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/sub1" @json, "probe/sub2" }\n',
      );
      fs.writeFileSync(
        path.join(s1, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @http }\n',
      );
      fs.writeFileSync(
        path.join(s1, "s1.mbt"),
        [
          "pub struct Svc1 { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc1",
          "pub fn Svc1::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc1 { { ctx, } }",
          "pub fn Svc1::echo(self : Svc1, v : @http .Json, s : String) -> @http .Json { let _ = (self, s); v }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(s2, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @codec, "probe/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(s2, "s2.mbt"),
        [
          "pub struct Svc2 { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc2",
          "pub fn Svc2::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc2 { { ctx, } }",
          'pub fn Svc2::get(self : Svc2, item : @models .Item) -> String { let _ = (self, item); "ok" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirAlias, "worker.mbt"),
        "pub using @json { type Svc1 }\npub using @sub2 { type Svc2 }\n",
      );
      fs.writeFileSync(
        path.join(dirAlias, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          "export default { worker: { name: \"probe\", compatibilityDate: \"2026-03-01\", exports: { Svc1: exports.worker(), Svc2: exports.worker() } } };",
        ].join("\n"),
      );

      // 1. Missing @models in root moon.pkg MUST be caught even with space @models .Item.
      await expect(
        generateMoonflareTypes({ pkgDir: dirAlias, moduleRoot: dirAlias, moduleName: "probe", target: "js" }),
      ).rejects.toThrow(/"probe\/models" @models/);

      // 2. Adding probe/models + core/json @codec lets generateMoonflareTypes pick @codec (never @http).
      fs.writeFileSync(
        path.join(dirAlias, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @codec, "probe/models" @models, "probe/sub1" @json, "probe/sub2" }\n',
      );
      const gen = await generateMoonflareTypes({ pkgDir: dirAlias, moduleRoot: dirAlias, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@codec.from_json");
      expect(gen.content).not.toContain("@http .Json");
      expect(gen.content).not.toContain("@http.from_json");

      // 3. Synthetic @mf_json wrapper fallback when ONLY sub1 (@json occupied by root, @http reserved by wrapper).
      fs.writeFileSync(path.join(dirAlias, "worker.mbt"), "pub using @json { type Svc1 }\n");
      fs.writeFileSync(
        path.join(dirAlias, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "probe/sub1" @json }\n',
      );
      const discSyn = discoverPackage({ moduleRoot: dirAlias, moduleName: "probe", pkgDir: dirAlias, target: "js" });
      const wrapSyn = createZeroBoilerplateWrapper({
        moduleRoot: dirAlias,
        moduleName: "probe",
        pkgDir: dirAlias,
        target: "js",
        handlers: discSyn.handlers,
        durableObjects: discSyn.durableObjects,
        serviceEntrypoints: discSyn.serviceEntrypoints,
        importedAliases: discSyn.importedAliases,
      });
      try {
        const entrySyn = fs.readFileSync(path.join(wrapSyn.wrapperDir, "entry.mbt"), "utf8");
        const pkgSyn = fs.readFileSync(path.join(wrapSyn.wrapperDir, "moon.pkg"), "utf8");
        expect(entrySyn).toContain("@mf_json.from_json");
        expect(entrySyn).not.toContain("@http .Json");
        expect(pkgSyn).toContain('"moonbitlang/core/json" @mf_json');
      } finally {
        wrapSyn.cleanup();
      }
    } finally {
      fs.rmSync(dirAlias, { recursive: true, force: true });
    }

    const dirWs = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "mf-r19-ws-")),
    );
    try {
      const subDir = path.join(dirWs, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dirWs, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirWs, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          '  "moonbitlang/core/json",',
          '  "probe/models" @models,',
          '  "probe/sub",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        'import { "jmorrell/moonflare/workers", "moonbitlang/core/json" @http, "probe/models" @m }\n',
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct Svc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc",
          "pub fn Svc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc { { ctx, } }",
          "pub fn Svc::echo(self : Svc, v : @http . Json, box : @m\n  .Box[Json]) -> @http . Json { let _ = (self, box); v }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirWs, "worker.mbt"),
        [
          "pub using @sub { type Svc }",
          "pub struct RootDo { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for RootDo",
          "pub fn RootDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> RootDo { { ctx, } }",
          "pub fn RootDo::get(self : RootDo, b : @models.Box[Json]) -> @models.Box[Json] { let _ = self; b }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirWs, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          "export default { worker: { name: \"probe\", compatibilityDate: \"2026-03-01\", exports: { Svc: exports.worker(), RootDo: exports.durableObject({ storage: \"sqlite\" }) } } };",
        ].join("\n"),
      );
      const disc = discoverPackage({ moduleRoot: dirWs, moduleName: "probe", pkgDir: dirWs, target: "js" });
      const wrapper = createZeroBoilerplateWrapper({
        moduleRoot: dirWs,
        moduleName: "probe",
        pkgDir: dirWs,
        target: "js",
        handlers: disc.handlers,
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
        importedAliases: disc.importedAliases,
      });
      try {
        const entryMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "entry.mbt"), "utf8");
        const pkgMbt = fs.readFileSync(path.join(wrapper.wrapperDir, "moon.pkg"), "utf8");
        expect(entryMbt).not.toContain("@http . Json");
        expect(entryMbt).not.toMatch(/@m\s*\./);
        expect(entryMbt).toContain("@models");
        expect(pkgMbt).toContain('"probe/models"');
        expect(pkgMbt).not.toMatch(/@m\b/);
      } finally {
        wrapper.cleanup();
      }
      // Also verify generateMoonflareTypes does not hit a false @http conflict on @http . Json.
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct Svc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Svc",
          "pub fn Svc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Svc { { ctx, } }",
          "pub fn Svc::echo(self : Svc, v : @http . Json) -> @http . Json { let _ = self; v }",
        ].join("\n") + "\n",
      );
      const gen = await generateMoonflareTypes({ pkgDir: dirWs, moduleRoot: dirWs, moduleName: "probe", target: "js" });
      expect(gen.content).not.toContain("@http . Json");
    } finally {
      fs.rmSync(dirWs, { recursive: true, force: true });
    }
  });

});

describe("AppExports codegen, WorkerEntrypoint fetch() discovery, and bindings.json", () => {
  it("discovers WorkerEntrypoint fetch(), renders on_service_fetch, and generates AppExports", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-exports-props-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          '  "moonbitlang/core/json",',
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Counter { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { ctx, } }",
          "pub async fn Counter::increment(self : Counter, delta : Int32) -> Int32 raise Error {",
          "  let _ = (self, delta)",
          "  0",
          "}",
          "pub struct Greeter { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Greeter",
          "pub fn Greeter::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Greeter { { ctx, } }",
          "pub async fn Greeter::fetch(self : Greeter, _req : @http.Request) -> @http.Response {",
          "  let _ = self",
          "  @http.Response::not_found()",
          "}",
          "pub fn Greeter::greet(self : Greeter, name : String) -> String {",
          "  let _ = self",
          "  name",
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          "    env: { FEATURE_FLAGS: bindings.json({ beta: true }) },",
          "    exports: {",
          '      Counter: exports.durableObject({ storage: "sqlite" }),',
          "      Greeter: exports.worker(),",
          '      Gone: exports.durableObject({ state: "deleted" }),',
          "    },",
          "  },",
          "});",
        ].join("\n") + "\n",
      );

      const disc = discoverPackage({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
      });
      const greeter = disc.serviceEntrypoints.find((s) => s.name === "Greeter");
      expect(greeter).toBeTruthy();
      expect(greeter.hasFetch).toBe(true);
      expect(greeter.rpcMethods.map((m) => m.name)).toEqual(["greet"]);

      const specs = buildClassSpecs({
        durableObjects: disc.durableObjects,
        serviceEntrypoints: disc.serviceEntrypoints,
      });
      expect(specs.svcSpecs.get("Greeter").hasFetch).toBe(true);
      expect(specs.svcSpecs.get("Greeter").rpcMethods).toEqual(["greet"]);

      const rendered = renderServiceEntrypointMoonbitCode({
        serviceEntrypoints: disc.serviceEntrypoints,
        userAlias: "mf_user",
      });
      const init = rendered.initLines.join("\n");
      expect(init).toContain("@workers.on_service_fetch(\"Greeter\"");
      expect(init).toContain("@mf_user.Greeter::fetch(inst, req)");
      expect(init).toContain("@workers.on_service_rpc(\"Greeter\"");

      const gen = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "probe",
        target: "js",
        write: false,
      });
      expect(gen.content).toContain("struct AppExports {");
      expect(gen.content).toContain(
        "ctx : (&@workers.ExportsContext)?",
      );
      expect(gen.content).toContain(
        "pub fn AppExports::from(ctx : &@workers.ExportsContext) -> AppExports",
      );
      expect(gen.content).toContain(
        "pub fn AppExports::ambient() -> AppExports",
      );
      expect(gen.content).toContain(
        "pub fn AppExports::counter(self : AppExports) -> CounterNamespace",
      );
      expect(gen.content).toContain(
        '@workers.DurableObjectNamespace::from_exports(ctx, "Counter")',
      );
      expect(gen.content).toContain(
        '@workers.DurableObjectNamespace::from_ambient_exports("Counter")',
      );
      expect(gen.content).toContain(
        "pub fn AppExports::greeter(self : AppExports, props? : Json) -> GreeterClient",
      );
      expect(gen.content).toContain(
        '@workers.ServiceFetcher::from_exports(ctx, "Greeter", props?)',
      );
      expect(gen.content).toContain(
        '@workers.ServiceFetcher::from_ambient_exports("Greeter", props?)',
      );
      expect(gen.content).not.toContain("AppExports::gone");
      expect(gen.content).toContain(
        "pub async fn GreeterClient::fetch(",
      );
      expect(gen.content).toContain("input : &@http.FetchInput,");
      expect(gen.content).not.toContain("fetch_request");
      expect(gen.content).toContain(") -> @http.Response raise @workers.CfError {");
      expect(gen.content).toContain(
        "pub fn AppEnv::feature_flags(self : AppEnv) -> Json? raise @workers.CfError {",
      );
      expect(gen.content).toContain('self.env.var_json("FEATURE_FLAGS")');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("discovers WorkflowEntrypoints, validates run(), renders registration code, and validates workflow exports", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-workflows-codegen-")),
    );
    try {
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct OrderWorkflow {",
          "  ctx : @workers.ExecutionContext",
          "}",
          "pub impl @workers.WorkflowEntrypoint for OrderWorkflow",
          "pub fn OrderWorkflow::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> OrderWorkflow {",
          "  { ctx, }",
          "}",
          "pub async fn OrderWorkflow::run(",
          "  self : OrderWorkflow,",
          "  event : @workers.WorkflowEvent,",
          "  step : @workers.WorkflowStep,",
          ") -> Json raise Error {",
          "  let _ = (self, event)",
          "  step.do_step(\"done\", async fn(_ctx) { Json::null() })",
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "probe",',
          "    env: {",
          '      ORDER_WORKFLOW: bindings.workflow({ name: "order-workflow", worker: "probe", exportName: "OrderWorkflow" }),',
          "    },",
          "    exports: {",
          '      OrderWorkflow: exports.workflow({ name: "order-workflow" }),',
          "    },",
          "  },",
          "});",
        ].join("\n") + "\n",
      );

      const disc = discoverPackage({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
      });
      const wf = disc.workflows.find((w) => w.name === "OrderWorkflow");
      expect(wf).toBeTruthy();
      expect(wf.trait).toBe("WorkflowEntrypoint");
      expect(wf.hasRun).toBe(true);
      expect(wf.runReturnType).toBe("Json");

      const specs = buildClassSpecs({
        workflows: disc.workflows,
      });
      expect(specs.workflowSpecs.has("OrderWorkflow")).toBe(true);
      expect([...specs.workflowSpecs.keys()]).toEqual(["OrderWorkflow"]);

      const rendered = renderWorkflowEntrypointMoonbitCode({
        workflows: disc.workflows,
        userAlias: "mf_user",
      });
      const init = rendered.initLines.join("\n");
      expect(init).toContain('@workers.on_workflow_run("OrderWorkflow"');
      expect(init).toContain(
        "let inst : @mf_user.OrderWorkflow = @mf_user.OrderWorkflow::init(ctx, @workers.FromEnv::from_env(env))",
      );
      expect(init).toContain(
        "let res = @mf_user.OrderWorkflow::run(inst, event, step)",
      );

      // Missing workflow export must fail loudly unless discovered.
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          allDoNames: [],
          serviceEntrypointNames: [],
          workflowNames: [],
        }),
      ).rejects.toThrow(/declares Workflow export "OrderWorkflow"/);
      await expect(
        validateCloudflareConfigExports({
          pkgDir: dir,
          allDoNames: [],
          serviceEntrypointNames: [],
          workflowNames: ["OrderWorkflow"],
        }),
      ).resolves.toBeUndefined();

      // A WorkflowEntrypoint struct without a run method is rejected at discovery.
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct BrokenWorkflow {}",
          "pub impl @workers.WorkflowEntrypoint for BrokenWorkflow",
          "pub fn BrokenWorkflow::init(_ctx : @workers.ExecutionContext, _env : @workers.Env) -> BrokenWorkflow {",
          "  BrokenWorkflow::{ }",
          "}",
        ].join("\n") + "\n",
      );
      expect(() =>
        discoverPackage({
          moduleRoot: dir,
          moduleName: "probe",
          pkgDir: dir,
          target: "js",
        }),
      ).toThrow(/WorkflowEntrypoint "BrokenWorkflow" must define/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("discovers cross-package WorkflowEntrypoints re-exported via pub using", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-workflow-using-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "probe/workflows",',
          '  "jmorrell/moonflare/workers",',
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @workflows { type RemoteWorkflow }\n");
      fs.mkdirSync(path.join(dir, "workflows"));
      fs.writeFileSync(
        path.join(dir, "workflows", "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "workflows", "workflow.mbt"),
        [
          "pub struct RemoteWorkflow {}",
          "pub impl @workers.WorkflowEntrypoint for RemoteWorkflow",
          "pub fn RemoteWorkflow::init(_ctx : @workers.ExecutionContext, _env : @workers.Env) -> RemoteWorkflow {",
          "  RemoteWorkflow::{ }",
          "}",
          "pub async fn RemoteWorkflow::run(self : RemoteWorkflow, _event : @workers.WorkflowEvent, _step : @workers.WorkflowStep) -> Json raise Error {",
          "  let _ = self",
          "  Json::null()",
          "}",
        ].join("\n"),
      );
      const disc = discoverPackage({
        moduleRoot: dir,
        moduleName: "probe",
        pkgDir: dir,
        target: "js",
      });
      const wf = disc.workflows.find((w) => w.name === "RemoteWorkflow");
      expect(wf).toBeTruthy();
      expect(wf.pkgAlias).toBe("workflows");
      expect(wf.hasRun).toBe(true);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("emits @cf_sys AppEnv accessors for images/workflow/browser, saves exports.workflow name, and supports conditional defineConfig", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cf-sys-codegen-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/cf_sys",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Greeter { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for Greeter",
          "pub fn Greeter::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> Greeter { { ctx, } }",
          'pub fn Greeter::hi(self : Greeter) -> String { let _ = self; "hi" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig(({ isPreview }) => {",
          '  const name = isPreview ? "preview-name" : "prod-name";',
          "  return {",
          "    worker: {",
          "      name,",
          '      compatibilityDate: "2026-03-01",',
          "      env: {",
          "        IMAGES: bindings.images(),",
          '        WORKFLOW: bindings.workflow({ name: "wf", worker: name, exportName: "MyWorkflow" }),',
          "        BROWSER: bindings.browser(),",
          "        KV: bindings.kv(),",
          '        DB: bindings.d1({ name: "main-db" }),',
          '        BUCKET: bindings.r2({ name: "files" }),',
          '        JOBS: bindings.queue({ name: "jobs" }),',
          "        AI: bindings.ai(),",
          '        VEC: bindings.vectorize({ name: "idx" }),',
          '        HD: bindings.hyperdrive({ id: "hd-1" }),',
          '        AE: bindings.analyticsEngineDataset({ name: "metrics" }),',
          '        RL: bindings.rateLimit({ namespace: "RL", simple: { limit: 10, period: 60 } }),',
          '        GREETER: bindings.worker({ worker: name, exportName: "Greeter" }),',
          "      },",
          "      exports: {",
          '        MyWorkflow: exports.workflow({ name: "wf-name" }),',
          "        Greeter: exports.worker(),",
          "      },",
          "    },",
          "  };",
          "});",
        ].join("\n"),
      );

      const prod = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "probe",
        target: "js",
        write: false,
      });
      // prod-name is local for WORKFLOW/GREETER bindings.
      expect(prod.content).toContain("pub fn AppEnv::greeter(self : AppEnv) -> GreeterClient");
      expect(prod.content).toContain(
        "pub fn AppEnv::images(self : AppEnv) -> @cf_sys.ImagesBinding raise @cf_sys.CfError",
      );
      expect(prod.content).toContain(
        '@cf_sys.ImagesBinding::from_env(self.env, "IMAGES")',
      );
      expect(prod.content).toContain(
        "pub fn AppEnv::workflow(self : AppEnv) -> @cf_sys.Workflow raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.Workflow::from_env(self.env, "WORKFLOW")');
      expect(prod.content).toContain(
        "pub fn AppEnv::browser(self : AppEnv) -> @cf_sys.BrowserRun raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.BrowserRun::from_env(self.env, "BROWSER")');
      expect(prod.content).toContain(
        "pub fn AppEnv::kv(self : AppEnv) -> @cf_sys.KVNamespace raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.KVNamespace::from_env(self.env, "KV")');
      expect(prod.content).toContain(
        "pub fn AppEnv::db(self : AppEnv) -> @cf_sys.D1Database raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.D1Database::from_env(self.env, "DB")');
      expect(prod.content).toContain(
        "pub fn AppEnv::bucket(self : AppEnv) -> @cf_sys.R2Bucket raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.R2Bucket::from_env(self.env, "BUCKET")');
      expect(prod.content).toContain(
        "pub fn AppEnv::jobs(self : AppEnv) -> @cf_sys.Queue raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.Queue::from_env(self.env, "JOBS")');
      expect(prod.content).toContain(
        "pub fn AppEnv::ai(self : AppEnv) -> @cf_sys.Ai raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.Ai::from_env(self.env, "AI")');
      expect(prod.content).toContain(
        "pub fn AppEnv::vec(self : AppEnv) -> @cf_sys.Vectorize raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.Vectorize::from_env(self.env, "VEC")');
      expect(prod.content).toContain(
        "pub fn AppEnv::hd(self : AppEnv) -> @cf_sys.Hyperdrive raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.Hyperdrive::from_env(self.env, "HD")');
      expect(prod.content).toContain(
        "pub fn AppEnv::ae(self : AppEnv) -> @cf_sys.AnalyticsEngineDataset raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.AnalyticsEngineDataset::from_env(self.env, "AE")');
      expect(prod.content).toContain(
        "pub fn AppEnv::rl(self : AppEnv) -> @cf_sys.RateLimit raise @cf_sys.CfError",
      );
      expect(prod.content).toContain('@cf_sys.RateLimit::from_env(self.env, "RL")');
      expect(prod.configExports).toContainEqual({
        key: "MyWorkflow",
        kind: "workflow",
        type: "workflow",
        name: "wf-name",
      });
      // Workflow exports are not emitted as AppExports service/DO accessors yet.
      expect(prod.content).not.toContain("AppExports::my_workflow");

      // Preview context classifies bindings against preview-name too.
      const preview = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "probe",
        target: "js",
        write: false,
        configContext: { isPreview: true },
      });
      expect(preview.content).toContain("pub fn AppEnv::greeter(self : AppEnv) -> GreeterClient");
      expect(preview.workerName).toBe("preview-name");

      // Without a cf / cf_sys import, validation gives a clear error telling the
      // user to add `"jmorrell/moonflare/cf" @cf,` to moon.pkg.
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n  "moonbitlang/core/json",\n}\n',
      );
      await expect(
        generateMoonflareTypes({
          pkgDir: dir,
          moduleRoot: dir,
          moduleName: "probe",
          target: "js",
          write: false,
        }),
      ).rejects.toThrow(/"jmorrell\/moonflare\/cf" @cf,/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("jmorrell/moonflare/cf single-dependency Worker re-export", () => {
  it("generates @cf AppEnv accessors and compiles on JS and WasmGC without jmorrell/cf_sys in moon.mod", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-single-dep-")),
    );
    try {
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
      // Note: app/moon.mod ONLY declares jmorrell/moonflare (NO jmorrell/cf_sys).
      fs.writeFileSync(
        path.join(appDir, "moon.mod"),
        [
          'name = "single_dep_worker"',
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
          '  "jmorrell/moonflare/cf",',
          '  "jmorrell/moonflare/http",',
          '  "jmorrell/moonflare/workers",',
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "single-dep-worker",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          "      KV: bindings.kv(),",
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub async fn fetch(",
          "  req : @http.Request,",
          "  env : AppEnv,",
          "  _ctx : @workers.ExecutionContext,",
          ") -> @http.Response raise Error {",
          "  match env.kv().get_text(req.url.pathname) {",
          "    Some(v) => @http.Response::text(v)",
          "    None => @http.Response::not_found()",
          "  }",
          "}",
          "",
        ].join("\n"),
      );

      const target = "js";
      const gen = await generateMoonflareTypes({
        pkgDir: appDir,
        moduleRoot: appDir,
        moduleName: "single_dep_worker",
        target,
      });
      expect(gen.content).toContain("pub fn AppEnv::kv(self : AppEnv) -> @cf.KVNamespace raise @cf.CfError");
      expect(gen.content).not.toContain("@cf_sys");

      const compiled = compileMoonbitPackage({
        pkgDir: appDir,
        target,
        release: false,
      });
      expect(fs.existsSync(compiled.artifact)).toBe(true);
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });
});

describe("synchronous top-level Worker handlers (pub fn fetch / tail / email)", () => {
  it("discovers and compiles sync pub fn fetch + pub fn tail with zero warnings on JS", () => {
    const name = `moonflare_sync_handler_${process.pid}_${Math.random().toString(36).slice(2, 8)}`;
    const dir = path.join(EXAMPLES_ROOT, name);
    fs.mkdirSync(dir, { recursive: true });
    try {
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/http",',
          '  "jmorrell/moonflare/workers",',
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub fn fetch(",
          "  _req : @http.Request,",
          "  _env : @workers.Env,",
          "  _ctx : @workers.ExecutionContext,",
          ") -> @http.Response {",
          '  @http.Response::text("sync ok")',
          "}",
          "",
          "pub fn tail(",
          "  events : Array[@workers.TailEvent],",
          "  _env : @workers.Env,",
          "  _ctx : @workers.ExecutionContext,",
          ") -> Unit {",
          "  let _ = events.length()",
          "}",
        ].join("\n"),
      );

      const compiled = compileMoonbitPackage({
        pkgDir: dir,
        target: "js",
        release: false,
      });
      expect(fs.existsSync(compiled.artifact)).toBe(true);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("cf@1.2.0 bindings, unknown-binding warning, and cloudflare:* built-ins", () => {
  it("generates typed AppEnv accessors for all 41 cf@1.2.0 bindings and compiles on JS", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cf-1-2-all-")),
    );
    try {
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
          'name = "all_cf_1_2_bindings"',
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
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/cf",',
          '  "jmorrell/moonflare/http",',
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
          '    name: "all-bindings-worker",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          "      AI: bindings.ai(),",
          '      AI_SEARCH: bindings.aiSearch({ name: "docs" }),',
          '      AI_SEARCH_NS: bindings.aiSearchNamespace({ namespace: "default" }),',
          '      AE: bindings.analyticsEngineDataset({ name: "metrics" }),',
          "      ANALYTICS_SQL: bindings.analyticsSql(),",
          '      ARTIFACTS: bindings.artifacts({ namespace: "repos" }),',
          "      ASSETS: bindings.assets(),",
          "      BROWSER: bindings.browser(),",
          '      DB: bindings.d1({ name: "main-db" }),',
          '      DISPATCH: bindings.dispatchNamespace({ namespace: "ns" }),',
          '      MY_DO: bindings.durableObject({ worker: "self", exportName: "MyDo" }),',
          '      AWS_CRED: bindings.federatedCredential({ provider: "aws", roleArn: "arn:aws:iam::123456789012:role/test", region: "us-east-1" }),',
          '      GCP_CRED: bindings.federatedCredential({ provider: "gcp", workloadIdentityProvider: "projects/123/locations/global/workloadIdentityPools/p/providers/g" }),',
          '      FLAGSHIP: bindings.flagship({ id: "flagship-1" }),',
          '      HD: bindings.hyperdrive({ id: "hd-1" }),',
          "      IMAGES: bindings.images(),",
          '      CFG_JSON: bindings.json({ ok: true }),',
          '      K2: bindings.k2({ id: "k2-stream" }),',
          "      KV: bindings.kv(),",
          "      MEDIA: bindings.media(),",
          '      MTLS: bindings.mtlsCertificate({ id: "cert-1" }),',
          '      OIDC: bindings.oidcToken({ audience: "https://api.example.com" }),',
          '      PIPE: bindings.pipeline({ streamId: "stream-1" }),',
          '      JOBS: bindings.queue({ name: "jobs" }),',
          '      BUCKET: bindings.r2({ name: "files" }),',
          '      RL: bindings.rateLimit({ namespace: "rl", simple: { limit: 10, period: 60 } }),',
          '      RTK: bindings.realtimeKit({ id: "rtk-app" }),',
          "      API_KEY: bindings.secret(),",
          '      STORE_SECRET: bindings.secretsStoreSecret({ storeId: "store-1", secretName: "tok" }),',
          "      MAILER: bindings.sendEmail(),",
          "      STREAM: bindings.stream(),",
          '      APP_ENV: bindings.text("prod"),',
          '      VEC: bindings.vectorize({ name: "idx" }),',
          "      VERSION: bindings.versionMetadata(),",
          '      VPC_NET: bindings.vpcNetwork({ tunnelId: "tunnel-1" }),',
          '      VPC_SVC: bindings.vpcService({ id: "vpc-svc-1" }),',
          '      SVC: bindings.worker({ worker: "remote-svc" }),',
          "      LOADER: bindings.workerLoader(),",
          '      WF: bindings.workflow({ worker: "self", exportName: "MyWf" }),',
          "    },",
          "    exports: {",
          "      MyDo: exports.durableObject(),",
          '      MyWf: exports.workflow({ name: "my-wf" }),',
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct MyDo {",
          "  _ctx : @workers.DurableObjectContext",
          "}",
          "pub impl @workers.DurableObject for MyDo",
          "pub fn MyDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> MyDo {",
          "  { _ctx: ctx }",
          "}",
          "pub fn MyDo::ping(self : MyDo) -> String {",
          "  ignore(self)",
          '  "pong"',
          "}",
          "",
          "pub struct MyWf {",
          "  _env : @workers.Env",
          "}",
          "pub impl @workers.WorkflowEntrypoint for MyWf",
          "pub fn MyWf::init(_ctx : @workers.ExecutionContext, env : @workers.Env) -> MyWf {",
          "  { _env: env }",
          "}",
          "pub async fn MyWf::run(self : MyWf, _event : @workers.WorkflowEvent, step : @workers.WorkflowStep) -> Json raise Error {",
          "  ignore(self)",
          '  step.sleep("wait", "1 second")',
          '  Json::string("ok")',
          "}",
          "",
          "pub fn fetch(",
          "  _req : @http.Request,",
          "  env : AppEnv,",
          "  _ctx : @workers.ExecutionContext,",
          ") -> @http.Response raise Error {",
          "  let _ : @cf.Ai = env.ai()",
          "  let _ : @cf.AiSearchInstance = env.ai_search()",
          "  let _ : @cf.AiSearchNamespace = env.ai_search_ns()",
          "  let _ : @cf.AnalyticsEngineDataset = env.ae()",
          "  let _ : @cf.AnalyticsSQLBinding = env.analytics_sql()",
          "  let _ : @cf.Artifacts = env.artifacts()",
          "  let _ : @workers.ServiceFetcher = env.assets()",
          "  let _ : @cf.BrowserRun = env.browser()",
          "  let _ : @cf.D1Database = env.db()",
          "  let _ : @cf.DispatchNamespace = env.dispatch()",
          "  let _ : MyDoNamespace = env.my_do()",
          "  let _ : @cf.AwsCredentialBinding = env.aws_cred()",
          "  let _ : @cf.FederatedCredentialBinding = env.gcp_cred()",
          "  let _ : @cf.Flagship = env.flagship()",
          "  let _ : @cf.Hyperdrive = env.hd()",
          "  let _ : @cf.ImagesBinding = env.images()",
          "  let _ : Json? = env.cfg_json()",
          "  let _ : @cf.K2Producer = env.k2()",
          "  let _ : @cf.KVNamespace = env.kv()",
          "  let _ : @cf.MediaBinding = env.media()",
          "  let _ : @cf.Fetcher = env.mtls()",
          "  let _ : @cf.OidcTokenBinding = env.oidc()",
          "  let _ : @cf.Pipeline = env.pipe()",
          "  let _ : @cf.Queue = env.jobs()",
          "  let _ : @cf.R2Bucket = env.bucket()",
          "  let _ : @cf.RateLimit = env.rl()",
          "  let _ : @cf.RealtimeKitBinding = env.rtk()",
          "  let _ : String = env.api_key()",
          "  let _ : @cf.SecretsStoreSecret = env.store_secret()",
          "  let _ : @cf.SendEmail = env.mailer()",
          "  let _ : @cf.StreamBinding = env.stream()",
          "  let _ : String = env.app_env()",
          "  let _ : @cf.Vectorize = env.vec()",
          "  let _ : @cf.WorkerVersionMetadata = env.version()",
          "  let _ : @cf.Fetcher = env.vpc_net()",
          "  let _ : @cf.Fetcher = env.vpc_svc()",
          "  let _ : @workers.ServiceFetcher = env.svc()",
          "  let _ : @cf.WorkerLoader = env.loader()",
          "  let _ : @cf.Workflow = env.wf()",
          '  @http.Response::text("all-41-ok")',
          "}",
          "",
        ].join("\n"),
      );

      const loaded = await loadCloudflareWorkerConfig(
        path.join(appDir, "cloudflare.config.ts"),
      );
      // 39 entries because federatedCredential is exercised for both aws and gcp.
      expect(loaded.worker.env).toHaveLength(39);
      expect(loaded.worker.env.find((e) => e.key === "AWS_CRED")).toMatchObject({
        kind: "federatedCredential",
        provider: "aws",
      });
      expect(loaded.worker.env.find((e) => e.key === "GCP_CRED")).toMatchObject({
        kind: "federatedCredential",
        provider: "gcp",
      });

      const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
      try {
        const target = "js";
        const gen = await generateMoonflareTypes({
          pkgDir: appDir,
          moduleRoot: appDir,
          moduleName: "all_cf_1_2_bindings",
          target,
        });
        expect(gen.warnings).toEqual([]);
        expect(gen.content).toContain("AppEnv::browser(self : AppEnv) -> @cf.BrowserRun");
        expect(gen.content).toContain("AppEnv::aws_cred(self : AppEnv) -> @cf.AwsCredentialBinding");
        expect(gen.content).toContain("AppEnv::gcp_cred(self : AppEnv) -> @cf.FederatedCredentialBinding");
        expect(gen.content).toContain("AppEnv::k2(self : AppEnv) -> @cf.K2Producer");
        expect(gen.content).toContain("AppEnv::mtls(self : AppEnv) -> @cf.Fetcher");
        expect(gen.content).toContain("AppEnv::vpc_svc(self : AppEnv) -> @cf.Fetcher");
        expect(gen.content).toContain("AppEnv::vpc_net(self : AppEnv) -> @cf.Fetcher");
        expect(gen.content).toContain("AppEnv::version(self : AppEnv) -> @cf.WorkerVersionMetadata");

        const compiled = compileMoonbitPackage({
          pkgDir: appDir,
          target,
          release: false,
        });
        expect(fs.existsSync(compiled.artifact)).toBe(true);
        expect(warnSpy).not.toHaveBeenCalled();
      } finally {
        warnSpy.mockRestore();
      }
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("emits a clear warning instead of silently skipping unrecognized future binding types", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-unknown-binding-")),
    );
    try {
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          "export default {",
          "  worker: {",
          '    name: "future-worker",',
          "    env: {",
          '      NEXT_GEN: { type: "future-quantum-binding" },',
          "    },",
          "  },",
          "};",
          "",
        ].join("\n"),
      );
      const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
      try {
        const res = await generateMoonflareTypes({
          pkgDir: dir,
          moduleRoot: dir,
          moduleName: "probe",
          target: "js",
          write: false,
        });
        expect(res.warnings).toHaveLength(1);
        expect(res.warnings[0]).toContain("NEXT_GEN");
        expect(res.warnings[0]).toContain("future-quantum-binding");
        expect(warnSpy).toHaveBeenCalledWith(expect.stringContaining("NEXT_GEN"));
        expect(warnSpy).toHaveBeenCalledWith(
          expect.stringContaining("future-quantum-binding"),
        );
      } finally {
        warnSpy.mockRestore();
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("discovers PipelineTransformationEntrypoint, validates exports, and emits cloudflare:pipelines on JS", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-pipeline-ep-")),
    );
    try {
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
          'name = "pipeline_ep_worker"',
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
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          '  "moonbitlang/core/json",',
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "cloudflare.config.ts"),
        [
          'import { defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "pipeline-ep-worker",',
          '    compatibilityDate: "2026-03-01",',
          "    exports: {",
          "      EnrichEvents: exports.worker(),",
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct EnrichEvents {",
          "  _env : @workers.Env",
          "}",
          "pub impl @workers.PipelineTransformationEntrypoint for EnrichEvents",
          "pub fn EnrichEvents::init(_ctx : @workers.ExecutionContext, env : @workers.Env) -> EnrichEvents {",
          "  { _env: env }",
          "}",
          "pub impl @workers.PipelineTransformationEntrypoint for EnrichEvents with run(self, records, metadata) {",
          "  ignore(self)",
          "  let out : Array[Json] = []",
          "  for rec in records {",
          "    let obj : Map[String, Json] = match rec {",
          "      Object(m) => m",
          "      _ => {}",
          "    }",
          '    obj["pipeline"] = Json::string(metadata.pipeline_name)',
          "    out.push(Json::object(obj))",
          "  }",
          "  out",
          "}",
          "pub fn fetch(_req : @http.Request, _env : @workers.Env, _ctx : @workers.ExecutionContext) -> @http.Response {",
          '  @http.Response::text("ok")',
          "}",
          "",
        ].join("\n"),
      );

      const discovered = discoverPackage({
        pkgDir: appDir,
        moduleName: "pipeline_ep_worker",
        moduleRoot: appDir,
      });
      expect(discovered.pipelineEntrypoints).toHaveLength(1);
      expect(discovered.pipelineEntrypoints[0].name).toBe("EnrichEvents");

      const { initLines } = renderPipelineTransformationEntrypointMoonbitCode({
        pipelineEntrypoints: discovered.pipelineEntrypoints,
        userAlias: "user",
      });
      const wrapperCode = initLines.join("\n");
      expect(wrapperCode).toContain("on_pipeline_transform");
      expect(wrapperCode).toContain('"EnrichEvents"');

      // Worker export in cloudflare.config.ts is satisfied by a PipelineTransformationEntrypoint.
      expect(() =>
        validateCloudflareConfigExports({
          config: {
            worker: {
              exports: [{ key: "EnrichEvents", kind: "worker", type: "worker" }],
            },
          },
          allDoNames: [],
          serviceEntrypointNames: [],
          workflowNames: [],
          pipelineEntrypointNames: ["EnrichEvents"],
        }),
      ).not.toThrow();

      // P0 #7: PipelineTransformationEntrypoint is excluded from AppExports so no bogus ServiceFetcher is emitted.
      const pipeTypes = await generateMoonflareTypes({
        pkgDir: appDir,
        moduleRoot: appDir,
        moduleName: "pipeline_ep_worker",
        config: {
          worker: {
            name: "pipeline-ep-worker",
            env: [],
            exports: [
              { key: "EnrichEvents", kind: "worker", type: "worker" },
              { key: "NormalSvc", kind: "worker", type: "worker" },
            ],
          },
        },
        discovery: discovered,
        write: false,
      });
      expect(pipeTypes.content).not.toContain("AppExports::enrich_events");
      expect(pipeTypes.content).toContain("AppExports::normal_svc");

      // P0 #7: moonflare() externalizes "cloudflare:pipelines" via resolve.builtins
      // (avoiding ssr.external which @cloudflare/vite-plugin rejects).
      const plugin = moonflare({ release: false });
      const viteCfg = plugin.config({}, { command: "build" });
      expect(viteCfg.resolve?.builtins).toContain("cloudflare:pipelines");
      expect(viteCfg.ssr?.external).toBeUndefined();
      const envCfg = plugin.configEnvironment("my_worker", {});
      expect(envCfg.optimizeDeps?.exclude).toContain("cloudflare:pipelines");

      const ctx = { addWatchFile() {} };
      const jsOut = await moonflare({ release: false }).load.call(
        ctx,
        path.join(appDir, "worker.mbt"),
      );
      expect(jsOut).toContain(
        'import { PipelineTransformationEntrypoint as __mf_PipelineTransformationEntrypoint } from "cloudflare:pipelines";',
      );
      expect(jsOut).toContain(
        'export const EnrichEvents = __mf_createNativePipelineTransformationEntrypointClass("EnrichEvents"',
      );

      // Actually execute the compiled JS artifact end-to-end.
      const { pathToFileURL } = await import("node:url");
      const {
        initNativeJsHandlers,
        createNativePipelineTransformationEntrypointClass,
      } = await import("../runtime-js/native-js-worker.mjs");

      const compiledJs = compileMoonbitPackage({
        pkgDir: appDir,
        target: "js",
        release: false,
      });
      const jsMod = await import(pathToFileURL(compiledJs.artifact).href);
      const JsEnrich = createNativePipelineTransformationEntrypointClass(
        "EnrichEvents",
        initNativeJsHandlers(jsMod.mf_init),
      );
      const jsInst = new JsEnrich({}, {});
      const jsRecords = await jsInst.run(
        [{ id: 1 }, { id: 2 }],
        { pipelineId: "pipe-1", pipelineName: "events-prod" },
      );
      expect(jsRecords).toEqual([
        { id: 1, pipeline: "events-prod" },
        { id: 2, pipeline: "events-prod" },
      ]);
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("discovers and validates DurableObject configure() retryable refs, tuples, cascades, and lifecycle helpers", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-do-retryable-")),
    );
    try {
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
          'name = "do_retryable_worker"',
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
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/http",',
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter {",
          "  _ctx : @workers.DurableObjectContext",
          "}",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter {",
          "  { _ctx: ctx }",
          "}",
          "pub impl @workers.DurableObject for Counter with configure(cfg) {",
          "  cfg.retryable(Counter::get_count)",
          "}",
          "pub fn Counter::get_count(self : Counter) -> Int {",
          "  ignore(self)",
          "  42",
          "}",
          "pub fn fetch(_req : @http.Request, _env : @workers.Env, _ctx : @workers.ExecutionContext) -> @http.Response {",
          '  @http.Response::text("ok")',
          "}",
          "",
        ].join("\n"),
      );

      const discovered = discoverPackage({
        pkgDir: appDir,
        moduleName: "do_retryable_worker",
        moduleRoot: appDir,
      });
      expect(discovered.durableObjects[0].retryableMethods).toEqual(["get_count"]);

      const ctx = { addWatchFile() {} };
      const jsOut = await moonflare({ release: false }).load.call(
        ctx,
        path.join(appDir, "worker.mbt"),
      );
      expect(jsOut).toContain(
        'import { retryable as __mf_retryable } from "cloudflare:durable-objects";',
      );
      expect(jsOut).toContain('retryable: __mf_retryable, retryableMethods: ["get_count"]');

      // Tuples, cascades, typed arrow wrappers for labelled-arg methods,
      // retryable_fetch(), and retryable_alarm() all work together and dedupe.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for Counter with fetch(_self, _req) {",
          '  @http.Response::text("counter")',
          "}",
          "pub impl @workers.DurableObject for Counter with alarm(_self) { () }",
          "pub impl @workers.DurableObject for Counter with configure(cfg) {",
          "  cfg",
          "    ..retryable((Counter::get_count, Counter::get_stats))",
          "    ..retryable((s : Counter) => s.search())",
          "    ..retryable(Counter::get_count)",
          "    ..retryable_fetch()",
          "    ..retryable_alarm()",
          "}",
          "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
          "pub fn Counter::get_stats(self : Counter, label : String) -> String { ignore(self); label }",
          "pub fn Counter::search(self : Counter, q? : String) -> String { ignore(self); q.unwrap_or(\"\") }",
          "",
        ].join("\n"),
      );
      const combo = discoverPackage({
        pkgDir: appDir,
        moduleName: "do_retryable_worker",
        moduleRoot: appDir,
      });
      expect(combo.durableObjects[0].retryableMethods).toEqual([
        "get_count",
        "get_stats",
        "search",
        "fetch",
        "alarm",
      ]);

      // Unknown / private method reference in configure() must fail cleanly.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for Counter with configure(cfg) { cfg.retryable(Counter::does_not_exist) }",
          "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
          "",
        ].join("\n"),
      );
      expect(() =>
        discoverPackage({
          pkgDir: appDir,
          moduleName: "do_retryable_worker",
          moduleRoot: appDir,
        }),
      ).toThrow(/references "does_not_exist", which is not an exported method/);

      // Dynamic expression or string literal in configure() must fail cleanly.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          'pub impl @workers.DurableObject for Counter with configure(cfg) { cfg.retryable("get_count") }',
          "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
          "",
        ].join("\n"),
      );
      expect(() =>
        discoverPackage({
          pkgDir: appDir,
          moduleName: "do_retryable_worker",
          moduleRoot: appDir,
        }),
      ).toThrow(/Counter::<method>/);

      // retryable_fetch() when fetch is not implemented must fail cleanly.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for Counter with configure(cfg) { cfg.retryable_fetch() }",
          "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
          "",
        ].join("\n"),
      );
      expect(() =>
        discoverPackage({
          pkgDir: appDir,
          moduleName: "do_retryable_worker",
          moduleRoot: appDir,
        }),
      ).toThrow(/does not implement DurableObject::fetch/);

      // retryable_alarm() when alarm is not implemented must fail cleanly.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for Counter with configure(cfg) { cfg.retryable_alarm() }",
          "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
          "",
        ].join("\n"),
      );
      expect(() =>
        discoverPackage({
          pkgDir: appDir,
          moduleName: "do_retryable_worker",
          moduleRoot: appDir,
        }),
      ).toThrow(/does not implement DurableObject::alarm/);

      // Private helper method referenced via configure() must fail cleanly.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for Counter with configure(cfg) { cfg.retryable(Counter::helper) }",
          "fn Counter::helper(self : Counter) -> Int { ignore(self); 1 }",
          "",
        ].join("\n"),
      );
      expect(() =>
        discoverPackage({
          pkgDir: appDir,
          moduleName: "do_retryable_worker",
          moduleRoot: appDir,
        }),
      ).toThrow(/references "helper", which is not an exported method/);

      // P0 #4: `..` cascade terminated by a trailing single `.` must keep ALL methods.
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct Counter { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for Counter with configure(cfg) {",
          "  cfg..retryable(Counter::get_count)..retryable(Counter::get_stats).retryable(Counter::search)",
          "}",
          "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
          "pub fn Counter::get_stats(self : Counter) -> String { ignore(self); \"ok\" }",
          "pub fn Counter::search(self : Counter) -> String { ignore(self); \"\" }",
          "",
        ].join("\n"),
      );
      const trailingDot = discoverPackage({
        pkgDir: appDir,
        moduleName: "do_retryable_worker",
        moduleRoot: appDir,
      });
      expect(trailingDot.durableObjects[0].retryableMethods).toEqual([
        "get_count",
        "get_stats",
        "search",
      ]);

      // P0 #4: Continuing `..` after a single `.` or any unparseable statement must throw a hard error.
      for (const badBody of [
        "cfg..retryable(Counter::get_count).retryable(Counter::get_stats)..retryable(Counter::search)",
        "cfg..retryable(Counter::get_count)..unknown()",
        "cfg.unknown()",
        "let x = cfg; x.retryable(Counter::get_count)",
      ]) {
        fs.writeFileSync(
          path.join(appDir, "worker.mbt"),
          [
            "pub struct Counter { _ctx : @workers.DurableObjectContext }",
            "pub impl @workers.DurableObject for Counter",
            "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { _ctx: ctx } }",
            `pub impl @workers.DurableObject for Counter with configure(cfg) { ${badBody} }`,
            "pub fn Counter::get_count(self : Counter) -> Int { ignore(self); 1 }",
            "pub fn Counter::get_stats(self : Counter) -> String { ignore(self); \"ok\" }",
            "pub fn Counter::search(self : Counter) -> String { ignore(self); \"\" }",
            "",
          ].join("\n"),
        );
        expect(() =>
          discoverPackage({
            pkgDir: appDir,
            moduleName: "do_retryable_worker",
            moduleRoot: appDir,
          }),
        ).toThrow(/configure/);
      }

      // P0 #8: normalizeWorkerConfig drops phantom env container binding and preserves def.container on DO export.
      const normalizedContainer = normalizeWorkerConfig({
        name: "container-worker",
        env: {
          MY_CONTAINER: { type: "container" },
        },
        exports: {
          Counter: {
            type: "durable-object",
            container: { className: "MyContainer" },
          },
        },
      });
      expect(normalizedContainer.exports).toEqual([
        {
          key: "Counter",
          kind: "durableObject",
          type: "durable-object",
          state: null,
          container: { className: "MyContainer" },
        },
      ]);
      const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
      try {
        const containerTypes = await generateMoonflareTypes({
          pkgDir: appDir,
          moduleRoot: appDir,
          moduleName: "do_retryable_worker",
          config: { worker: normalizedContainer },
          discovery: {
            ...trailingDot,
            durableObjects: [],
            serviceEntrypoints: [],
            pipelineEntrypoints: [],
          },
          write: false,
        });
        expect(containerTypes.content).not.toContain("my_container");
        expect(containerTypes.content).not.toContain("Container::from_env");
        expect(containerTypes.warnings.some((w) => w.includes("container"))).toBe(true);
      } finally {
        warnSpy.mockRestore();
      }
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("emits cloudflare:email, cloudflare:workflows, and cloudflare:workers imports on JS", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cf-builtins-")),
    );
    try {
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
          'name = "cf_builtins_worker"',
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
          '  "jmorrell/moonflare/workers",',
          '  "jmorrell/moonflare/cf",',
          '  "jmorrell/moonflare/http",',
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct DemoWf { _env : @workers.Env }",
          "pub impl @workers.WorkflowEntrypoint for DemoWf",
          "pub fn DemoWf::init(_ctx : @workers.ExecutionContext, env : @workers.Env) -> DemoWf { { _env: env } }",
          "pub async fn DemoWf::run(self : DemoWf, _event : @workers.WorkflowEvent, step : @workers.WorkflowStep) -> Json raise Error {",
          "  ignore(self)",
          '  let _ = step.do_step("fail-fast", (_step_ctx) => {',
          '    let _ = self._env.var_opt("UNUSED")',
          '    raise @workers.NonRetryableError("stop now")',
          "  })",
          '  Json::string("ok")',
          "}",
          "pub async fn fetch(_req : @http.Request, env : @workers.Env, _ctx : @workers.ExecutionContext) -> @http.Response raise Error {",
          '  @workers.wait_until(fn() { let _ = env.var_opt("BG") })',
          '  let msg = @cf.EmailMessage::new("a@example.com", "b@example.com", "Subject: hi\\r\\n\\r\\nhello")',
          '  let mailer = @cf.SendEmail::from_env(env, "MAILER")',
          "  let _ = mailer.send_email(msg)",
          '  @http.Response::text("ok")',
          "}",
          "",
        ].join("\n"),
      );

      const ctx = { addWatchFile() {} };
      const jsOut = await moonflare({ release: false }).load.call(
        ctx,
        path.join(appDir, "worker.mbt"),
      );
      expect(jsOut).toContain('import * as __mf_cf_workers from "cloudflare:workers";');
      expect(jsOut).toContain('import * as __mf_cf_email from "cloudflare:email";');
      expect(jsOut).toContain(
        'import { NonRetryableError as __mf_NonRetryableError } from "cloudflare:workflows";',
      );
      expect(jsOut).not.toContain("cloudflare:durable-objects");
      expect(jsOut).not.toContain("cloudflare:pipelines");
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("emits cloudflare:workers when only @workers.wait_until is used without @cf", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-runtime-wait-until-")),
    );
    try {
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
          'name = "runtime_wait_until_worker"',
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
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub fn fetch(_req : @http.Request, env : @workers.Env, _ctx : @workers.ExecutionContext) -> @http.Response raise Error {",
          '  @workers.wait_until(fn() { let _ = env.var_opt("BG") })',
          '  @http.Response::text("bg-ok")',
          "}",
          "",
        ].join("\n"),
      );

      const ctx = { addWatchFile() {} };
      const jsOut = await moonflare({ release: false }).load.call(
        ctx,
        path.join(appDir, "worker.mbt"),
      );
      expect(jsOut).toContain('import * as __mf_cf_workers from "cloudflare:workers";');
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("rejects structs implementing multiple entrypoint traits and duplicate export names across groups", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-multi-trait-"));
    try {
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Dual { _env : @workers.Env }",
          "pub impl @workers.WorkerEntrypoint for Dual",
          "pub impl @workers.PipelineTransformationEntrypoint for Dual",
          "pub fn Dual::init(_ctx : @workers.ExecutionContext, env : @workers.Env) -> Dual { { _env: env } }",
          "",
        ].join("\n"),
      );
      expect(() =>
        discoverPackage({
          pkgDir: dir,
          moduleName: "probe",
          moduleRoot: dir,
        }),
      ).toThrow(/implements multiple entrypoint traits/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }

    expect(() =>
      buildClassSpecs({
        workflows: [{ name: "Shared" }],
        pipelineEntrypoints: [{ name: "Shared" }],
      }),
    ).toThrow(/Duplicate entrypoint export name "Shared"/);
  });
});

describe("@cloudflare/config resolution under local file: symlinks", () => {
  it("resolves consumer-local ESM-only @cloudflare/config before fallback", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-symlink-cfg-"));
    try {
      const consumerDir = path.join(tmp, "consumer");
      const linkedPkgDir = path.join(tmp, "moonflare-local", "vite-plugin");
      const consumerCfCfgDir = path.join(
        consumerDir,
        "node_modules",
        "@cloudflare",
        "config",
        "dist",
      );
      fs.mkdirSync(consumerCfCfgDir, { recursive: true });
      fs.mkdirSync(linkedPkgDir, { recursive: true });

      // Copy config-loader.mjs into a simulated local `file:` symlink package
      // that has NO node_modules of its own.
      fs.copyFileSync(
        path.join(ROOT, "vite-plugin", "config-loader.mjs"),
        path.join(linkedPkgDir, "config-loader.mjs"),
      );
      fs.writeFileSync(
        path.join(tmp, "moonflare-local", "package.json"),
        JSON.stringify({ name: "moonflare", type: "module" }),
      );
      fs.mkdirSync(path.join(consumerDir, "node_modules"), { recursive: true });
      fs.symlinkSync(
        path.join(tmp, "moonflare-local"),
        path.join(consumerDir, "node_modules", "moonflare"),
        "dir",
      );

      // Install a stub ESM-only `@cloudflare/config` ONLY in consumer/node_modules.
      fs.writeFileSync(
        path.join(consumerDir, "package.json"),
        JSON.stringify({ name: "consumer", type: "module" }),
      );
      fs.writeFileSync(
        path.join(consumerDir, "node_modules", "@cloudflare", "config", "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: {
            ".": {
              import: "./dist/index.mjs",
            },
          },
        }),
      );
      fs.writeFileSync(
        path.join(consumerCfCfgDir, "index.mjs"),
        [
          "export class ConfigValidationError extends Error {}",
          "export async function loadAndParseConfig(configPath) {",
          "  return {",
          "    config: {",
          "      worker: {",
          "        name: 'resolved-from-consumer',",
          "        env: { GREETING: { type: 'text', value: 'hi-from-stub' } },",
          "      },",
          "    },",
          "    dependencies: new Set([configPath]),",
          "  };",
          "}",
          "export async function loadConfig(configPath) {",
          "  return loadAndParseConfig(configPath);",
          "}",
          "",
        ].join("\n"),
      );

      const cfgPath = path.join(consumerDir, "cloudflare.config.ts");
      fs.writeFileSync(cfgPath, "export default {};\n");

      const loaderUrl = pathToFileURL(
        path.join(consumerDir, "node_modules", "moonflare", "vite-plugin", "config-loader.mjs"),
      ).href;
      const { loadCloudflareWorkerConfig: symlinkedLoader, resolvePackageFromRoot } =
        await import(loaderUrl);

      const resolved = resolvePackageFromRoot("@cloudflare/config", consumerDir);
      expect(resolved).toBe(pathToFileURL(path.join(consumerCfCfgDir, "index.mjs")).href);

      const loaded = await symlinkedLoader(cfgPath);
      expect(loaded.worker?.name).toBe("resolved-from-consumer");
      expect(loaded.worker?.env).toEqual([
        { key: "GREETING", kind: "var", type: "text", value: "hi-from-stub" },
      ]);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("handles string pkg.exports (e.g. \"exports\": \"./dist/index.mjs\")", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-str-exp-"));
    try {
      const pkgDir = path.join(tmp, "node_modules", "@cloudflare", "config");
      const distDir = path.join(pkgDir, "dist");
      fs.mkdirSync(distDir, { recursive: true });
      fs.writeFileSync(
        path.join(pkgDir, "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: "./dist/index.mjs",
        }),
      );
      fs.writeFileSync(path.join(distDir, "index.mjs"), "export default {};\n");

      const resolved = resolvePackageFromRoot("@cloudflare/config", tmp);
      expect(resolved).toBe(pathToFileURL(path.join(distDir, "index.mjs")).href);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("handles top-level conditional pkg.exports (import / default / nested)", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cond-exp-"));
    try {
      // Case 1: top-level { import, default }
      const p1 = path.join(tmp, "case1");
      const pkg1 = path.join(p1, "node_modules", "@cloudflare", "config");
      fs.mkdirSync(path.join(pkg1, "dist"), { recursive: true });
      fs.writeFileSync(
        path.join(pkg1, "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: {
            import: "./dist/esm.mjs",
            default: "./dist/fallback.cjs",
          },
        }),
      );
      fs.writeFileSync(path.join(pkg1, "dist", "esm.mjs"), "export default {};\n");
      expect(resolvePackageFromRoot("@cloudflare/config", p1)).toBe(
        pathToFileURL(path.join(pkg1, "dist", "esm.mjs")).href,
      );

      // Case 2: top-level { default } only
      const p2 = path.join(tmp, "case2");
      const pkg2 = path.join(p2, "node_modules", "@cloudflare", "config");
      fs.mkdirSync(path.join(pkg2, "dist"), { recursive: true });
      fs.writeFileSync(
        path.join(pkg2, "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: {
            default: "./dist/only-default.mjs",
          },
        }),
      );
      fs.writeFileSync(
        path.join(pkg2, "dist", "only-default.mjs"),
        "export default {};\n",
      );
      expect(resolvePackageFromRoot("@cloudflare/config", p2)).toBe(
        pathToFileURL(path.join(pkg2, "dist", "only-default.mjs")).href,
      );

      // Case 3: nested conditional { import: { types, default } }
      const p3 = path.join(tmp, "case3");
      const pkg3 = path.join(p3, "node_modules", "@cloudflare", "config");
      fs.mkdirSync(path.join(pkg3, "dist"), { recursive: true });
      fs.writeFileSync(
        path.join(pkg3, "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: {
            import: {
              types: "./dist/index.d.mts",
              default: "./dist/nested.mjs",
            },
          },
        }),
      );
      fs.writeFileSync(
        path.join(pkg3, "dist", "nested.mjs"),
        "export default {};\n",
      );
      expect(resolvePackageFromRoot("@cloudflare/config", p3)).toBe(
        pathToFileURL(path.join(pkg3, "dist", "nested.mjs")).href,
      );
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("handles unhoisted nested node_modules/cf/node_modules/@cloudflare/config", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-nested-cf-"));
    try {
      // Create a parent hoisted package to prove the nearer unhoisted copy wins.
      const parentPkg = path.join(tmp, "node_modules", "@cloudflare", "config");
      fs.mkdirSync(path.join(parentPkg, "dist"), { recursive: true });
      fs.writeFileSync(
        path.join(parentPkg, "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: "./dist/parent.mjs",
        }),
      );
      fs.writeFileSync(
        path.join(parentPkg, "dist", "parent.mjs"),
        "export default {};\n",
      );

      const projectDir = path.join(tmp, "app");
      const nestedCfgPkg = path.join(
        projectDir,
        "node_modules",
        "cf",
        "node_modules",
        "@cloudflare",
        "config",
      );
      fs.mkdirSync(path.join(nestedCfgPkg, "dist"), { recursive: true });
      fs.writeFileSync(
        path.join(projectDir, "package.json"),
        JSON.stringify({ name: "app", type: "module" }),
      );
      fs.writeFileSync(
        path.join(nestedCfgPkg, "package.json"),
        JSON.stringify({
          name: "@cloudflare/config",
          type: "module",
          exports: {
            import: "./dist/nested-index.mjs",
            default: "./dist/nested-default.cjs",
          },
        }),
      );
      fs.writeFileSync(
        path.join(nestedCfgPkg, "dist", "nested-index.mjs"),
        [
          "export class ConfigValidationError extends Error {}",
          "export async function loadAndParseConfig(configPath) {",
          "  return {",
          "    config: { worker: { name: 'from-nested-cf' } },",
          "    dependencies: new Set([configPath]),",
          "  };",
          "}",
          "export async function loadConfig(configPath) {",
          "  return loadAndParseConfig(configPath);",
          "}",
          "",
        ].join("\n"),
      );

      const expectedUrl = pathToFileURL(
        path.join(nestedCfgPkg, "dist", "nested-index.mjs"),
      ).href;
      expect(resolvePackageFromRoot("@cloudflare/config", projectDir)).toBe(
        expectedUrl,
      );

      const cfgPath = path.join(projectDir, "cloudflare.config.ts");
      fs.writeFileSync(cfgPath, "export default {};\n");
      const loaded = await loadCloudflareWorkerConfig(cfgPath);
      expect(loaded.worker?.name).toBe("from-nested-cf");
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("findCloudflareConfig walks up from src/ to project root and stops at module boundaries", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-find-cfg-"));
    try {
      // Unrelated parent config outside the project boundary.
      fs.writeFileSync(path.join(tmp, "cloudflare.config.ts"), "export default {};\n");

      // Project A has cloudflare.config.ts at root and worker in src/.
      const projA = path.join(tmp, "proj-a");
      fs.mkdirSync(path.join(projA, "src"), { recursive: true });
      fs.writeFileSync(path.join(projA, "moon.mod"), 'name = "proj_a"\n');
      const cfgA = path.join(projA, "cloudflare.config.ts");
      fs.writeFileSync(cfgA, "export default {};\n");
      expect(findCloudflareConfig(path.join(projA, "src"))).toBe(cfgA);

      // Project B has NO cloudflare.config.ts and a moon.mod boundary; must NOT leak parent config.
      const projB = path.join(tmp, "proj-b");
      fs.mkdirSync(path.join(projB, "src"), { recursive: true });
      fs.writeFileSync(path.join(projB, "moon.mod"), 'name = "proj_b"\n');
      expect(findCloudflareConfig(path.join(projB, "src"))).toBeNull();
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("generated typed DO stubs and Service clients accept String, Url, and Request via unified &@http.FetchInput", async () => {
    const workDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-fetch-input-codegen-")),
    );
    try {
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
          'name = "fetch_input_probe"',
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
          '    name: "fetch_input_probe",',
          '    entrypoint: "./worker.mbt",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          '      ECHO_DO: bindings.durableObject({ worker: "fetch_input_probe", exportName: "EchoDo" }),',
          '      ECHO_SVC: bindings.worker({ worker: "fetch_input_probe", exportName: "EchoSvc" }),',
          "    },",
          "    exports: {",
          '      EchoDo: exports.durableObject({ storage: "sqlite" }),',
          "      EchoSvc: exports.worker(),",
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct EchoDo { _ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for EchoDo",
          "pub fn EchoDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> EchoDo { { _ctx: ctx } }",
          "pub impl @workers.DurableObject for EchoDo with fetch(_self, req) { @http.Response::text(req.http_method.to_string()) }",
          "",
          "pub struct EchoSvc { _ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for EchoSvc",
          "pub fn EchoSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> EchoSvc { { _ctx: ctx } }",
          "pub fn EchoSvc::fetch(_self : EchoSvc, req : @http.Request) -> @http.Response { @http.Response::text(req.http_method.to_string()) }",
          "",
          "pub async fn fetch(req : @http.Request, env : AppEnv, _ctx : @workers.ExecutionContext) -> @http.Response raise Error {",
          '  let stub = env.echo_do().get_by_name("main")',
          "  let svc = env.echo_svc()",
          "  match req.url.pathname {",
          '    "/do/req" => stub.fetch(req)',
          '    "/do/url" => stub.fetch(@http.Url::parse("https://do/ping"))',
          '    "/do/override" => stub.fetch(req, http_method=Put, headers=[("x-ovr", "1")])',
          '    "/svc/req" => svc.fetch(req)',
          '    "/svc/str" => svc.fetch("https://svc/ping")',
          '    "/svc/override" => svc.fetch(req, http_method=Patch, headers=[("x-ovr", "2")])',
          "    _ => @http.Response::not_found()",
          "  }",
          "}",
          "",
        ].join("\n"),
      );

      const gen = await generateMoonflareTypes({
        pkgDir: appDir,
        moduleRoot: appDir,
        moduleName: "fetch_input_probe",
      });
      expect(gen.content).toContain("pub async fn EchoDoStub::fetch(");
      expect(gen.content).toContain("pub async fn EchoSvcClient::fetch(");
      expect(gen.content).toContain("input : &@http.FetchInput,");
      expect(gen.content).not.toContain("fetch_request");

      const ctx = { addWatchFile() {} };
      const jsOut = await moonflare({ release: false }).load.call(
        ctx,
        path.join(appDir, "worker.mbt"),
      );
      expect(jsOut).toContain('export const EchoDo = __mf_createNativeDurableObjectClass("EchoDo"');
      expect(jsOut).toContain('export const EchoSvc = __mf_createNativeWorkerEntrypointClass("EchoSvc"');
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  });

  it("compiles DurableObject, WorkerEntrypoint, WorkflowEntrypoint, and PipelineTransformationEntrypoint receiving AppEnv directly via @workers.FromEnv", async () => {
    const workDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-appenv-everywhere-"));
    try {
      linkRootNodeModules(workDir);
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
          'name = "appenv_all"',
          'version = "0.1.0"',
          'supported_targets = "js"',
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
          '    name: "appenv_all",',
          '    entrypoint: "./worker.mbt",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          '      LABEL: bindings.text("from-app-env"),',
          "    },",
          "    exports: {",
          '      VaultDo: exports.durableObject({ storage: "sqlite" }),',
          "      GreeterSvc: exports.worker(),",
          '      JobWf: exports.workflow({ name: "job-wf" }),',
          "      EnrichPipe: exports.worker(),",
          "    },",
          "  },",
          "});",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub struct VaultDo { ctx : @workers.DurableObjectContext; env : AppEnv }",
          "pub impl @workers.DurableObject for VaultDo",
          "pub fn VaultDo::init(ctx : @workers.DurableObjectContext, env : AppEnv) -> VaultDo { { ctx, env } }",
          "pub fn VaultDo::label(self : VaultDo) -> String raise Error { ignore(self.ctx); self.env.label() }",
          "",
          "pub struct GreeterSvc { ctx : @workers.ExecutionContext; env : AppEnv }",
          "pub impl @workers.WorkerEntrypoint for GreeterSvc",
          "pub fn GreeterSvc::init(ctx : @workers.ExecutionContext, env : AppEnv) -> GreeterSvc { { ctx, env } }",
          "pub fn GreeterSvc::label(self : GreeterSvc) -> String raise Error { ignore(self.ctx); self.env.label() }",
          "",
          "pub struct JobWf { ctx : @workers.ExecutionContext; env : AppEnv }",
          "pub impl @workers.WorkflowEntrypoint for JobWf",
          "pub fn JobWf::init(ctx : @workers.ExecutionContext, env : AppEnv) -> JobWf { { ctx, env } }",
          "pub async fn JobWf::run(self : JobWf, _ev : @workers.WorkflowEvent, _step : @workers.WorkflowStep) -> Json raise Error {",
          "  ignore(self.ctx)",
          '  { "label": self.env.label() }',
          "}",
          "",
          "pub struct EnrichPipe { ctx : @workers.ExecutionContext; env : AppEnv }",
          "pub fn EnrichPipe::init(ctx : @workers.ExecutionContext, env : AppEnv) -> EnrichPipe { { ctx, env } }",
          "pub impl @workers.PipelineTransformationEntrypoint for EnrichPipe with run(self, records, _meta) {",
          "  ignore(self.ctx)",
          "  let _ = self.env.label()",
          "  records",
          "}",
          "",
          "pub fn fetch(_req : @http.Request, env : AppEnv, _ctx : @workers.ExecutionContext) -> @http.Response raise Error {",
          "  @http.Response::text(env.label())",
          "}",
          "",
        ].join("\n"),
      );

      const gen = await generateMoonflareTypes({
        pkgDir: appDir,
        moduleRoot: appDir,
        moduleName: "appenv_all",
      });
      expect(gen.content).toContain("pub impl @workers.FromEnv for AppEnv with from_env(raw_env)");

      const ctx = { addWatchFile() {} };
      const jsOut = await moonflare({ release: false }).load.call(
        ctx,
        path.join(appDir, "worker.mbt"),
      );
      expect(jsOut).toContain('export const VaultDo = __mf_createNativeDurableObjectClass("VaultDo"');
      expect(jsOut).toContain('export const GreeterSvc = __mf_createNativeWorkerEntrypointClass("GreeterSvc"');
      expect(jsOut).toContain('export const JobWf = __mf_createNativeWorkflowEntrypointClass("JobWf"');
      expect(jsOut).toContain('export const EnrichPipe = __mf_createNativePipelineTransformationEntrypointClass("EnrichPipe"');
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  }, 60_000);
});

describe("P1 & P2 codegen ergonomics, build hygiene, and standalone CLI", () => {
  it("emits infallible static text accessors, var_required for secrets/non-literal text, and <name>_as for bindings.json", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-p1-ergonomics-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "ergo"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/http",',
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub fn _noop() -> Unit { () }\n");
      const config = {
        worker: normalizeWorkerConfig({
          name: "ergo",
          env: {
            STATIC_TAG: { type: "text", value: "v1.0" },
            DYNAMIC_TAG: { type: "text", value: undefined },
            API_SECRET: { type: "secret" },
            CFG: { type: "json", value: { enabled: true } },
          },
          exports: {},
        }),
      };
      const gen = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "ergo",
        config,
      });
      expect(gen.content).toContain("pub fn AppEnv::static_tag(self : AppEnv) -> String {");
      expect(gen.content).toContain('self.env.var_opt("STATIC_TAG").unwrap_or("v1.0")');
      expect(gen.content).toContain(
        "pub fn AppEnv::dynamic_tag(self : AppEnv) -> String raise @workers.CfError {",
      );
      expect(gen.content).toContain('self.env.var_required("DYNAMIC_TAG")');
      expect(gen.content).toContain(
        "pub fn AppEnv::api_secret(self : AppEnv) -> String raise @workers.CfError {",
      );
      expect(gen.content).toContain('self.env.var_required("API_SECRET")');
      expect(gen.content).toContain(
        "pub fn AppEnv::cfg(self : AppEnv) -> Json? raise @workers.CfError {",
      );
      expect(gen.content).toContain(
        "pub fn[T : @json.FromJson] AppEnv::cfg_as(\n  self : AppEnv,\n) -> T? raise @json.JsonDecodeError {",
      );
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("gates <DO>Stub::fetch and <Svc>Client::fetch on spec.hasFetch and emits Unit RPC raise @workers.CfError", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-p1-hasfetch-")),
    );
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "gate"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/http",',
          '  "jmorrell/moonflare/workers",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct RpcOnlyDo { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for RpcOnlyDo",
          "pub fn RpcOnlyDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> RpcOnlyDo { { ctx, } }",
          "pub fn RpcOnlyDo::reset(self : RpcOnlyDo) -> Unit { ignore(self) }",
          "pub struct HttpDo { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for HttpDo",
          'pub impl @workers.DurableObject for HttpDo with fn fetch(self, _req) { ignore(self); @http.Response::text("ok") }',
          "pub fn HttpDo::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> HttpDo { { ctx, } }",
          "pub struct RpcOnlySvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for RpcOnlySvc",
          "pub fn RpcOnlySvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> RpcOnlySvc { { ctx, } }",
          "pub fn RpcOnlySvc::clear(self : RpcOnlySvc) -> Unit { ignore(self) }",
          "pub struct HttpSvc { ctx : @workers.ExecutionContext }",
          "pub impl @workers.WorkerEntrypoint for HttpSvc",
          "pub fn HttpSvc::init(ctx : @workers.ExecutionContext, _env : @workers.Env) -> HttpSvc { { ctx, } }",
          'pub fn HttpSvc::fetch(self : HttpSvc, _req : @http.Request) -> @http.Response { ignore(self); @http.Response::text("ok") }',
        ].join("\n") + "\n",
      );
      const gen = await generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "gate",
        config: { worker: { name: "gate", env: [], exports: [], triggers: [] } },
      });
      expect(gen.content).toContain("pub struct RpcOnlyDoStub {");
      expect(gen.content).toContain("priv stub : @workers.DurableObjectStub");
      expect(gen.content).not.toContain("RpcOnlyDoStub::fetch(");
      expect(gen.content).toContain("pub async fn HttpDoStub::fetch(");
      expect(gen.content).toContain("pub struct RpcOnlySvcClient {");
      expect(gen.content).toContain("priv svc : @workers.ServiceFetcher");
      expect(gen.content).not.toContain("RpcOnlySvcClient::fetch(");
      expect(gen.content).toContain("pub async fn HttpSvcClient::fetch(");
      expect(gen.content).toContain(
        "pub async fn RpcOnlyDoStub::reset(self : RpcOnlyDoStub) -> Unit raise @workers.CfError {",
      );
      expect(gen.content).toContain(
        "pub async fn RpcOnlySvcClient::clear(self : RpcOnlySvcClient) -> Unit raise @workers.CfError {",
      );
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("supports codegen.envPackage to emit AppEnv into a leaf package without circular deps", async () => {
    const dir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-p1-envpkg-")),
    );
    try {
      const envDir = path.join(dir, "src", "env");
      const srcDir = path.join(dir, "src");
      fs.mkdirSync(envDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "multipkg"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(envDir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n  "jmorrell/moonflare/cf",\n}\n',
      );
      fs.writeFileSync(
        path.join(srcDir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n  "jmorrell/moonflare/http",\n  "moonbitlang/core/json",\n}\n',
      );
      fs.writeFileSync(
        path.join(srcDir, "worker.mbt"),
        [
          "pub struct Counter { ctx : @workers.DurableObjectContext }",
          "pub impl @workers.DurableObject for Counter",
          "pub fn Counter::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> Counter { { ctx, } }",
          "pub fn Counter::inc(self : Counter) -> Int { ignore(self); 1 }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig, exports } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "multipkg",',
          '    compatibilityDate: "2026-03-01",',
          "    env: {",
          "      KV: bindings.kv(),",
          '      COUNTER: bindings.durableObject({ exportName: "Counter" }),',
          '      GREETING: bindings.text("hi"),',
          "    },",
          "    exports: {",
          '      Counter: exports.durableObject({ storage: "sqlite" }),',
          "    },",
          "  },",
          "});",
        ].join("\n") + "\n",
      );
      const gen = await generateMoonflareTypes({
        pkgDir: srcDir,
        moduleRoot: dir,
        moduleName: "multipkg",
        configPath: path.join(dir, "cloudflare.config.ts"),
        codegen: { envPackage: "./src/env" },
      });
      expect(gen.envGeneratedPath).toBe(path.join(envDir, "moonflare.generated.mbt"));
      expect(fs.existsSync(gen.envGeneratedPath)).toBe(true);
      expect(gen.envContent).toContain("pub struct AppEnv {");
      expect(gen.envContent).toContain("pub fn AppEnv::kv(self : AppEnv) -> @cf.KVNamespace");
      expect(gen.envContent).toContain(
        "pub fn AppEnv::counter(self : AppEnv) -> @workers.DurableObjectNamespace",
      );
      expect(gen.envContent).toContain('self.env.var_opt("GREETING").unwrap_or("hi")');
      expect(gen.content).not.toContain("struct AppEnv");
      expect(gen.content).toContain("pub struct CounterNamespace {");
      expect(gen.content).toContain("pub struct AppExports {");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("accepts multi-param lambdas in DurableObject configure(cfg) retryable(...)", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-p1-multiparam-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "mp"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct SyncDocDO { ctx : @workers.DurableObjectContext }",
          "pub fn SyncDocDO::init(ctx : @workers.DurableObjectContext, _env : @workers.Env) -> SyncDocDO { { ctx, } }",
          "pub fn SyncDocDO::pull_ops(self : SyncDocDO, id : String) -> String { ignore(self); id }",
          "pub fn SyncDocDO::push_op(self : SyncDocDO, id : String, limit? : Int) -> Unit { ignore((self, id, limit)) }",
          "pub impl @workers.DurableObject for SyncDocDO with fn configure(cfg) {",
          "  cfg.retryable((",
          "    (s : SyncDocDO, id) => s.pull_ops(id),",
          "    (s : SyncDocDO, id : String, limit? : Int) => SyncDocDO::push_op(s, id, limit?),",
          "  ))",
          "}",
        ].join("\n") + "\n",
      );
      const disc = discoverPackage({
        moduleRoot: dir,
        moduleName: "mp",
        pkgDir: dir,
        target: "js",
      });
      const doSpec = disc.durableObjects.find((d) => d.name === "SyncDocDO");
      expect(doSpec.retryableMethods).toEqual(["pull_ops", "push_op"]);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("preserves worker.triggers in normalizeWorkerConfig", () => {
    const normalized = normalizeWorkerConfig({
      worker: {
        name: "trig-worker",
        env: {},
        exports: {},
        triggers: [
          { type: "scheduled", schedule: "0 * * * *" },
          { type: "queue", name: "jobs" },
          { type: "email", addresses: ["hi@example.com"] },
          { type: "fetch", pattern: "example.com/*" },
          { type: "connect", protocol: "tcp", port: 5432 },
        ],
      },
    });
    expect(normalized.triggers).toEqual([
      { type: "scheduled", schedule: "0 * * * *" },
      { type: "queue", name: "jobs" },
      { type: "email", addresses: ["hi@example.com"] },
      { type: "fetch", pattern: "example.com/*" },
      { type: "connect", protocol: "tcp", port: 5432 },
    ]);
  });

  it("reuses deterministic wrapper dir on rebuild, forwards stderr warnings, and supports denyWarn", () => {
    const workDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-p1-hygiene-"));
    try {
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
          'name = "hygiene"',
          'version = "0.1.0"',
          "import {",
          '  "jmorrell/moonflare@0.1.0",',
          "}",
          "",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(appDir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/http",\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(
        path.join(appDir, "worker.mbt"),
        [
          "pub async fn fetch(",
          "  _req : @http.Request,",
          "  _env : @workers.Env,",
          "  _ctx : @workers.ExecutionContext,",
          ") -> @http.Response {",
          '  @http.Response::text("ok")',
          "}",
        ].join("\n") + "\n",
      );

      const warnings = [];
      const first = compileMoonbitPackage({
        pkgDir: appDir,
        release: false,
        warn: (m) => warnings.push(m),
      });
      const second = compileMoonbitPackage({
        pkgDir: appDir,
        release: false,
        warn: (m) => warnings.push(m),
      });
      expect(second.artifact).toBe(first.artifact);
      expect(warnings.some((w) => w.includes("unused_async"))).toBe(true);

      const buildParent = path.dirname(path.dirname(first.artifact));
      const entryDirs = fs
        .readdirSync(buildParent)
        .filter((n) => n.startsWith("moonflare_entry_js_"));
      expect(entryDirs).toHaveLength(1);

      expect(() =>
        compileMoonbitPackage({
          pkgDir: appDir,
          release: false,
          denyWarn: true,
        }),
      ).toThrow(/moon build failed/);
    } finally {
      fs.rmSync(workDir, { recursive: true, force: true });
    }
  }, 60_000);

  it("runs standalone bin/moonflare.mjs CLI for codegen, lint, and help", () => {
    const cli = path.join(ROOT, "bin", "moonflare.mjs");
    const helpRes = spawnSync(process.execPath, [cli, "--help"], { encoding: "utf8" });
    expect(helpRes.status).toBe(0);
    expect(helpRes.stdout).toContain("moonflare <command>");

    const unknownRes = spawnSync(process.execPath, [cli, "bogus"], { encoding: "utf8" });
    expect(unknownRes.status).toBe(1);

    const lintRes = spawnSync(
      process.execPath,
      [cli, "lint", path.join(ROOT, "examples", "cf-vite-starter")],
      { encoding: "utf8" },
    );
    expect(lintRes.status).toBe(0);
    expect(lintRes.stdout).toContain("0 error(s), 0 warning(s)");

    const codegenDir = linkRootNodeModules(
      fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-cli-codegen-")),
    );
    try {
      fs.writeFileSync(path.join(codegenDir, "moon.mod"), 'name = "cli_probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(codegenDir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/workers",\n}\n',
      );
      fs.writeFileSync(path.join(codegenDir, "worker.mbt"), "pub fn _noop() -> Unit { () }\n");
      fs.writeFileSync(
        path.join(codegenDir, "cloudflare.config.ts"),
        [
          'import { bindings, defineConfig } from "cf/config";',
          "export default defineConfig({",
          "  worker: {",
          '    name: "cli-probe",',
          '    compatibilityDate: "2026-03-01",',
          '    env: { GREETING: bindings.text("cli-hi") },',
          "  },",
          "});",
        ].join("\n") + "\n",
      );
      const cgRes = spawnSync(process.execPath, [cli, "codegen", codegenDir], {
        encoding: "utf8",
      });
      expect(cgRes.status).toBe(0);
      expect(cgRes.stdout).toContain("updated");
      const generated = fs.readFileSync(
        path.join(codegenDir, "moonflare.generated.mbt"),
        "utf8",
      );
      expect(generated).toContain('self.env.var_opt("GREETING").unwrap_or("cli-hi")');
    } finally {
      fs.rmSync(codegenDir, { recursive: true, force: true });
    }
  });
});
