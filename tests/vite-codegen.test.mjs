import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { moonflare, moonflareJs, moonflareWasm } from "../vite-plugin/index.mjs";
import {
  parseMbti,
  discoverPackage,
  parseMoonPkgImports,
  appEnvOwnerAlias,
  enrichType,
} from "../vite-plugin/mbti.mjs";
import { generateMoonflareTypes } from "../vite-plugin/codegen.mjs";
import {
  parseConfigExports,
  parseEnvBindings,
  qualifyType,
  renderDurableObjectMoonbitCode,
  renderServiceEntrypointMoonbitCode,
  validateCloudflareConfigExports,
} from "../vite-plugin/durable-objects.mjs";
import { detectUsedBindings } from "../vite-plugin/optimize.mjs";
import {
  applyServerWatchConfig,
  compileMoonbitPackage,
  createZeroBoilerplateWrapper,
  findBuildRoot,
  withModuleBuildLock,
  withMoonPath,
  maskMoonbitLiteralsAndComments,
  maskInactiveTargetItems,
  stripJsComments,
  extractBalancedBlock,
  extractCallArgs,
  findBlockAfterKey,
  findWorkerScopedBlock,
  parseWorkerName,
  parseCallObjectProps,
  validateJsIdentifiers,
  WATCH_IGNORE_PATTERNS,
} from "../vite-plugin/shared.mjs";
import { readWasmModuleInfo, renderStandaloneWasmModule } from "../vite-plugin/wasm.mjs";
import { mergeConfig } from "vite";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const DO_RPC_DIR = path.join(ROOT, "examples", "cf-do-rpc");
const DO_SQLITE_DIR = path.join(ROOT, "examples", "cf-do-sqlite");
const MODULE_NAME = "jmorrell/moonflare";

describe("moonflare/vite/js and moonflare/vite/wasm plugins", () => {
  it("moonflareJs returns a native-JS Vite plugin", () => {
    const plugin = moonflareJs();
    expect(plugin.name).toBe("moonflare:js");
    expect(plugin.enforce).toBe("pre");
    expect(typeof plugin.load).toBe("function");
    expect(typeof plugin.config).toBe("function");
    expect(typeof plugin.handleHotUpdate).toBe("function");
  });

  it("moonflareWasm returns a Wasm Vite plugin (default wasm-gc)", () => {
    const plugin = moonflareWasm();
    expect(plugin.name).toBe("moonflare:wasm");
    expect(plugin.enforce).toBe("pre");
    expect(typeof plugin.load).toBe("function");
  });

  it("moonflareWasm honours an explicit `wasm` target", () => {
    expect(() => moonflareWasm({ target: "wasm" })).not.toThrow();
    expect(() => moonflareWasm({ target: "wasm-gc" })).not.toThrow();
    expect(() => moonflareWasm({ target: "js" })).toThrow(/wasm-gc/);
  });

  it("moonflare() routes to the correct dedicated plugin", () => {
    expect(moonflare({ target: "js" }).name).toBe("moonflare:js");
    expect(moonflare({ target: "wasm-gc" }).name).toBe("moonflare:wasm");
    expect(moonflare({ target: "wasm" }).name).toBe("moonflare:wasm");
    expect(moonflare().name).toBe("moonflare:js");
  });

  it("load() ignores non-.mbt ids", () => {
    const jsPlugin = moonflareJs();
    const wasmPlugin = moonflareWasm();
    const ctx = { addWatchFile() {} };
    expect(jsPlugin.load.call(ctx, "/x/y.js")).toBeNull();
    expect(wasmPlugin.load.call(ctx, "/x/y.ts")).toBeNull();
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
      moduleRoot: ROOT,
      moduleName: MODULE_NAME,
      pkgDir: DO_RPC_DIR,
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
    expect(increment.params[1].type).toBe("Int32");
    expect(increment.returnType).toBe("Int32");
  });

  it("discoverPackage finds the Notes DO with typed RPC methods", () => {
    const { durableObjects } = discoverPackage({
      moduleRoot: ROOT,
      moduleName: MODULE_NAME,
      pkgDir: DO_SQLITE_DIR,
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
  it("emits a double-checked block_concurrency_while instance getter", () => {
    const { durableObjects } = discoverPackage({
      moduleRoot: ROOT,
      moduleName: MODULE_NAME,
      pkgDir: DO_SQLITE_DIR,
    });
    const { helperBlocks } = renderDurableObjectMoonbitCode({
      durableObjects,
      userAlias: "cf-do-sqlite",
    });
    const source = helperBlocks.join("\n\n");
    expect(source).toContain("block_concurrency_while");
    expect(source).toContain("mf_do_Notes_instances.get(ctx.do_id)");
    // The getter double-checks the cache INSIDE block_concurrency_while AND
    // compares incarnation so recreated DO instances re-run init().
    const occurrences = source.split("mf_do_Notes_instances.get(ctx.do_id)").length - 1;
    expect(occurrences).toBeGreaterThanOrEqual(2);
    const incChecks = source.split("if inc == ctx.incarnation => inst").length - 1;
    expect(incChecks).toBeGreaterThanOrEqual(2);
    expect(source).toContain("mf_do_Notes_instances.set(ctx.do_id, (ctx.incarnation, inst))");
    expect(source).toContain("@bindings.DurableObject::init(ctx, env)");
  });

  it("uses generic @json.from_json / ToJson::to_json marshaling", () => {
    const { durableObjects } = discoverPackage({
      moduleRoot: ROOT,
      moduleName: MODULE_NAME,
      pkgDir: DO_SQLITE_DIR,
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
    fs.writeFileSync(
      path.join(dir, "moon.mod"),
      'name = "testprobe"\nversion = "0.1.0"\n',
    );
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        '  "testprobe/notes",',
        '  "jmorrell/moonflare/src/bindings",',
        '  "jmorrell/moonflare/src/runtime",',
        '  "jmorrell/moonflare/src/http",',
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
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @runtime.ExecutionContext) -> @http.Response {",
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
        "",
      ].join("\n"),
    );
    fs.mkdirSync(path.join(dir, "notes"));
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/src/bindings",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "",
        "pub impl @bindings.DurableObject for Notes with init(ctx, _env) {",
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

  it("produces typed AppEnv, NotesNamespace, and NotesStub with typed create_note", () => {
    const dir = createScratchPackage();
    try {
      const result = generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(result.changed).toBe(true);
      expect(result.durableObjects.map((d) => d.name)).toEqual(["Notes"]);

      const content = result.content;
      expect(content).toContain("pub struct AppEnv {");
      expect(content).toContain("pub fn AppEnv::from(raw_env : @runtime.Env) -> AppEnv");
      expect(content).toContain("pub fn AppEnv::notes(self : AppEnv) -> NotesNamespace");
      expect(content).toContain("pub struct NotesNamespace {");
      expect(content).toContain("pub struct NotesStub {");
      expect(content).toContain("pub fn NotesNamespace::get_by_name(");
      expect(content).toContain("pub async fn NotesStub::create_note(");
      expect(content).toContain("title : String,");
      expect(content).toContain("body : String,");
      expect(content).toContain('self.stub.rpc("create_note"');

      // AppEnv accessor for text -> var_required
      expect(content).toContain(
        "pub async fn AppEnv::greeting(self : AppEnv) -> String raise @runtime.HostError",
      );
      expect(content).toContain('self.env.var_required("GREETING")');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("only overwrites the generated file when contents change", () => {
    const dir = createScratchPackage();
    try {
      const first = generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(first.changed).toBe(true);
      const second = generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(second.changed).toBe(false);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("fallback to @bindings.DurableObjectNamespace when the DO is not discovered", () => {
    const dir = createScratchPackage();
    try {
      // Rename the exportName to an undiscovered class.
      const cfg = fs.readFileSync(path.join(dir, "cloudflare.config.ts"), "utf8");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        cfg.replace('exportName: "Notes"', 'exportName: "Ghost"'),
      );
      const result = generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "testprobe",
      });
      expect(result.content).toContain(
        "pub fn AppEnv::notes(self : AppEnv) -> @bindings.DurableObjectNamespace",
      );
      // Typed stubs are still generated for every discovered DO, so the
      // accessor fallback is the generic namespace even though `NotesStub`
      // exists independently.
      expect(result.content).toContain("pub struct NotesStub {");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

// ---------------------------------------------------------------------------
// Real regression tests (Wave 2 hardening)
// ---------------------------------------------------------------------------

describe(".mbti parser parses all public functions in src/bindings/pkg.generated.mbti", () => {
  it("parses 100% of public functions incl. tuple & labelled-optional params", () => {
    const text = fs.readFileSync(
      path.join(ROOT, "src", "bindings", "pkg.generated.mbti"),
      "utf8",
    );
    const expectedCount = text
      .split("\n")
      .filter((line) => /^pub\s+(?:async\s+)?fn\b/.test(line)).length;
    const parsed = parseMbti(text);
    expect(expectedCount).toBeGreaterThanOrEqual(128);
    expect(parsed.values.length + parsed.methods.length).toBe(expectedCount);

    const putUrl = parsed.methods.find(
      (m) => m.struct === "Cache" && m.name === "put_url",
    );
    expect(putUrl).toBeTruthy();
    expect(putUrl.params).toEqual([
      "Self",
      "String",
      "status? : Int32",
      "headers? : Array[(String, String)]",
      "body? : Bytes",
    ]);
    expect(putUrl.returnType).toBe("Unit");

    const stubFetch = parsed.methods.find(
      (m) => m.struct === "DurableObjectStub" && m.name === "fetch",
    );
    expect(stubFetch.params).toEqual([
      "Self",
      "String",
      "http_method? : String",
      "headers? : Array[(String, String)]",
      "body? : Bytes",
    ]);

    const sendBatch = parsed.methods.find(
      (m) => m.struct === "QueueProducer" && m.name === "send_batch",
    );
    expect(sendBatch.params).toEqual(["Self", "Array[(@json.Json, String, Int32?)]"]);
    expect(sendBatch.returnType).toBe("Unit");

    // Generic methods are marked generic (and thus excluded as RPC methods).
    const firstAs = parsed.methods.find((m) => m.name === "first_as");
    expect(firstAs.generic).toBe(true);
  });
});

describe("cloudflare.config.{ts,js} parser (real @cloudflare/config API)", () => {
  it("parses the real examples (ENV_TAG, COUNTER, NOTES) with multiline bindings", () => {
    const rpc = fs.readFileSync(path.join(DO_RPC_DIR, "cloudflare.config.ts"), "utf8");
    const rpcEnv = parseEnvBindings(rpc);
    expect(rpcEnv.map((e) => e.key).sort()).toEqual(["COUNTER", "ENV_TAG"]);
    const counter = rpcEnv.find((e) => e.key === "COUNTER");
    expect(counter.kind).toBe("durableObject");
    expect(counter.args).toContain('exportName: "Counter"');

    const sqlite = fs.readFileSync(
      path.join(DO_SQLITE_DIR, "cloudflare.config.ts"),
      "utf8",
    );
    const notes = parseEnvBindings(sqlite).find((e) => e.key === "NOTES");
    expect(notes.kind).toBe("durableObject");
    expect(notes.args).toContain('exportName: "Notes"');
  });

  it("supports bindings.worker/service, analyticsEngine aliases, URLs & migration entries", () => {
    const cfg = [
      'import { bindings, defineConfig, exports } from "cf/config";',
      "export default defineConfig({",
      "  worker: {",
      '    name: "demo",',
      "    env: {",
      '      API_ORIGIN: bindings.text("https://api.example.com"),',
      "      AUTH: bindings.worker({",
      '        worker: "auth-worker",',
      '        exportName: "AuthService",',
      "      }),",
      '      SVC: bindings.service({ entrypoint: "AuthService" }),',
      '      ANALYTICS: bindings.analyticsEngineDataset({ name: "metrics" }),',
      '      ANALYTICS2: bindings.analyticsEngine({ dataset: "metrics2" }),',
      "    },",
      "    exports: {",
      '      AuthService: exports.worker({ cache: { enabled: true } }),',
      '      Alt: exports.entrypoint({}),',
      '      OldCounter: exports.durableObject({ state: "deleted" }),',
      "      Gone: exports.durableObject({ deleted: true }),",
      '      "Quoted": exports.durableObject({ storage: "sqlite" }),',
      "    },",
      "  },",
      "});",
    ].join("\n");

    const env = parseEnvBindings(cfg);
    expect(env.find((e) => e.key === "API_ORIGIN").args).toBe(
      '"https://api.example.com"',
    );
    // bindings.worker({ exportName }) normalizes to `service`.
    expect(env.find((e) => e.key === "AUTH").kind).toBe("service");
    // bindings.service({ entrypoint }) normalizes to `service` too.
    expect(env.find((e) => e.key === "SVC").kind).toBe("service");
    // Analytics Engine aliases.
    expect(env.find((e) => e.key === "ANALYTICS").kind).toBe("analyticsEngine");
    expect(env.find((e) => e.key === "ANALYTICS2").kind).toBe("analyticsEngine");

    const exportsParsed = parseConfigExports(cfg);
    const kinds = exportsParsed.map((e) => [e.key, e.kind]);
    expect(kinds).toContainEqual(["AuthService", "worker"]);
    expect(kinds).toContainEqual(["Alt", "entrypoint"]);
    expect(kinds).toContainEqual(["Quoted", "durableObject"]);
    expect(kinds).toContainEqual(["OldCounter", "durableObject"]);
    expect(kinds).toContainEqual(["Gone", "durableObject"]);
  });

  it("skips historical migration entries but validates live exports", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-exports-"));
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          "export default {",
          "  worker: {",
          "    exports: {",
          '      Live: exports.durableObject({ storage: "sqlite" }),',
          '      OldCounter: exports.durableObject({ state: "deleted" }),',
          "      Gone: exports.durableObject({ deleted: true }),",
          "    },",
          "  },",
          "};",
        ].join("\n"),
      );
      // `Live` is not implemented → throws.
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dir, allDoNames: [] }),
      ).toThrow(/declares Durable Object export "Live"/);
      // Once `Live` exists, the migration entries are skipped.
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dir, allDoNames: ["Live"] }),
      ).not.toThrow();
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
      'import {\n  "jmorrell/moonflare/src/bindings",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "counter.mbt"),
      [
        "pub struct Counter {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "pub impl @bindings.DurableObject for Counter with init(ctx, _env) {",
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
        '  "jmorrell/moonflare/src/bindings",',
        "}",
        "// Types and methods",
        "pub struct Counter {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "pub async fn Counter::increment(Self, String) -> String",
        "pub async fn Counter::deleted_method(Self) -> Int32",
        "pub impl @bindings.DurableObject for Counter",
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
    const dir = path.join(ROOT, name);
    fs.mkdirSync(path.join(dir, "notes"), { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        `  "jmorrell/moonflare/${name}/notes",`,
        '  "jmorrell/moonflare/src/bindings",',
        '  "jmorrell/moonflare/src/runtime",',
        '  "jmorrell/moonflare/src/http",',
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub using @notes { type Notes }",
        "",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @runtime.ExecutionContext) -> @http.Response raise Error {",
        '  let _ = @bindings.fetch("https://example.com")',
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/src/bindings",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "pub impl @bindings.DurableObject for Notes with init(ctx, _env) {",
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

  it("generated moonflare.generated.mbt + entry.mbt compile with 0 warnings on js/wasm-gc/wasm", () => {
    withModuleBuildLock(ROOT, () => {
      const { dir } = createProbePackage();
      try {
        for (const target of ["js", "wasm-gc", "wasm"]) {
          generateMoonflareTypes({
            pkgDir: dir,
            moduleRoot: ROOT,
            moduleName: MODULE_NAME,
            target,
          });

          const { handlers, durableObjects, serviceEntrypoints, importedAliases } =
            discoverPackage({ moduleRoot: ROOT, moduleName: MODULE_NAME, pkgDir: dir, target });
          expect(durableObjects.map((d) => d.name)).toEqual(["Notes"]);

          const wrapper = createZeroBoilerplateWrapper({
            moduleRoot: ROOT,
            moduleName: MODULE_NAME,
            pkgDir: dir,
            target,
            handlers,
            durableObjects,
            serviceEntrypoints,
            importedAliases,
          });
          try {
            const pkgRes = runMoonCheck(path.basename(dir), target);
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

describe("detectUsedBindings keeps outbound fetch + TCP sockets", () => {
  function createSocketProbe() {
    const name = `moonflare_w2_sock_${process.pid}_${Math.random()
      .toString(36)
      .slice(2, 8)}`;
    const dir = path.join(ROOT, name);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        '  "jmorrell/moonflare/src/http",',
        '  "jmorrell/moonflare/src/runtime",',
        '  "jmorrell/moonflare/src/bindings",',
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub async fn fetch(req : @http.Request, env : @runtime.Env, ctx : @runtime.ExecutionContext) -> @http.Response raise Error {",
        '  let _ = @bindings.fetch("https://example.com")',
        '  let _ = @bindings.connect_tcp("example.com", 443)',
        "  let _ = (req, env, ctx)",
        '  @http.Response::text("ok")',
        "}",
      ].join("\n"),
    );
    return { dir, name };
  }

  it("detects fetch and sockets groups from compiled Wasm/WasmGC artifacts (including release + wasm-opt)", () => {
    const { dir } = createSocketProbe();
    try {
      for (const target of ["wasm-gc", "wasm"]) {
        const result = compileMoonbitPackage({
          pkgDir: dir,
          target,
          release: true,
          wasmOpt: true,
        });
        const groups = detectUsedBindings(result.artifact, {
          durableObjects: [],
        });
        expect(groups, `target=${target} release+wasmOpt groups`).toContain("fetch");
        expect(groups, `target=${target} release+wasmOpt groups`).toContain("sockets");
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

// ---------------------------------------------------------------------------
// Wave 2 Round 3 regression tests
// ---------------------------------------------------------------------------

describe("moonfmt `with fn` trait impl syntax", () => {
  function createMoonfmtDo() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-moonfmt-"));
    fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
    fs.writeFileSync(
      path.join(dir, "alarm.mbt"),
      [
        "pub struct Alarm {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "pub impl @bindings.DurableObject for Alarm with fn init(ctx, _env) {",
        "  { ctx, }",
        "}",
        "pub impl @bindings.DurableObject for Alarm with fn alarm(self) {",
        "  ignore(self)",
        "}",
        "pub impl @bindings.DurableObject for Alarm with fn web_socket_message(self, _ws, _msg) {",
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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter {",
          "  ctx : @bindings.DurableObjectContext",
          "}",
          "pub impl @bindings.DurableObject for Counter with init(ctx, _env) {",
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
          "  ctx : @bindings.DurableObjectContext",
          "}",
          "pub struct Ghost {",
          "  x : Int32",
          "}",
          "pub async fn Counter::items(Self) -> Array[String]",
          "pub async fn Counter::maybe(Self, Int) -> Int",
          "pub impl @bindings.DurableObject for Counter",
          "pub impl @bindings.DurableObject for Ghost",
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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter {",
          "  ctx : @bindings.DurableObjectContext",
          "}",
          "pub impl @bindings.DurableObject for Counter with init(ctx, _env) {",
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
          "  ctx : @bindings.DurableObjectContext",
          "}",
          "pub async fn Counter::get(Self) -> @json.Json",
          "pub async fn Counter::tags(Self) -> Array[Int]",
          "pub impl @bindings.DurableObject for Counter",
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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          'let s = "pub async fn fetch(req, env : AppEnv, ctx)"',
          'let t = "pub struct Fake { x : Int }"',
          'let u = "pub impl @bindings.DurableObject for Fake"',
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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
      fs.writeFileSync(
        path.join(dir, "gated.mbt"),
        [
          '#cfg(target="js")',
          "pub struct JsOnly {",
          "  ctx : @bindings.DurableObjectContext",
          "}",
          '#cfg(target="js")',
          "pub impl @bindings.DurableObject for JsOnly with init(ctx, _env) {",
          "  { ctx, }",
          "}",
          '#cfg(any(target="wasm", target="wasm-gc"))',
          "pub struct WasmOnly {",
          "  ctx : @bindings.DurableObjectContext",
          "}",
          '#cfg(any(target="wasm", target="wasm-gc"))',
          "pub impl @bindings.DurableObject for WasmOnly with init(ctx, _env) {",
          "  { ctx, }",
          "}",
        ].join("\n"),
      );
      const js = discoverPackage({ moduleRoot: dir, moduleName: "mf", pkgDir: dir, target: "js" });
      expect(js.durableObjects.map((d) => d.name)).toContain("JsOnly");
      expect(js.durableObjects.map((d) => d.name)).not.toContain("WasmOnly");
      const wasm = discoverPackage({ moduleRoot: dir, moduleName: "mf", pkgDir: dir, target: "wasm" });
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
      '  "jmorrell/moonflare/src/bindings",',
      '  "jmorrell/moonflare/src/runtime",',
      '  "jmorrell/moonflare/src/http",',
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
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @runtime.ExecutionContext) -> @http.Response {",
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
      ].join("\n"),
    );
    fs.mkdirSync(path.join(dir, "notes"));
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/src/bindings",\n  "probe/models" @models,\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "pub impl @bindings.DurableObject for Notes with init(ctx, _env) {",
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

  it("records subpackage importMap and generates @models.Item-qualified stubs", () => {
    const dir = createCrossPkg();
    try {
      const result = generateMoonflareTypes({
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

  it("validateGeneratedImports throws a clear error on a missing exact alias", () => {
    const dir = createCrossPkg({ withModelsImport: false });
    try {
      expect(() =>
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).toThrow(/@models/);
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
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/http",',
          "}",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub async fn fetch(req : @http.Request, env : @lib.AppEnv, ctx : @runtime.ExecutionContext) -> @http.Response {",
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

describe("cloudflare.config token-aware parsing", () => {
  it("skips strings, supports quoted keys + generics, and classifies migration states", () => {
    const cfg = [
      'import { bindings, defineConfig, exports } from "cf/config";',
      'const host = "example.com";',
      "const url = `https://${host}/path`;",
      "export default defineConfig({",
      "  worker: {",
      '    name: "demo",',
      "    env: {",
      '      "KV": bindings.kv(),',
      "      Q: bindings.queue<Message>(),",
      '      FAKE: bindings.text("FAKE: bindings.kv()"),',
      "      SECRET: bindings.secret(),",
      '      REMOTE: bindings.worker({ service: "remote", exportName: "X" }),',
      "    },",
      "    exports: {",
      '      Old: exports.durableObject({ state: \'deleted\' }),',
      '      Expecting: exports.durableObject({ state: "expecting-transfer", transferFrom: "a", storage: "sqlite" }),',
      "    },",
      "  },",
      "});",
    ].join("\n");

    const env = parseEnvBindings(cfg);
    expect(env.map((e) => e.key)).toEqual(["KV", "Q", "FAKE", "SECRET", "REMOTE"]);
    expect(env.find((e) => e.key === "KV").kind).toBe("kv");
    expect(env.find((e) => e.key === "Q").kind).toBe("queue");
    expect(env.find((e) => e.key === "FAKE").kind).toBe("text");
    expect(env.find((e) => e.key === "SECRET").kind).toBe("secret");
    expect(env.find((e) => e.key === "REMOTE").kind).toBe("service");

    // `${host}` template interpolation is preserved by stripJsComments.
    expect(stripJsComments(cfg)).toContain("`https://${host}/path`");

    const exported = parseConfigExports(cfg);
    expect(exported.map((e) => e.key)).toEqual(["Old", "Expecting"]);

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-mig-"));
    try {
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        [
          'import { exports } from "cf/config";',
          "export default {",
          "  worker: {",
          "    exports: {",
          '      Old: exports.durableObject({ state: \'deleted\' }),',
          '      Expecting: exports.durableObject({ state: "expecting-transfer", transferFrom: "a", storage: "sqlite" }),',
          "    },",
          "  },",
          "};",
        ].join("\n"),
      );
      // `Expecting` is live → validates (throws because it's not implemented).
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dir, allDoNames: [] }),
      ).toThrow(/declares Durable Object export "Expecting"/);
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dir, allDoNames: ["Expecting"] }),
      ).not.toThrow();
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("prefers the worker: { ... } scope so strings outside it never match", () => {
    const cfg = [
      'const fake = "exports: { fake }";',
      "export default {",
      "  worker: {",
      "    env: {",
      "      KV: bindings.kv(),",
      "    },",
      "  },",
      "};",
    ].join("\n");
    const env = parseEnvBindings(cfg);
    expect(env.map((e) => e.key)).toEqual(["KV"]);
    const exported = parseConfigExports(cfg);
    expect(exported).toEqual([]);
  });
});

describe("standalone .mbt?wasm compute mode", () => {
  function createComputeProbe() {
    const name = `moonflare_w2_compute_${process.pid}_${Math.random().toString(36).slice(2, 8)}`;
    const dir = path.join(ROOT, name);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        '  "moonbitlang/core/json",',
        "}",
        'pkgtype(kind: "foreign_library")',
        "options(",
        "  link: {",
        '    "wasm-gc": { "export-memory-name": "memory", "use-js-builtin-string": true, "imported-string-constants": "wasm:js/string-constants" },',
        '    "wasm": { "export-memory-name": "memory", "heap-start-address": 131072 },',
        "  },",
        ")",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "compute.mbt"),
      [
        '#export_name("fetch")',
        "pub fn fetch() -> Int32 { 42 }",
        '#export_name("add")',
        "pub fn add(a : Int32, b : Int32) -> Int32 { a + b }",
        'pub fn greet(name : String) -> String { "hello " + name }',
      ].join("\n"),
    );
    return { dir, name };
  }

  it("does not worker-wrap a compute package with pub fn fetch()", () => {
    const { dir } = createComputeProbe();
    try {
      const result = compileMoonbitPackage({
        pkgDir: dir,
        target: "wasm-gc",
        release: false,
        wasmOpt: false,
        computeMode: true,
      });
      expect(result.artifact).not.toContain("moonflare_entry_");
      expect(result.durableObjects).toEqual([]);
      expect(result.serviceEntrypoints).toEqual([]);
      // js-string builtins are allowed → render must not throw and exports functions.
      const out = renderStandaloneWasmModule(result.artifact);
      expect(out).toContain("new WebAssembly.Instance(wasmModule)");
      expect(out).toContain("export const fetch = __exports.fetch;");
      expect(out).toContain("export const add = __exports.add;");
      expect(out).not.toContain("createWorker");
      expect(out).toContain("export default __exports;");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("readWasmModuleInfo accepts valid js-string builtins and rejects invalid builtins + mf imports", () => {
    const validBytes = buildWasmModule({
      imports: [
        { module: "wasm:js-string", name: "length", kind: "function", params: [0x6f], results: [0x7f] },
        { module: "wasm:js/string-constants", name: "bar", kind: "global", valType: 0x6f, mutable: false },
      ],
      exports: ["add"],
    });
    const tmp = path.join(os.tmpdir(), `moonflare-wasm-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmp, validBytes);
    try {
      const info = readWasmModuleInfo(tmp);
      const mods = info.imports.map((i) => i.module);
      expect(mods).toContain("wasm:js-string");
      expect(mods).toContain("wasm:js/string-constants");
      expect(() => renderStandaloneWasmModule(tmp)).not.toThrow();
    } finally {
      fs.rmSync(tmp, { force: true });
    }

    // Invalid wasm:js-string function name ("foo") must be rejected.
    const badFnBytes = buildWasmModule({
      imports: [{ module: "wasm:js-string", name: "foo", kind: "function" }],
      exports: ["add"],
    });
    const tmpBadFn = path.join(os.tmpdir(), `moonflare-wasm-badfn-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmpBadFn, badFnBytes);
    try {
      expect(() => renderStandaloneWasmModule(tmpBadFn)).toThrow(/unsupported builtin imports/);
    } finally {
      fs.rmSync(tmpBadFn, { force: true });
    }

    // Invalid wasm:js/string-constants encoded as a function (not immutable externref global) must be rejected.
    const badConstFnBytes = buildWasmModule({
      imports: [{ module: "wasm:js/string-constants", name: "bar", kind: "function" }],
      exports: ["add"],
    });
    const tmpBadConstFn = path.join(os.tmpdir(), `moonflare-wasm-badcfn-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmpBadConstFn, badConstFnBytes);
    try {
      expect(() => renderStandaloneWasmModule(tmpBadConstFn)).toThrow(/Unable to parse|unsupported builtin/);
    } finally {
      fs.rmSync(tmpBadConstFn, { force: true });
    }

    // Invalid wasm:js/string-constants as mutable global or i32 global must be rejected.
    const badConstMutBytes = buildWasmModule({
      imports: [{ module: "wasm:js/string-constants", name: "bar", kind: "global", valType: 0x6f, mutable: true }],
      exports: ["add"],
    });
    const tmpBadMut = path.join(os.tmpdir(), `moonflare-wasm-badmut-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmpBadMut, badConstMutBytes);
    try {
      expect(() => renderStandaloneWasmModule(tmpBadMut)).toThrow(/Unable to parse|unsupported builtin/);
    } finally {
      fs.rmSync(tmpBadMut, { force: true });
    }

    // Invalid wasm:js-string.length with wrong signature () -> () must be rejected.
    const badSigBytes = buildWasmModule({
      imports: [{ module: "wasm:js-string", name: "length", kind: "function" }],
      exports: ["add"],
    });
    const tmpBadSig = path.join(os.tmpdir(), `moonflare-wasm-badsig-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmpBadSig, badSigBytes);
    try {
      expect(() => renderStandaloneWasmModule(tmpBadSig)).toThrow(/Unable to parse|signature/);
    } finally {
      fs.rmSync(tmpBadSig, { force: true });
    }

    const mfBytes = buildWasmModule({
      imports: [{ module: "mf", name: "host_call" }],
      exports: ["add"],
    });
    const tmp2 = path.join(os.tmpdir(), `moonflare-wasm-mf-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmp2, mfBytes);
    try {
      expect(() => renderStandaloneWasmModule(tmp2)).toThrow(/unsupported host namespaces/);
    } finally {
      fs.rmSync(tmp2, { force: true });
    }
  });

  it("guards reserved/invalid JS export names including wasmModule, __instance, and WebAssembly", () => {
    const bytes = buildWasmModule({
      imports: [],
      exports: ["add", "default", "eval", "__exports", "wasmModule", "__instance", "WebAssembly", "1bad"],
    });
    const tmp = path.join(os.tmpdir(), `moonflare-wasm-resv-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmp, bytes);
    try {
      const out = renderStandaloneWasmModule(tmp);
      expect(out).toContain("export const add = __exports.add;");
      expect(out).not.toContain("export const default");
      expect(out).not.toContain("export const eval");
      expect(out).not.toContain("export const __exports");
      expect(out).not.toContain("export const wasmModule");
      expect(out).not.toContain("export const __instance");
      expect(out).not.toContain("export const WebAssembly");
      expect(out).not.toContain("export const 1bad");
    } finally {
      fs.rmSync(tmp, { force: true });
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

  it("refuses to overwrite an unmarked moonflare.generated.mbt unless forced", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-marker-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/src/runtime",\n}\n',
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "// no handlers\n");
      fs.writeFileSync(path.join(dir, "moonflare.generated.mbt"), "// user-owned file\n");
      expect(() =>
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).toThrow(/not generated by MoonFlare/);
      const forced = generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: dir,
        moduleName: "probe",
        force: true,
      });
      expect(forced.content).toContain("// Generated by MoonFlare");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("detectUsedBindings cache.open + independent fetch detection", () => {
  function createCacheProbe() {
    const name = `moonflare_w2_cache_${process.pid}_${Math.random().toString(36).slice(2, 8)}`;
    const dir = path.join(ROOT, name);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        '  "jmorrell/moonflare/src/http",',
        '  "jmorrell/moonflare/src/runtime",',
        '  "jmorrell/moonflare/src/bindings",',
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub async fn fetch(req : @http.Request, env : @runtime.Env, ctx : @runtime.ExecutionContext) -> @http.Response raise Error {",
        '  let _ = @bindings.cache_open("assets")',
        "  let _ = (req, env, ctx)",
        '  @http.Response::text("ok")',
        "}",
      ].join("\n"),
    );
    return { dir };
  }

  it("detects cache.open without falsely triggering outbound fetch (including release + wasm-opt)", () => {
    const { dir } = createCacheProbe();
    try {
      for (const target of ["wasm-gc", "wasm"]) {
        const result = compileMoonbitPackage({
          pkgDir: dir,
          target,
          release: true,
          wasmOpt: true,
        });
        const groups = detectUsedBindings(result.artifact, { durableObjects: [] });
        expect(groups).toContain("cache");
        expect(groups).not.toContain("fetch");
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("REAL moon check --deny-warn (rich cross-package probe, all 3 targets)", () => {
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
    const dir = path.join(ROOT, name);
    fs.mkdirSync(path.join(dir, "notes"), { recursive: true });
    fs.writeFileSync(
      path.join(dir, "moon.pkg"),
      [
        "import {",
        `  "jmorrell/moonflare/${name}/notes",`,
        '  "jmorrell/moonflare/src/bindings",',
        '  "jmorrell/moonflare/src/runtime",',
        '  "jmorrell/moonflare/src/http",',
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "worker.mbt"),
      [
        "pub using @notes { type Notes }",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @runtime.ExecutionContext) -> @http.Response raise Error {",
        '  let _ = @bindings.fetch("https://example.com")',
        "  let _ = (req, env, ctx)",
        "  @http.Response::not_found()",
        "}",
        "pub async fn scheduled(event : @bindings.ScheduledEvent, env : AppEnv, ctx : @runtime.ExecutionContext) -> Unit raise Error {",
        '  let _ = @bindings.fetch("https://example.com")',
        "  let _ = (event, env, ctx)",
        "}",
        "pub struct Greeter {",
        "  ctx : @runtime.ExecutionContext",
        "}",
        "pub impl @bindings.WorkerEntrypoint for Greeter with init(ctx, _env) {",
        "  { ctx, }",
        "}",
        "pub async fn Greeter::hello(self : Greeter, name : String, limit? : Int32) -> Json raise Error {",
        '  let _ = @bindings.fetch("https://example.com")',
        "  let _ = (self, name, limit)",
        "  Json::null()",
        "}",
      ].join("\n"),
    );
    fs.writeFileSync(
      path.join(dir, "notes", "moon.pkg"),
      'import {\n  "jmorrell/moonflare/src/bindings",\n}\n',
    );
    fs.writeFileSync(
      path.join(dir, "notes", "notes.mbt"),
      [
        "pub struct Notes {",
        "  ctx : @bindings.DurableObjectContext",
        "}",
        "pub impl @bindings.DurableObject for Notes with init(ctx, _env) {",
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

  it("compiles cross-package types, WorkerEntrypoint, AppEnv on fetch+scheduled, and optional-labelled RPC params", () => {
    withModuleBuildLock(ROOT, () => {
      const { dir } = createRichProbePackage();
      try {
        for (const target of ["js", "wasm-gc", "wasm"]) {
          generateMoonflareTypes({
            pkgDir: dir,
            moduleRoot: ROOT,
            moduleName: MODULE_NAME,
            target,
          });

          const { handlers, durableObjects, serviceEntrypoints, importedAliases } =
            discoverPackage({ moduleRoot: ROOT, moduleName: MODULE_NAME, pkgDir: dir, target });
          expect(durableObjects.map((d) => d.name)).toEqual(["Notes"]);
          expect(serviceEntrypoints.map((s) => s.name)).toEqual(["Greeter"]);
          expect(handlers.fetchUsesAppEnv).toBe(true);
          expect(handlers.scheduledUsesAppEnv).toBe(true);

          const wrapper = createZeroBoilerplateWrapper({
            moduleRoot: ROOT,
            moduleName: MODULE_NAME,
            pkgDir: dir,
            target,
            handlers,
            durableObjects,
            serviceEntrypoints,
            importedAliases,
          });
          try {
            const pkgRes = runMoonCheck(path.basename(dir), target);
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
  it("P1-R3-01: detects WasmGC string-constant fetch import via raw binary fallback", () => {
    const tmp = path.join(os.tmpdir(), `moonflare-opt-fallback-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    // Invalid/uncompilable Wasm buffer that contains the raw WasmGC string-constant fetch import bytes.
    fs.writeFileSync(tmp, Buffer.concat([Buffer.from("\x00asm\x99\x00\x00\x00"), Buffer.from("\x18wasm:js/string-constants\x05fetch", "utf8")]));
    try {
      expect(detectUsedBindings(tmp)).toContain("fetch");
    } finally {
      fs.rmSync(tmp, { force: true });
    }
  });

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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Counter with init(ctx, _env) { { ctx, } }",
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
          "pub struct Counter { ctx : @bindings.DurableObjectContext }",
          "pub async fn Counter::get_items(Self, @old.Item) -> Array[@old.Item?]",
          "pub impl @bindings.DurableObject for Counter",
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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/bindings",\n}\n');
      fs.writeFileSync(
        path.join(dir, "counter.mbt"),
        [
          "pub struct Counter { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Counter with init(ctx, _env) { { ctx, } }",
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
          'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/http", "jmorrell/moonflare/src/runtime" }',
          'options(targets: { "js_only.mbt": ["js"], "non_js.mbt": ["not", "js"] })',
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "js_only.mbt"),
        [
          "pub struct JsOnly { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for JsOnly with init(ctx, _env) { { ctx, } }",
        ].join("\n"),
      );
      fs.writeFileSync(
        path.join(dir, "non_js.mbt"),
        [
          "pub struct NonJs { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for NonJs with init(ctx, _env) { { ctx, } }",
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
          "pub async fn fetch(req : @http.Request, env : @runtime.Env, ctx : @runtime.ExecutionContext) -> @http.Response {",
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

      for (const t of ["wasm-gc", "wasm"]) {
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
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import { "jmorrell/moonflare/src/bindings" }\n');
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

  it("P1-R3-06: merges subpackage importMaps, detects alias conflicts, picks collision-free userAlias, deduplicates canonical paths, passes raw @runtime.Env to trait init, and rejects unresolved aliases", () => {
    // 1. Subpackage imports @models (worker does NOT import @models): wrapper merges spec.importMap.
    const dir1 = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-subimp-"));
    try {
      fs.writeFileSync(path.join(dir1, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir1, "moon.pkg"),
        'import {\n  "probe/notes",\n  "jmorrell/moonflare/src/bindings",\n}\n',
      );
      fs.writeFileSync(path.join(dir1, "worker.mbt"), "pub using @notes { type Notes }\n");
      fs.mkdirSync(path.join(dir1, "notes"));
      fs.writeFileSync(
        path.join(dir1, "notes", "moon.pkg"),
        'import {\n  "jmorrell/moonflare/src/bindings",\n  "probe/models" @models,\n}\n',
      );
      fs.writeFileSync(
        path.join(dir1, "notes", "notes.mbt"),
        [
          "pub struct LocalRow { id : Int32 }",
          "pub struct Notes { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Notes with init(ctx, _env : @runtime.Env) { { ctx, } }",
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
        // DurableObject::init trait always takes @runtime.Env directly.
        expect(entry).toContain("@bindings.DurableObject::init(ctx, env)");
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
        'import {\n  "probe/library" @mf_user,\n  "jmorrell/moonflare/src/http",\n  "jmorrell/moonflare/src/runtime",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir2, "worker.mbt"),
        "pub async fn fetch(req : @http.Request, env : @mf_user.AppEnv, ctx : @runtime.ExecutionContext) -> @http.Response {\n  let _ = (req, env, ctx)\n  @http.Response::not_found()\n}\n",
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
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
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
        'import { "jmorrell/moonflare/src/bindings", "probe/v1/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(dir3, "sub_a", "a.mbt"),
        [
          "pub struct DoA { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for DoA with init(ctx, _env) { { ctx, } }",
          "pub async fn DoA::get(self : DoA, item : @models.Item) -> @models.Item { let _ = self; item }",
        ].join("\n"),
      );
      fs.mkdirSync(path.join(dir3, "sub_b"));
      fs.writeFileSync(
        path.join(dir3, "sub_b", "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "probe/v2/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(dir3, "sub_b", "b.mbt"),
        [
          "pub struct DoB { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for DoB with init(ctx, _env) { { ctx, } }",
          "pub async fn DoB::get(self : DoB, item : @models.Item) -> @models.Item { let _ = self; item }",
        ].join("\n"),
      );
      expect(() =>
        generateMoonflareTypes({ pkgDir: dir3, moduleRoot: dir3, moduleName: "probe" }),
      ).toThrow(/conflicting package alias "@models"/i);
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
        'import {\n  "jmorrell/moonflare/src/runtime" @rt,\n  "jmorrell/moonflare/src/http",\n}\n',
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
        const runtimeImports = pkg.split('"jmorrell/moonflare/src/runtime"').length - 1;
        expect(runtimeImports).toBe(1);
        expect(entry).toContain("@runtime.AppEnv::from(raw_env)");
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
      fs.writeFileSync(path.join(dir5, "moon.pkg"), 'import { "jmorrell/moonflare/src/bindings" }\n');
      fs.writeFileSync(
        path.join(dir5, "worker.mbt"),
        [
          "pub struct Counter { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Counter with init(ctx, _env) { { ctx, } }",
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

  it("P1-R3-08 & P1-R3-09: quoted structural keys, nested TS generics, template ${`}`}, and remote vs local worker/DO classification", () => {
    const cfg = [
      'import { bindings, defineConfig, exports } from "cf/config";',
      "const remote = { name: 'other' };",
      "export default defineConfig({",
      '  "worker": {',
      '    "name": "demo",',
      '    "env": {',
      '      "KEY": bindings.secret(),',
      "      NESTED_Q: bindings.queue<Envelope<Message>>(),",
      "      FN_Q: bindings.queue<{ id: string; cb: (x: Map<string, number>) => boolean }>(),",
      "      TPL: bindings.text(`prefix ${`}`}`),",
      "      AFTER_TPL: bindings.kv(),",
      "      REMOTE_IDENT: bindings.worker({ worker: remote, exportName: \"Greeter\" }),",
      '      REMOTE_QUOTED: bindings.worker({ "worker": "remote", exportName: "Greeter" }),',
      '      LOCAL_NESTED_PROPS: bindings.worker({ exportName: "Greeter", props: { service: "other" } }),',
      '      LOCAL_BY_NAME: bindings.worker({ worker: "demo", exportName: "Greeter" }),',
      '      LOCAL_SELF: bindings.worker({ "worker": "self", "exportName": "Greeter" }),',
      '      REMOTE_DO_STR: bindings.durableObject({ worker: "other", exportName: "Notes" }),',
      '      REMOTE_DO_IDENT: bindings.durableObject({ worker: remote, exportName: "Notes" }),',
      '      LOCAL_DO_NAME: bindings.durableObject({ worker: "demo", exportName: "Notes" }),',
      '      LOCAL_DO_OMITTED: bindings.durableObject({ exportName: "Notes" }),',
      "    },",
      '    "exports": {',
      '      Broken: exports.worker(),',
      '      Historical: exports.durableObject({ "state": "deleted" }),',
      '      Historical2: exports.durableObject({ "deleted": true }),',
      "    },",
      "  },",
      "});",
    ].join("\n");

    const env = parseEnvBindings(cfg);
    expect(env.map((e) => e.key)).toEqual([
      "KEY",
      "NESTED_Q",
      "FN_Q",
      "TPL",
      "AFTER_TPL",
      "REMOTE_IDENT",
      "REMOTE_QUOTED",
      "LOCAL_NESTED_PROPS",
      "LOCAL_BY_NAME",
      "LOCAL_SELF",
      "REMOTE_DO_STR",
      "REMOTE_DO_IDENT",
      "LOCAL_DO_NAME",
      "LOCAL_DO_OMITTED",
    ]);
    expect(env.find((e) => e.key === "KEY").kind).toBe("secret");
    expect(env.find((e) => e.key === "NESTED_Q").kind).toBe("queue");
    expect(env.find((e) => e.key === "FN_Q").kind).toBe("queue");
    expect(env.find((e) => e.key === "AFTER_TPL").kind).toBe("kv");

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-cfg-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "demo"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/src/bindings",\n  "jmorrell/moonflare/src/runtime",\n  "moonbitlang/core/json",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Notes { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Notes with init(ctx, _env) { { ctx, } }",
          "pub struct Greeter { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Greeter with init(ctx, _env) { { ctx, } }",
          "pub async fn Greeter::hi(self : Greeter) -> String { let _ = self; \"hi\" }",
        ].join("\n"),
      );
      fs.writeFileSync(path.join(dir, "cloudflare.config.ts"), cfg);

      // Historical quoted `"state": "deleted"` and `"deleted": true` are skipped,
      // while quoted `"exports"` catches missing `Broken` WorkerEntrypoint!
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dir, allDoNames: ["Notes"], serviceEntrypointNames: ["Greeter"] }),
      ).toThrow(/declares WorkerEntrypoint export "Broken"/);
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dir, allDoNames: ["Notes"], serviceEntrypointNames: ["Greeter", "Broken"] }),
      ).not.toThrow();

      // Generated AppEnv accessors classify remote vs local accurately!
      const { content } = generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "demo" });
      expect(content).toContain("pub fn AppEnv::remote_ident(self : AppEnv) -> @bindings.ServiceFetcher");
      expect(content).toContain("pub fn AppEnv::remote_quoted(self : AppEnv) -> @bindings.ServiceFetcher");
      expect(content).toContain("pub fn AppEnv::local_nested_props(self : AppEnv) -> GreeterClient");
      expect(content).toContain("pub fn AppEnv::local_by_name(self : AppEnv) -> GreeterClient");
      expect(content).toContain("pub fn AppEnv::local_self(self : AppEnv) -> GreeterClient");
      expect(content).toContain("pub fn AppEnv::remote_do_str(self : AppEnv) -> @bindings.DurableObjectNamespace");
      expect(content).toContain("pub fn AppEnv::remote_do_ident(self : AppEnv) -> @bindings.DurableObjectNamespace");
      expect(content).toContain("pub fn AppEnv::local_do_name(self : AppEnv) -> NotesNamespace");
      expect(content).toContain("pub fn AppEnv::local_do_omitted(self : AppEnv) -> NotesNamespace");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R3-10: exact line-1 generated header guard (accepts current + legacy, rejects MoonFlareTools) and valid @alias diagnostic", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r4-hdr-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/runtime",\n}\n');
      fs.writeFileSync(path.join(dir, "worker.mbt"), "// empty\n");

      // Legacy header from pre-R3 must upgrade cleanly.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by moonflare/vite — DO NOT EDIT.\n// old\n",
      );
      const upgraded = generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" });
      expect(upgraded.changed).toBe(true);
      expect(upgraded.content.split("\n")[0]).toBe("// Generated by MoonFlare — DO NOT EDIT.");

      // Current exact header overwrites cleanly.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by MoonFlare — DO NOT EDIT.\n// stale\n",
      );
      expect(() =>
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).not.toThrow();

      // Unrelated header starting with same prefix MUST be rejected.
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by MoonFlareTools\n// custom\n",
      );
      expect(() =>
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" }),
      ).toThrow(/not generated by MoonFlare/);

      // Missing-import diagnostic must show `"path" @alias,` (NOT `as @alias`).
      fs.writeFileSync(path.join(dir, "moon.pkg"), "import {}\n");
      fs.unlinkSync(path.join(dir, "moonflare.generated.mbt"));
      let errMsg = "";
      try {
        generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe" });
      } catch (e) {
        errMsg = e.message;
      }
      expect(errMsg).toContain('"jmorrell/moonflare/src/runtime" @runtime,');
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
      fs.writeFileSync(workerPkg, 'import { "ws/apps/api/counter", "jmorrell/moonflare/src/bindings" }\n');
      const subPkg = path.join(subDir, "moon.pkg");
      fs.writeFileSync(subPkg, 'import { "jmorrell/moonflare/src/bindings" }\n');
      const cfCfg = path.join(workerDir, "cloudflare.config.ts");
      fs.writeFileSync(cfCfg, "export default { worker: { name: 'api' } };\n");
      fs.writeFileSync(path.join(workerDir, "worker.mbt"), "pub using @counter { type Counter }\n");
      fs.writeFileSync(
        path.join(subDir, "counter.mbt"),
        "pub struct Counter { ctx : @bindings.DurableObjectContext }\npub impl @bindings.DurableObject for Counter with init(ctx, _env) { { ctx, } }\n",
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

  it("P1-R4-03: standalone Wasm binary validator rejects mutable/non-externref string constants and bad wasm:js-string signatures on all Node versions", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-wasm-"));
    try {
      // 1. Mutable string-constant global -> rejected.
      const mutableGlobal = path.join(dir, "mutable-const.wasm");
      fs.writeFileSync(
        mutableGlobal,
        buildWasmModule({
          imports: [
            { module: "wasm:js/string-constants", name: "hello", kind: "global", valType: 0x6f, mutable: true },
          ],
          exports: ["f"],
        }),
      );
      expect(() => renderStandaloneWasmModule(mutableGlobal)).toThrow(/unsupported|invalid|Unable to parse/i);

      // 2. i32 string-constant global -> rejected.
      const i32Global = path.join(dir, "i32-const.wasm");
      fs.writeFileSync(
        i32Global,
        buildWasmModule({
          imports: [
            { module: "wasm:js/string-constants", name: "hello", kind: "global", valType: 0x7f, mutable: false },
          ],
          exports: ["f"],
        }),
      );
      expect(() => renderStandaloneWasmModule(i32Global)).toThrow(/unsupported|invalid|Unable to parse/i);

      // 3. `wasm:js-string.length` with wrong `() -> ()` signature -> rejected.
      const badSig = path.join(dir, "bad-length.wasm");
      fs.writeFileSync(
        badSig,
        buildWasmModule({
          imports: [
            { module: "wasm:js-string", name: "length", kind: "function", params: [], results: [] },
          ],
          exports: ["f"],
        }),
      );
      expect(() => renderStandaloneWasmModule(badSig)).toThrow(/unsupported|invalid|Unable to parse/i);

      // 4. Valid `wasm:js-string.length` (`(externref) -> i32`) + immutable externref string constant -> accepted.
      const valid = path.join(dir, "valid.wasm");
      fs.writeFileSync(
        valid,
        buildWasmModule({
          imports: [
            { module: "wasm:js/string-constants", name: "hello", kind: "global", valType: 0x6f, mutable: false },
            { module: "wasm:js-string", name: "length", kind: "function", params: [0x6f], results: [0x7f] },
          ],
          exports: ["f"],
        }),
      );
      const code = renderStandaloneWasmModule(valid);
      expect(code).toContain("export const f = __exports.f;");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R4-05: spreads, computed keys, and non-literal binding args classify conservatively as remote", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-remote-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/http",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Greeter { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Greeter with init(ctx, _env) { { ctx, } }",
          "pub fn Greeter::hi(self : Greeter) -> String { let _ = self; \"hi\" }",
          "pub struct Notes { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Notes with init(ctx, _env) { { ctx, } }",
          "pub fn Notes::ping(self : Notes) -> String { let _ = self; \"pong\" }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `const remote = { worker: "elsewhere" };
const key = "worker";
export default defineConfig({
  worker: {
    name: "my-app",
    env: {
      SPREAD_SVC: bindings.worker({ exportName: "Greeter", ...remote }),
      SPREAD_DO: bindings.durableObject({ exportName: "Notes", ...remote }),
      COMP_SVC: bindings.worker({ exportName: "Greeter", [key]: "elsewhere" }),
      COMP_DO: bindings.durableObject({ exportName: "Notes", [key]: "elsewhere" }),
      LOCAL_DO: bindings.durableObject({ exportName: "Notes" }),
    },
    exports: {
      Greeter: exports.worker(),
      Notes: exports.durableObject(),
    },
  },
});`,
      );
      const gen = generateMoonflareTypes({ pkgDir: dir, target: "js" });
      expect(gen.content).toContain("pub fn AppEnv::spread_svc(self : AppEnv) -> @bindings.ServiceFetcher");
      expect(gen.content).toContain("pub fn AppEnv::spread_do(self : AppEnv) -> @bindings.DurableObjectNamespace");
      expect(gen.content).toContain("pub fn AppEnv::comp_svc(self : AppEnv) -> @bindings.ServiceFetcher");
      expect(gen.content).toContain("pub fn AppEnv::comp_do(self : AppEnv) -> @bindings.DurableObjectNamespace");
      // Local DO still gets typed namespace + fetch_http on stub.
      expect(gen.content).toContain("pub fn AppEnv::local_do(self : AppEnv) -> NotesNamespace");
      expect(gen.content).toContain("pub async fn NotesStub::fetch_http(");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R4-06: inactive #cfg masks preceding stacked attributes like #export_name(\"mf_init\")", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-cfg-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/http",\n}\n');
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
          '  "jmorrell/moonflare/src/bindings",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @notes { type Notes }\n");
      fs.mkdirSync(path.join(dir, "notes"));
      fs.writeFileSync(
        path.join(dir, "notes", "moon.pkg"),
        'import {\n  "jmorrell/moonflare/src/bindings",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "notes", "notes.mbt"),
        [
          "pub struct Notes { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Notes with init(ctx, _env) { { ctx, } }",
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

  it("P2-R4-02/03/04/05 & HMR scoping: rejects x?: Unit and @j.Json, depth-sensitive exports lookup, exact header match, contextual JS identifiers, and scoped handleHotUpdate", () => {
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

    // 2. P2-R4-03: depth-sensitive findWorkerScopedBlock ignores nested `props: { exports: {} }`.
    const cfg = `
      export default defineConfig({
        worker: {
          name: "my-app",
          env: {
            SVC: bindings.worker({ props: { exports: {} } }),
          },
          exports: {
            RealService: exports.worker(),
          },
        },
      });
    `;
    const exportsBlock = findWorkerScopedBlock(cfg, "exports");
    expect(exportsBlock).toContain("RealService");

    // 3. P2-R4-04: trailing whitespace on header line is rejected.
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r5-hdr-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/src/runtime",\n}\n',
      );
      fs.writeFileSync(
        path.join(dir, "moonflare.generated.mbt"),
        "// Generated by MoonFlare — DO NOT EDIT.   \n// user edit\n",
      );
      expect(() => generateMoonflareTypes({ pkgDir: dir, target: "js" })).toThrow(
        /Refusing to overwrite/,
      );
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }

    // 4. P2-R4-05: contextual keywords (`get`, `set`, `async`) and `DurableObject` allowed; `__mf_*` & `extends` rejected.
    for (const ok of ["get", "set", "async", "DurableObject", "WorkerEntrypoint"]) {
      expect(() => validateJsIdentifiers(new Map([[ok, {}]]), "Durable Object")).not.toThrow();
    }
    for (const bad of ["extends", "__mf_init", "class", "default"]) {
      expect(() => validateJsIdentifiers(new Map([[bad, {}]]), "Durable Object")).toThrow(
        /not a valid JS identifier/,
      );
    }

    // 5. Dual-plugin HMR scoping: moonflareJs returns `undefined` for an unowned sibling `.mbt` file.
    const jsPlugin = moonflareJs();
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
  it("P1-R5-02: binary Wasm validator rejects non-final, supertype, and rec-grouped wasm:js-string builtin types identically on Node 22 and Node 26", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-wasm-"));
    try {
      // Hand-craft a valid WasmGC module with a NON-FINAL (`0x50 0x00`) `wasm:js-string.length`
      // function type `(externref) -> i32`. Must be rejected on BOTH Node 22 and Node 26.
      const nonFinalLen = path.join(dir, "nonfinal-length.wasm");
      const modName = Buffer.from("wasm:js-string", "utf8");
      const fnName = Buffer.from("length", "utf8");
      // Type section: 1 type = sub (0x50), 0 supertypes (0x00), func (0x60), 1 param externref (0x6f), 1 result i32 (0x7f)
      const typePayload = [0x01, 0x50, 0x00, 0x60, 0x01, 0x6f, 0x01, 0x7f];
      const impPayload = [0x01, modName.length, ...modName, fnName.length, ...fnName, 0x00, 0x00];
      fs.writeFileSync(
        nonFinalLen,
        Buffer.from([
          0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
          0x01, typePayload.length, ...typePayload,
          0x02, impPayload.length, ...impPayload,
        ]),
      );
      expect(() => renderStandaloneWasmModule(nonFinalLen)).toThrow(/unsupported|invalid|Unable to parse/i);

      // Multi-type rec group (`0x4e 0x02`) containing `wasm:js-string.length` -> rejected on BOTH Node 22 & 26.
      const recGroupedLen = path.join(dir, "recgrouped-length.wasm");
      const recTypePayload = [
        0x01, 0x4e, 0x02,
        0x60, 0x01, 0x6f, 0x01, 0x7f, // type 0: (externref) -> i32 (in rec group of size 2!)
        0x60, 0x00, 0x00, // type 1: () -> ()
      ];
      fs.writeFileSync(
        recGroupedLen,
        Buffer.from([
          0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
          0x01, recTypePayload.length, ...recTypePayload,
          0x02, impPayload.length, ...impPayload,
        ]),
      );
      expect(() => renderStandaloneWasmModule(recGroupedLen)).toThrow(/unsupported|invalid|Unable to parse/i);

      // Non-final mutable i16 array used by `wasm:js-string.fromCharCodeArray` -> rejected.
      const nonFinalArr = path.join(dir, "nonfinal-arr.wasm");
      const fcaName = Buffer.from("fromCharCodeArray", "utf8");
      const arrTypePayload = [
        0x02,
        0x50, 0x00, 0x5e, 0x77, 0x01, // type 0: non-final (array (mut i16))
        0x60, 0x03, 0x63, 0x00, 0x7f, 0x7f, 0x01, 0x64, 0x6f, // type 1: ((ref null 0), i32, i32) -> (ref extern)
      ];
      const arrImpPayload = [0x01, modName.length, ...modName, fcaName.length, ...fcaName, 0x00, 0x01];
      fs.writeFileSync(
        nonFinalArr,
        Buffer.from([
          0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
          0x01, arrTypePayload.length, ...arrTypePayload,
          0x02, arrImpPayload.length, ...arrImpPayload,
        ]),
      );
      expect(() => renderStandaloneWasmModule(nonFinalArr)).toThrow(/unsupported|invalid|Unable to parse/i);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R5-03: callback defineConfig (destructured params and block-bodied returns) preserves worker name, bindings, and exports", () => {
    const arrowCfg = `
      export default defineConfig(({ mode }) => ({
        worker: {
          name: "cb-arrow-worker",
          env: {
            NOTES: bindings.durableObject({ exportName: "Notes" }),
          },
          exports: {
            Notes: exports.durableObject(),
          },
        },
      }));
    `;
    expect(parseWorkerName(arrowCfg)).toBe("cb-arrow-worker");
    expect(findWorkerScopedBlock(arrowCfg, "env")).toContain("NOTES");
    expect(findWorkerScopedBlock(arrowCfg, "exports")).toContain("Notes");

    const blockCfg = `
      export default defineConfig(async ({ mode }) => {
        const prefix = mode === "prod" ? "p" : "d";
        return {
          worker: {
            name: "cb-block-worker",
            env: {
              MATH: bindings.worker({ worker: "cb-block-worker", exportName: "MathService" }),
            },
            exports: {
              MathService: exports.worker(),
            },
          },
        };
      });
    `;
    expect(parseWorkerName(blockCfg)).toBe("cb-block-worker");
    expect(findWorkerScopedBlock(blockCfg, "env")).toContain("MATH");
    expect(findWorkerScopedBlock(blockCfg, "exports")).toContain("MathService");
  });

  it("P1-R5-04: comment or blank line between #export_name(\"mf_init\") and inactive #cfg masks both", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-cfg-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/src/http",\n}\n');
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

  it("P1-R5-05: user DO RPC method named fetch_http is preserved and not shadowed by HTTP helper", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-fetchhttp-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/http",',
          '  "moonbitlang/core/json",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        [
          "pub struct Fetcher { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Fetcher with init(ctx, _env) { { ctx, } }",
          "pub async fn Fetcher::fetch_http(self : Fetcher, url : String) -> Int32 raise Error {",
          "  let _ = (self, url); 200",
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: { FETCHER: bindings.durableObject({ exportName: "Fetcher" }) },
            exports: { Fetcher: exports.durableObject() },
          },
        });`,
      );
      const gen = generateMoonflareTypes({ pkgDir: dir, target: "js" });
      // Must emit the user's RPC `fetch_http(self, url : String) -> Int32`, NOT the HTTP helper returning `@http.Response`.
      expect(gen.content).toContain("pub async fn FetcherStub::fetch_http(");
      expect(gen.content).toContain(") -> Int32 raise Error");
      expect(gen.content).not.toContain("self.stub.fetch_http(");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P2-R5-02/03/04/05: trailing member access, unicode-escaped keys, mixed @j.Json RPC, ancestor moon.work, and ordinary local-dep HMR watches", () => {
    // 1. P2-R5-02: trailing expression after `{ ... }` and unicode-escaped `"work\u0065r"` key.
    const trailing = parseCallObjectProps('{ exportName: "Notes", remote }.remote');
    expect(trailing.hasDynamicProps).toBe(true);
    const unicode = parseCallObjectProps('{ "work\\u0065r": "elsewhere", exportName: "Notes" }');
    expect(unicode.get("worker")?.stringValue).toBe("elsewhere");

    // 2. P2-R5-03: mixed `@j.Json` input + `String` return emits `@j.from_json` (not `@json.from_json`).
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r6-misc-"));
    try {
      fs.writeFileSync(path.join(dir, "moon.work"), 'members = ["app"]\n');
      const appDir = path.join(dir, "app");
      const helperDir = path.join(appDir, "helper");
      fs.mkdirSync(helperDir, { recursive: true });
      fs.writeFileSync(path.join(appDir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(appDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/bindings",',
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
          "pub struct Svc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc with init(ctx, _env) { { ctx, } }",
          'pub fn Svc::echo(self : Svc, payload : @j.Json) -> String { let _ = (self, payload); @helper.greeting() }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(appDir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: { SVC: bindings.worker({ worker: "probe", exportName: "Svc" }) },
            exports: { Svc: exports.worker() },
          },
        });`,
      );

      // P2-R5-04: findBuildRoot finds enclosing `moon.work` above member `moon.mod`.
      expect(findBuildRoot(appDir)).toBe(path.resolve(dir));
      expect(findBuildRoot(helperDir)).toBe(path.resolve(dir));

      // P2-R5-03: generateMoonflareTypes emits `@j.from_json` and passes import validation without `@json`.
      const gen = generateMoonflareTypes({ pkgDir: appDir, target: "js" });
      expect(gen.content).toContain("@j.from_json");
      expect(gen.content).not.toContain("@json.from_json");

      // P2-R5-05: discoverPackage watches ordinary imported helper package (`helper/helper.mbt` & `helper/moon.pkg`).
      const disc = discoverPackage({ moduleRoot: appDir, moduleName: "probe", pkgDir: appDir, target: "js" });
      expect(disc.watchFiles).toContain(path.join(helperDir, "helper.mbt"));
      expect(disc.watchFiles).toContain(path.join(helperDir, "moon.pkg"));
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P2-R5-05 (post-load dual-plugin HMR): moonflareJs invalidates worker edits, passes compute edits through to moonflareWasm", () => {
    const svcRpcDir = path.join(ROOT, "examples", "cf-service-rpc");
    const workerMbt = path.join(svcRpcDir, "worker.mbt");
    const computeMbt = path.join(svcRpcDir, "compute", "compute.mbt");

    const jsPlugin = moonflareJs({ release: false });
    const wasmPlugin = moonflareWasm({ release: false, wasmOpt: false });
    const ctx = { addWatchFile() {} };

    // Load worker in moonflareJs and compute?wasm in moonflareWasm (real dual-plugin setup).
    const jsOut = jsPlugin.load.call(ctx, workerMbt);
    expect(jsOut).toContain("__mf_createNativeJsWorker");
    const wasmOut = wasmPlugin.load.call(ctx, `${computeMbt}?wasm`);
    expect(wasmOut).toContain("export const fib");

    const invalidated = [];
    const reloads = [];
    const makeServer = () => ({
      moduleGraph: {
        getModuleById: (id) => ({ id }),
        invalidateModule: (mod) => invalidated.push(mod.id),
      },
      ws: { send: (msg) => reloads.push(msg) },
    });

    // Editing compute.mbt: moonflareJs returns `undefined` (does NOT short-circuit),
    // and moonflareWasm invalidates `${computeMbt}?wasm`!
    const jsResOnCompute = jsPlugin.handleHotUpdate({ file: computeMbt, server: makeServer() });
    expect(jsResOnCompute).toBeUndefined();
    expect(invalidated.length).toBe(0);

    const wasmResOnCompute = wasmPlugin.handleHotUpdate({ file: computeMbt, server: makeServer() });
    expect(wasmResOnCompute).toEqual([]);
    expect(invalidated).toContain(`${computeMbt}?wasm`);
    expect(reloads.length).toBe(1);

    // Editing worker.mbt: moonflareJs invalidates workerMbt, while moonflareWasm ignores it.
    invalidated.length = 0;
    reloads.length = 0;
    const wasmResOnWorker = wasmPlugin.handleHotUpdate({ file: workerMbt, server: makeServer() });
    expect(wasmResOnWorker).toBeUndefined();
    expect(invalidated.length).toBe(0);

    const jsResOnWorker = jsPlugin.handleHotUpdate({ file: workerMbt, server: makeServer() });
    expect(jsResOnWorker).toEqual([]);
    expect(invalidated).toContain(workerMbt);
    expect(reloads.length).toBe(1);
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

  it("P1-R6-02: parenthesized default export followed by arrow export and function() with inline TS object return type parse accurately", () => {
    const parenWithArrowBelow = `
      export default ({
        worker: {
          name: "live",
          env: { KV: bindings.kv() },
          exports: { Missing: exports.durableObject() },
        },
      });
      export const metadata = () => ({ name: "metadata" });
    `;
    expect(parseWorkerName(parenWithArrowBelow)).toBe("live");
    expect(findWorkerScopedBlock(parenWithArrowBelow, "env")).toContain("KV");
    expect(findWorkerScopedBlock(parenWithArrowBelow, "exports")).toContain("Missing");

    const fnWithInlineObjReturn = `
      export default defineConfig(function({ mode }: { mode: string }): { worker: { name: string } } {
        return {
          worker: {
            name: "typed-fn-worker",
            env: { NOTES: bindings.durableObject({ exportName: "Notes" }) },
            exports: { Notes: exports.durableObject() },
          },
        };
      });
    `;
    expect(parseWorkerName(fnWithInlineObjReturn)).toBe("typed-fn-worker");
    expect(findWorkerScopedBlock(fnWithInlineObjReturn, "env")).toContain("NOTES");
    expect(findWorkerScopedBlock(fnWithInlineObjReturn, "exports")).toContain("Notes");

    const arrowWithParenInDefault = `
      export default defineConfig(({ p = ")" }) => ({
        worker: { name: "default-paren-worker" },
      }));
    `;
    expect(parseWorkerName(arrowWithParenInDefault)).toBe("default-paren-worker");
  });

  it("P2-R6-02/03/04: `as const` assertions, unicode-escaped binding/export keys, and re-exported subpackage DO with root @j.Json alias", () => {
    // 1. P2-R6-02: `{ state: "deleted" } as const` and local binding `as const` stay static.
    const props = parseCallObjectProps('{ exportName: "Notes", state: "deleted" } as const');
    expect(props.hasDynamicProps).toBe(false);
    expect(props.get("state")?.stringValue).toBe("deleted");

    // 2. P2-R6-03: `"S\\u0056C"` decodes cleanly to `"SVC"`.
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r7-misc-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/bindings",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/sub",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        'import {\n  "jmorrell/moonflare/src/bindings",\n  "jmorrell/moonflare/src/runtime",\n}\n',
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct RemoteSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for RemoteSvc with init(ctx, _env) { { ctx, } }",
          'pub fn RemoteSvc::greet(self : RemoteSvc, who : String) -> String { let _ = self; who }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        "pub using @sub { type RemoteSvc }\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: {
              "S\\u0056C": bindings.worker({ worker: "probe", exportName: "RemoteSvc" } as const),
            },
            exports: {
              "Remote\\u0053vc": exports.worker(),
            },
          },
        });`,
      );
      const gen = generateMoonflareTypes({ pkgDir: dir, target: "js" });
      expect(gen.content).toContain("pub fn AppEnv::svc(self : AppEnv) -> RemoteSvcClient");
      expect(gen.content).toContain("@j.from_json");
      expect(gen.content).not.toContain("@json.from_json");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("Wave 2 Round 8 hardening regressions", () => {
  it("P1-R7-01: rejects runtime operators chained after `as const` / `satisfies` assertions", () => {
    const cond = parseCallObjectProps(
      '{ worker: "self", exportName: "Svc" } as const !== null ? remote : fallback',
    );
    expect(cond.hasDynamicProps).toBe(true);

    const orExpr = parseCallObjectProps('{ worker: "self", exportName: "Svc" } as any || fallback');
    expect(orExpr.hasDynamicProps).toBe(true);

    const pureAsConst = parseCallObjectProps('{ worker: "self", exportName: "Svc" } as const');
    expect(pureAsConst.hasDynamicProps).toBe(false);

    const pureSatisfies = parseCallObjectProps(
      '{ worker: "self", exportName: "Svc" } satisfies Record<string, string>',
    );
    expect(pureSatisfies.hasDynamicProps).toBe(false);
  });

  it("P1-R7-02: export default takes priority over a secondary exported defineConfig helper", () => {
    const cfg = `
      export default ({
        worker: {
          name: "live",
          env: { KV: bindings.kv() },
          exports: { Missing: exports.durableObject() },
        },
      });
      export const preview = () => defineConfig({ worker: { name: "preview" } });
    `;
    expect(parseWorkerName(cfg)).toBe("live");
    expect(findWorkerScopedBlock(cfg, "env")).toContain("KV");
    expect(findWorkerScopedBlock(cfg, "exports")).toContain("Missing");
  });

  it("P2-R7-01 & Pro P2s: subpackage @codec.Json normalizes to prelude Json, computeTarget rejects empty/invalid targets, and write:false does not mutate disk", () => {
    expect(() => moonflareWasm({ computeTarget: "" })).toThrow(/Unknown target/);
    expect(() => moonflareWasm({ computeTarget: "js" })).toThrow(/Unknown target/);

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-r8-codec-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/bindings",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/sub",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json" @codec,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for EchoSvc with init(ctx, _env) { { ctx, } }",
          'pub fn EchoSvc::echo(self : EchoSvc, body : @codec.Json) -> String { let _ = (self, body); "ok" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: { ECHO: bindings.worker({ worker: "probe", exportName: "EchoSvc" }) },
            exports: { EchoSvc: exports.worker() },
          },
        });`,
      );
      const genPath = path.join(dir, "moonflare.generated.mbt");
      const dryRun = generateMoonflareTypes({ pkgDir: dir, target: "js", write: false });
      expect(dryRun.changed).toBe(true);
      expect(fs.existsSync(genPath)).toBe(false);
      expect(dryRun.content).toContain("body : Json");
      expect(dryRun.content).not.toContain("@codec");
      expect(dryRun.content).toContain("@j.from_json");

      // Also verify `write: false` leaves an existing stale file untouched on disk.
      const stale = "// Generated by MoonFlare — DO NOT EDIT.\n// stale\n";
      fs.writeFileSync(genPath, stale);
      const staleDry = generateMoonflareTypes({ pkgDir: dir, target: "js", write: false });
      expect(staleDry.changed).toBe(true);
      expect(fs.readFileSync(genPath, "utf8")).toBe(stale);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P1-R8-01 & P1-R8-02: recursive TS type assertion parser accepts MigrationAlias & function types while rejecting `<` comparisons/ternaries", () => {
    const aliasName = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } as MigrationAlias',
    );
    expect(aliasName.hasDynamicProps).toBe(false);
    expect(aliasName.get("exportName")?.stringValue).toBe("EchoSvc");

    const fnType = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } satisfies Record<string, () => void>',
    );
    expect(fnType.hasDynamicProps).toBe(false);
    expect(fnType.get("exportName")?.stringValue).toBe("EchoSvc");

    const chainedWithFn = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } as MigrationAlias satisfies Record<string, (a: number) => Promise<void>>',
    );
    expect(chainedWithFn.hasDynamicProps).toBe(false);

    const primitiveComparison = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } as any < 1 ? remote : (flag > 0 ? remote : fallback)',
    );
    expect(primitiveComparison.hasDynamicProps).toBe(true);

    const namedComparison = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } as Foo < 1 ? remote : (flag > 0 ? remote : fallback)',
    );
    expect(namedComparison.hasDynamicProps).toBe(true);

    // P1-R9-02: `typeof fn<"deleted">` generic instantiation expression is a valid static TS type.
    const typeofGeneric = parseCallObjectProps(
      '{ state: "deleted" } satisfies ReturnType<typeof migration<"deleted">>',
    );
    expect(typeofGeneric.hasDynamicProps).toBe(false);
    expect(typeofGeneric.get("state")?.stringValue).toBe("deleted");

    // Pro R9 P2-3: tuple type with multi-argument generics.
    const tupleWithGen = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } as [Record<string, number>, boolean]',
    );
    expect(tupleWithGen.hasDynamicProps).toBe(false);

    // P2-R9-01: multiline comparison `as Foo\n < 1 > [remote]` must be dynamic.
    const multilineCmp = parseCallObjectProps(
      '{ worker: "self", exportName: "EchoSvc" } as Foo\n < 1 > [remote]',
    );
    expect(multilineCmp.hasDynamicProps).toBe(true);

    // Pro R9 P2-4: malformed unclosed object/assertion must be dynamic.
    expect(parseCallObjectProps('{ worker: "self", exportName: "E" } as { a: 1 < 2 ? 3 : 4').hasDynamicProps).toBe(true);
    expect(parseCallObjectProps('{ worker: "self", exportName: "E"').hasDynamicProps).toBe(true);
  });

  it("P1-R8-03, P1-R9-01, P1-R9-03 & P2-R9-02: conditional/generic return types, parenthesized returns, explicit export default ident resolution, and regex literals", () => {
    const condRet = `
      export default defineConfig(function<T>(): T extends { mode: string } ? Config : never {
        return {
          worker: {
            name: "live",
            env: { LIVE_KV: bindings.kv() },
          },
        };
      });
      export const preview = () => defineConfig({
        worker: {
          name: "preview",
          env: { PREVIEW_KV: bindings.kv() },
        },
      });
    `;
    expect(parseWorkerName(condRet)).toBe("live");
    expect(findWorkerScopedBlock(condRet, "env")).toContain("LIVE_KV");
    expect(findWorkerScopedBlock(condRet, "env")).not.toContain("PREVIEW_KV");

    // Pro R9 P2-1: `=>` inside generic return type does not decrement angle depth.
    const genericArrowRet = `
      export default defineConfig(function(): Record<string, () => { a: number }> {
        return {
          worker: { name: "gen-arrow-ret", env: { GAR_KV: bindings.kv() } },
        };
      });
    `;
    expect(parseWorkerName(genericArrowRet)).toBe("gen-arrow-ret");
    expect(findWorkerScopedBlock(genericArrowRet, "env")).toContain("GAR_KV");

    // P1-R9-03: parenthesized `return (defineConfig(...))` inside block callback.
    const parenReturnDefineConfig = `
      export default () => {
        return (defineConfig({
          worker: {
            name: "paren-ret-live",
            env: { LIVE: bindings.kv() },
          },
        }));
      };
    `;
    expect(parseWorkerName(parenReturnDefineConfig)).toBe("paren-ret-live");
    expect(findWorkerScopedBlock(parenReturnDefineConfig, "env")).toContain("LIVE");

    const arrowDefineConfig = `
      export default () => defineConfig({
        worker: { name: "arrow-dc", env: { DC_KV: bindings.kv() } },
      });
    `;
    expect(parseWorkerName(arrowDefineConfig)).toBe("arrow-dc");
    expect(findWorkerScopedBlock(arrowDefineConfig, "env")).toContain("DC_KV");

    // P2-R9-02: regex literals with `/*` or `}` never corrupt comment stripping or block extraction.
    const regexBeforeExport = `
      const pattern = /export default {[^}]*}/;
      const slashStar = /[/*]/;
      export default defineConfig(() => {
        const braceRe = /}/;
        return {
          worker: { name: "after-regex", env: { RX_KV: bindings.kv() } },
        };
      });
    `;
    expect(parseWorkerName(regexBeforeExport)).toBe("after-regex");
    expect(findWorkerScopedBlock(regexBeforeExport, "env")).toContain("RX_KV");

    // P1-R9-01: call ending in `as` (`buildAlias()`) and multiline ternary MUST NOT fall back to `preview`.
    for (const badDefault of [
      "export default buildDynamicConfig();",
      "export default buildAlias();",
      "export default production\n  ? getLive() : getDev();",
    ]) {
      const cfg = `
        ${badDefault}
        export const preview = () => defineConfig({
          worker: { name: "preview", env: { PREVIEW_KV: bindings.kv() } },
        });
      `;
      expect(parseWorkerName(cfg)).toBeNull();
      expect(findWorkerScopedBlock(cfg, "env")).toBeNull();
    }

    // P1-R9-01 + P1-R9-03: `export default cfg` & `export default (cfg)` resolve `cfg` explicitly even after `preview`.
    const previewBeforeIdentExport = `
      export const preview = () => defineConfig({
        worker: { name: "preview", env: { PREVIEW_KV: bindings.kv() } },
      });
      const cfg = defineConfig({
        worker: { name: "ident-cfg", env: { ID_KV: bindings.kv() } },
      });
      export default (cfg);
    `;
    expect(parseWorkerName(previewBeforeIdentExport)).toBe("ident-cfg");
    expect(findWorkerScopedBlock(previewBeforeIdentExport, "env")).toContain("ID_KV");
    expect(findWorkerScopedBlock(previewBeforeIdentExport, "env")).not.toContain("PREVIEW_KV");
  });

  it("P2-R8-01 & P2-R9-04: root @codec -> core/json does not erase subpackage @codec -> probe/custom conflict (Unit return)", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mf-sub-codec-conflict-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json" @codec,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "probe/custom" @codec,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for EchoSvc with init(ctx, _env) { { ctx, } }",
          "pub fn EchoSvc::echo(self : EchoSvc, body : @codec.Json) -> Unit { let _ = (self, body); () }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: { ECHO: bindings.worker({ worker: "probe", exportName: "EchoSvc" }) },
            exports: { EchoSvc: exports.worker() },
          },
        });`,
      );
      expect(() =>
        generateMoonflareTypes({ pkgDir: dir, target: "js", write: false }),
      ).toThrow(/conflicting package alias "@codec"/i);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("Round 11 OXC AST parser regressions: multi-declarators, ASI, reassigned lets, partial logical returns, block-comment newlines, regex props, unterminated calls, and custom @json + @j", () => {
    // P1-R10-01: uninitialized/reassigned `let cfg: Config` never falls into `preview`.
    const reassignedLet = `
      let cfg: Config
      export const preview = () => defineConfig({
        worker: { name: "preview", env: { PREVIEW_KV: bindings.kv() } },
      });
      cfg = getLive();
      export default (cfg);
    `;
    expect(parseWorkerName(reassignedLet)).toBeNull();
    expect(findWorkerScopedBlock(reassignedLet, "env")).toBeNull();

    // P1-R10-02: multi-declarator `const x = 1, cfg = defineConfig(...)` & semicolonless ASI before `console.log(cfg)`.
    const multiDeclAsi = `
      const x = 1, cfg = defineConfig({
        worker: { name: "multi-decl-live", env: { LIVE_KV: bindings.kv() } },
      })
      export default cfg
      console.log(cfg)
    `;
    expect(parseWorkerName(multiDeclAsi)).toBe("multi-decl-live");
    expect(findWorkerScopedBlock(multiDeclAsi, "env")).toContain("LIVE_KV");

    // P1-R10-03: partial logical expression `return (defineConfig(previewLiteral) && getLive())` is dynamic.
    const partialLogicalReturn = `
      export default () => {
        return (defineConfig({
          worker: { name: "preview", env: { PREVIEW_KV: bindings.kv() } },
        }) && getLive());
      };
    `;
    expect(parseWorkerName(partialLogicalReturn)).toBeNull();
    expect(findWorkerScopedBlock(partialLogicalReturn, "env")).toBeNull();

    // P2-R10-01: block comment with newline preserves runtime comparison semantics.
    expect(
      parseCallObjectProps('{ worker: "self", exportName: "E" } as typeof opts /*\n*/ < 1 > [remote]')
        .hasDynamicProps,
    ).toBe(true);

    // P2-R10-02: regex literals inside callbacks (`/{/`) and binding props (`/[/*]/.source`).
    const regexCallback = `
      export default () => {
        const openBrace = /\\{/;
        const rawBrace = /{/;
        return { worker: { name: "rx-cb", env: { KV: bindings.kv() } } };
      };
    `;
    expect(parseWorkerName(regexCallback)).toBe("rx-cb");
    expect(findWorkerScopedBlock(regexCallback, "env")).toContain("KV");

    const regexInProps = parseCallObjectProps(
      '{ re: /[/*]/.source, worker: "remote", exportName: "E" }',
    );
    expect(regexInProps.hasDynamicProps).toBe(false);
    expect(regexInProps.get("worker")?.stringValue).toBe("remote");

    // P2-R10-03 & Pro R10 P1: unterminated `bindings.kv(` never throws TypeError.
    const brokenCfg = 'export default { worker: { env: { KV: bindings.kv( } } }';
    expect(() => parseEnvBindings(brokenCfg)).not.toThrow();

    // P2-R10-04: both root & subpackage mapping `@json -> probe/custom` while core/json is `@j` validates cleanly.
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mf-custom-json-j-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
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
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "probe/custom" @json,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for EchoSvc with init(ctx, _env) { { ctx, } }",
          'pub fn EchoSvc::echo(self : EchoSvc, body : @json.Json) -> String { let _ = (self, body); "ok" }',
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dir, "worker.mbt"), "pub using @sub { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: { ECHO: bindings.worker({ worker: "probe", exportName: "EchoSvc" }) },
            exports: { EchoSvc: exports.worker() },
          },
        });`,
      );
      const res = generateMoonflareTypes({ pkgDir: dir, target: "js", write: false });
      expect(res.content).toContain("body : @json.Json");
      expect(res.content).toContain("@j.from_json");

      // P1-3 / P2 R11-02: wrapper creation on the exact same custom `@json` + `@j` setup must ALSO succeed!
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

  it("Round 12 OXC AST scoping, exports, CJS, fragments, end-to-end block-comment ASI, and getter props", () => {
    // P1-R11-01: local shadowing inside callback must NOT resolve outer `cfg`.
    const shadowedInCb = `
      const cfg = { worker: { name: "preview", env: { P: bindings.kv() } } };
      export default defineConfig(() => {
        const cfg = getLive();
        return cfg;
      });
    `;
    expect(parseWorkerName(shadowedInCb)).toBeNull();
    expect(parseEnvBindings(shadowedInCb)).toEqual([]);

    // P1-R11-01: shadowing reassignment in unrelated helper must NOT invalidate outer `const cfg`.
    const shadowedHelperReassign = `
      const cfg = defineConfig({ worker: { name: "real-const", env: { K: bindings.kv() } } });
      function helper() { let cfg = 0; cfg = 1; }
      export default cfg;
    `;
    expect(parseWorkerName(shadowedHelperReassign)).toBe("real-const");
    expect(parseEnvBindings(shadowedHelperReassign).map((e) => e.key)).toEqual(["K"]);

    // P1-R11-02: destructuring & for..of reassignments invalidate mutable `let cfg`.
    for (const reassign of [
      "({ cfg } = getLive());",
      "[cfg] = [getLive()];",
      "for (cfg of list) {}",
    ]) {
      const src = `
        let cfg = { worker: { name: "preview", env: { P: bindings.kv() } } };
        ${reassign}
        export default cfg;
      `;
      expect(parseWorkerName(src)).toBeNull();
      expect(parseEnvBindings(src)).toEqual([]);
    }

    // P1-R11-03 & Pro P1-4: `export { cfg as default }`, CJS `module.exports`, non-null `!`, and fragments.
    const namedDefault = `
      const defaults = { worker: { name: "preview" } };
      const cfg = defineConfig({ worker: { name: "live-named-default", env: { L: bindings.kv() } } });
      export { cfg as default };
    `;
    expect(parseWorkerName(namedDefault)).toBe("live-named-default");
    expect(parseEnvBindings(namedDefault).map((e) => e.key)).toEqual(["L"]);

    const cjsCfg = `
      module.exports = defineConfig({ worker: { name: "cjs-worker", env: { CJS: bindings.kv() } } });
    `;
    expect(parseWorkerName(cjsCfg)).toBe("cjs-worker");
    expect(parseEnvBindings(cjsCfg).map((e) => e.key)).toEqual(["CJS"]);

    const nonNullCfg = `export default defineConfig({ worker: { name: "non-null" } })!;`;
    expect(parseWorkerName(nonNullCfg)).toBe("non-null");

    // Single-property & unbraced fragments + leading comment before `{ ... }`.
    expect(parseWorkerName('{ worker: { name: "single" } }')).toBe("single");
    expect(parseEnvBindings("{ env: { KV: bindings.kv() } }").map((e) => e.key)).toEqual(["KV"]);
    expect(parseEnvBindings("worker: { env: { KV: bindings.kv() } }").map((e) => e.key)).toEqual(["KV"]);
    expect(parseWorkerName('// leading comment\n{ worker: { name: "after-comment" } }')).toBe("after-comment");

    // Step-2 fallback skips arbitrary helper objects and picks `defineConfig(...)`.
    const step2 = `
      const defaults = { timeout: 1000 };
      export const config = defineConfig({ worker: { name: "real-step2", env: { S2: bindings.kv() } } });
    `;
    expect(parseWorkerName(step2)).toBe("real-step2");
    expect(parseEnvBindings(step2).map((e) => e.key)).toEqual(["S2"]);

    // Pro P1-2 / Codex R11-01: end-to-end block-comment newline ASI & comparison in `parseEnvBindings`.
    const blockCommentAsi = `
      const a = 1 /*\n*/ export default {
        worker: {
          name: "after-block-asi",
          env: {
            SVC: bindings.worker({ worker: "self", exportName: "E" } as typeof opts /*\n*/ < 1 > [remote]),
          },
        },
      };
    `;
    expect(parseWorkerName(blockCommentAsi)).toBe("after-block-asi");
    const envEntries = parseEnvBindings(blockCommentAsi);
    expect(envEntries).toHaveLength(1);
    expect(parseCallObjectProps(envEntries[0].args).hasDynamicProps).toBe(true);

    // Pro P2-3 & P2-4: multi-statement injection, comment-only args, and getter properties.
    expect(parseCallObjectProps('{ worker: "self" }); __mf_fn(').hasDynamicProps).toBe(true);
    expect(parseCallObjectProps('{ worker: "self" }), dummy = other(').hasDynamicProps).toBe(true);
    expect(parseCallObjectProps("/* comment only */").hasDynamicProps).toBe(false);
    expect(parseCallObjectProps("// line comment only").hasDynamicProps).toBe(false);
    expect(parseCallObjectProps('{ get worker() { return "remote"; }, exportName: "E" }').hasDynamicProps).toBe(true);
    // Getter overriding earlier data property must NOT preserve the earlier value!
    const getterOverride = parseCallObjectProps('{ state: "deleted", get state() { return "live"; } }');
    expect(getterOverride.hasDynamicProps).toBe(true);
    expect(getterOverride.get("state")).toBeUndefined();
  });

  it("Round 13 AST completeness: comments anywhere in env/exports, block/catch/loop shadowing, outer alias preservation, default-param & TS-LHS writes, re-exports, last module.exports, non-null props, and subpackage-only @j JSON", () => {
    // P1-1: comments before/inside/after bindings & exports, `)` inside comment, trailing `//` comment.
    const commentedCfg = `
      export default {
        worker: {
          name: "commented",
          env: {
            K: /* note */ bindings.kv(),
            SVC: bindings.worker /* note */ ({
              // see #123 :)
              worker: "self",
              exportName: "EchoSvc",
            } // trailing note
            ),
          },
          exports: {
            Old: /* note */ exports.durableObject({ /* TODO(v2) */ state: "deleted" }),
          },
        },
      };
    `;
    const envE = parseEnvBindings(commentedCfg);
    expect(envE.map((e) => e.key)).toEqual(["K", "SVC"]);
    const svcProps = parseCallObjectProps(envE[1].args);
    expect(svcProps.hasDynamicProps).toBe(false);
    expect(svcProps.get("exportName")?.stringValue).toBe("EchoSvc");
    const expE = parseConfigExports(commentedCfg);
    expect(expE.map((e) => e.key)).toEqual(["Old"]);
    expect(parseCallObjectProps(expE[0].args).get("state")?.stringValue).toBe("deleted");

    // P1-2: nested block / catch / loop shadowing rejects outer cfg; outer alias `main` preserves outer `cfg`.
    const nestedBlockShadow = `
      const cfg = { worker: { name: "preview" } };
      export default defineConfig(() => {
        if (cond) { const cfg = getLive(); return cfg; }
      });
    `;
    expect(parseWorkerName(nestedBlockShadow)).toBeNull();

    const catchShadow = `
      const cfg = { worker: { name: "preview" } };
      export default defineConfig(() => {
        try { return getLive(); } catch (cfg) { return cfg; }
      });
    `;
    expect(parseWorkerName(catchShadow)).toBeNull();

    const outerAliasPreserved = `
      const cfg = { worker: { name: "outer-live", env: { L: bindings.kv() } } };
      const main = cfg;
      export default defineConfig((cfg) => main);
    `;
    expect(parseWorkerName(outerAliasPreserved)).toBe("outer-live");
    expect(parseEnvBindings(outerAliasPreserved).map((e) => e.key)).toEqual(["L"]);

    // P1-3: default-param write & TS-asserted LHS write invalidate mutable `let cfg`.
    const defaultParamWrite = `
      let cfg = { worker: { name: "preview" } };
      function set(x = (cfg = getLive())) {}
      set();
      export default cfg;
    `;
    expect(parseWorkerName(defaultParamWrite)).toBeNull();

    const tsAsLhsWrite = `
      let cfg = { worker: { name: "preview" } };
      (cfg as any) = getLive();
      export default cfg;
    `;
    expect(parseWorkerName(tsAsLhsWrite)).toBeNull();

    // P1-4: `export { default } from "./live"` blocks fallback; multiple `module.exports` takes last write.
    const reExportDefault = `
      export const preview = defineConfig({ worker: { name: "preview" } });
      export { default } from "./live";
    `;
    expect(parseWorkerName(reExportDefault)).toBeNull();

    const multiModuleExports = `
      module.exports = defineConfig({ worker: { name: "preview" } });
      module.exports = getLive();
    `;
    expect(parseWorkerName(multiModuleExports)).toBeNull();

    // P2 #1 & #2: nested non-null assertions & `({ worker: { name: "live" } })` fragment.
    expect(parseWorkerName('({ worker: { name: "paren-frag" } })')).toBe("paren-frag");
    const nestedNonNull = `
      export default defineConfig({
        worker: ({
          name: "nn-inner",
          env: ({ KV: bindings.kv()! })!,
        })!,
      })!;
    `;
    expect(parseWorkerName(nestedNonNull)).toBe("nn-inner");
    expect(parseEnvBindings(nestedNonNull).map((e) => e.key)).toEqual(["KV"]);

    // P1-5: root maps `@json -> probe/custom` WITHOUT importing core/json, while subpackage maps `@j -> core/json`.
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mf-sub-only-j-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "probe/custom" @json,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json" @j,',
          '  "probe/custom" @json,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct EchoSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for EchoSvc with init(ctx, _env) { { ctx, } }",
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

  it("Round 14 AST & codegen completeness: literal spreads, loop/catch/computed-key writes, param shadowing, detached CJS exports.default, switch/var hoisting, export * as default, callee guard, non-null helper callees, Unicode line-comment terminators, and reverse @j JSON collision", () => {
    // P1-1: literal spreads inside env and exports objects.
    const literalSpreadCfg = `
      export default defineConfig({
        worker: {
          name: "spread-demo",
          env: {
            ...{ KV: bindings.kv(), ...{ R2: bindings.r2() } },
          },
          exports: {
            ...{ Missing: exports.worker(), ...{ OldDo: exports.durableObject({ state: "deleted" }) } },
          },
        },
      });
    `;
    expect(parseEnvBindings(literalSpreadCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["KV:kv", "R2:r2"]);
    expect(parseConfigExports(literalSpreadCfg).map((e) => `${e.key}:${e.kind}`)).toEqual([
      "Missing:worker",
      "OldDo:durableObject",
    ]);

    // P1-2 & P2 #1: loop destructuring defaults, computed property keys, catch defaults, and left-to-right param shadowing.
    const loopDefaultWrite = `
      let cfg = { worker: { name: "preview" } };
      for (const [x = (cfg = getLive())] of [[]]) {}
      export default cfg;
    `;
    expect(parseWorkerName(loopDefaultWrite)).toBeNull();

    const computedKeyWrite = `
      let cfg = { worker: { name: "preview" } };
      const { [cfg = getLive()]: a } = obj;
      export default cfg;
    `;
    expect(parseWorkerName(computedKeyWrite)).toBeNull();

    const catchDefaultWrite = `
      let cfg = { worker: { name: "preview" } };
      try { throw {}; } catch ({ x = (cfg = getLive()) }) {}
      export default cfg;
    `;
    expect(parseWorkerName(catchDefaultWrite)).toBeNull();

    // Left-to-right destructured parameter shadowing: `cfg` is bound BEFORE `x = (cfg = live)` runs,
    // so outer `let cfg` is NOT mutated!
    const paramSelfShadow = `
      let cfg = { worker: { name: "outer-safe" } };
      function f({ cfg, x = (cfg = live) }) { return x; }
      export default cfg;
    `;
    expect(parseWorkerName(paramSelfShadow)).toBe("outer-safe");

    // Reversed order: `x = (cfg = live)` evaluates BEFORE `cfg` param binding -> mutates outer `let cfg` (or TDZ in JS; conservatively invalidated).
    const paramBeforeBind = `
      let cfg = { worker: { name: "preview" } };
      function f(x = (cfg = live), cfg2) { return [x, cfg2]; }
      export default cfg;
    `;
    expect(parseWorkerName(paramBeforeBind)).toBeNull();

    // P1-3: detached `exports.default` after `module.exports` is ignored; parenthesized & bracket CJS forms work.
    const detachedExportsDefault = `
      module.exports = { worker: { name: "live-cjs" } };
      exports.default = { worker: { name: "detached-preview" } };
    `;
    expect(parseWorkerName(detachedExportsDefault)).toBe("live-cjs");

    const bracketCjs = `
      (module)["exports"] = { worker: { name: "bracket-cjs" } };
      (exports)["default"] = { worker: { name: "ignored-cjs" } };
    `;
    expect(parseWorkerName(bracketCjs)).toBe("bracket-cjs");

    const exportsDefaultOnly = `
      (exports)["default"] = { worker: { name: "exports-only" } };
    `;
    expect(parseWorkerName(exportsDefaultOnly)).toBe("exports-only");

    // P1-5: switch lexical declarations, function-scoped var hoisting, single-return catch/loop shadowing.
    const switchLexicalShadow = `
      const cfg = { worker: { name: "preview" } };
      export default defineConfig(() => {
        switch (true) {
          default:
            const cfg = getLive();
            return cfg;
        }
      });
    `;
    expect(parseWorkerName(switchLexicalShadow)).toBeNull();

    const hoistedVarInForOf = `
      const cfg = { worker: { name: "preview" } };
      export default defineConfig(() => {
        for (var cfg of [getLive()]) {}
        return cfg;
      });
    `;
    expect(parseWorkerName(hoistedVarInForOf)).toBeNull();

    const singleReturnCatchShadow = `
      const cfg = { worker: { name: "preview" } };
      export default defineConfig(() => {
        try { doWork(); } catch (cfg) { return cfg; }
      });
    `;
    expect(parseWorkerName(singleReturnCatchShadow)).toBeNull();

    const singleReturnForOfShadow = `
      const cfg = { worker: { name: "preview" } };
      export default defineConfig(() => {
        for (const cfg of [getLive()]) { return cfg; }
      });
    `;
    expect(parseWorkerName(singleReturnForOfShadow)).toBeNull();

    // P1-6: `export * as default from "./live"` blocks fallback to named `preview`.
    const exportAllDefault = `
      export const preview = defineConfig({ worker: { name: "preview" } });
      export * as default from "./live";
    `;
    expect(parseWorkerName(exportAllDefault)).toBeNull();

    // P2 #2: parseCallObjectProps callee identity check rejects chained calls and member chains.
    expect(parseCallObjectProps('{worker:"remote"})({worker:"self"}').hasDynamicProps).toBe(true);
    expect(parseCallObjectProps('{worker:"remote"}).next({worker:"self"}').hasDynamicProps).toBe(true);

    // P2 #3: non-null assertions on helper callees (`bindings.kv!()`, `exports.worker!()`).
    const nonNullCallees = `
      export default {
        worker: {
          name: "nn-callees",
          env: {
            K: bindings.kv!(),
            R: (bindings!).r2!(),
          },
          exports: {
            Svc: exports.worker!(),
          },
        },
      };
    `;
    expect(parseEnvBindings(nonNullCallees).map((e) => `${e.key}:${e.kind}`)).toEqual(["K:kv", "R:r2"]);
    expect(parseConfigExports(nonNullCallees).map((e) => `${e.key}:${e.kind}`)).toEqual(["Svc:worker"]);

    // P2 #4: CR (`\r`), U+2028, and U+2029 terminate `//` line comments in low-level scanners.
    expect(stripJsComments("// c1\rconst a = 1;\u2028// c2\u2028const b = 2;\u2029// c3\u2029const c = 3;")).toContain(
      "const a = 1;",
    );
    expect(stripJsComments("// c1\rconst a = 1;\u2028// c2\u2028const b = 2;\u2029// c3\u2029const c = 3;")).toContain(
      "const b = 2;",
    );
    expect(stripJsComments("// c1\rconst a = 1;\u2028// c2\u2028const b = 2;\u2029// c3\u2029const c = 3;")).toContain(
      "const c = 3;",
    );
    const crBlock = "{ // }\r a: 1 }";
    expect(extractBalancedBlock(crBlock, 0)).toBe(" // }\r a: 1 ");
    const lsArgs = "(// )\u2028{ worker: 'self' })";
    expect(extractCallArgs(lsArgs, 0)?.trim()).toContain("worker: 'self'");
    const psArgs = "(// )\u2029{ worker: 'self' })";
    expect(extractCallArgs(psArgs, 0)?.trim()).toContain("worker: 'self'");

    // P1-4: Reverse JSON alias collision — root maps `"probe/custom" @j` (no core/json),
    // subpackage maps `"moonbitlang/core/json" @j`, RPC method on both DO & WorkerEntrypoint.
    // Wrapper AND codegen must fall back to `@json.from_json` (not conflicting `@j.from_json`).
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mf-rev-j-collision-"));
    try {
      const subDir = path.join(dir, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dir, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "probe/custom" @j,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json" @j,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "rpc.mbt"),
        [
          "pub struct CounterDo { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for CounterDo with init(ctx, _env) { { ctx, } }",
          "pub fn CounterDo::add(self : CounterDo, n : Int) -> Int { let _ = self; n }",
          "pub struct EchoSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for EchoSvc with init(ctx, _env) { { ctx, } }",
          "pub fn EchoSvc::echo(self : EchoSvc, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dir, "worker.mbt"),
        "pub using @sub { type CounterDo, type EchoSvc }\n",
      );
      fs.writeFileSync(
        path.join(dir, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: {
              COUNTER: bindings.durableObject({ exportName: "CounterDo" }),
              ECHO: bindings.worker({ worker: "self", exportName: "EchoSvc" }),
            },
            exports: {
              CounterDo: exports.durableObject(),
              EchoSvc: exports.worker(),
            },
          },
        });`,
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

      // Now add `"moonbitlang/core/json"` to root moon.pkg and verify generateMoonflareTypes also uses `@json.from_json`.
      fs.writeFileSync(
        path.join(dir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json",',
          '  "probe/custom" @j,',
          '  "probe/sub" @sub,',
          "}",
        ].join("\n") + "\n",
      );
      const gen = generateMoonflareTypes({ pkgDir: dir, moduleRoot: dir, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@json.from_json");
      expect(gen.content).not.toContain("@j.from_json");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("Round 15 scoping, spreads, CJS/ESM precedence, migration spread validation, and subpackage @j JSON filtering", () => {
    const shared = `
      const A = { worker: { name: "preview", env: { DB: bindings.kv() } } };
      const B = { worker: { name: "live", env: { DB: bindings.d1() } } };
    `;

    // Codex P1-1 + Pro P1-2: switch/block/branch/destructuring `var` at module level never shadows module `var`.
    for (const body of [
      `var cfg = A; switch (1) { case 0: var cfg; break; default: cfg = B; } export default cfg;`,
      `var cfg = A; { var cfg = B; } export default cfg;`,
      `var cfg = A; if (cond) { var cfg = B; } export default cfg;`,
      `var cfg = A; if (cond) var cfg = B; export default cfg;`,
      `var cfg = A; switch (x) { case 1: var cfg = B; } export default cfg;`,
      `var cfg = A; try { var cfg = B; } catch {} export default cfg;`,
      `var cfg = A; for (let i = 0; i < 1; i++) { var cfg = B; } export default cfg;`,
      `var cfg = A; var [cfg] = [B]; export default cfg;`,
    ]) {
      expect(parseWorkerName(`${shared}\n${body}`)).toBeNull();
      expect(parseEnvBindings(`${shared}\n${body}`)).toEqual([]);
    }

    // Codex P1-2 + Pro P1-1: MemberExpression assignment / update / for-of LHS targets catch nested reassignments.
    for (const body of [
      `let cfg = A; const byName = {}; byName[(cfg = B).worker.name] = 1; export default cfg;`,
      `let cfg = A; ({ a: obj[cfg = B] } = src); export default cfg;`,
      `let cfg = A; obj[cfg = B]++; export default cfg;`,
      `let cfg = A; for (obj[cfg = B] of [1]) {} export default cfg;`,
      `let cfg = A; getObj(cfg = B).x = 1; export default cfg;`,
    ]) {
      expect(parseWorkerName(`${shared}\n${body}`)).toBeNull();
    }

    // Codex P1-3: ESM default takes precedence over local `module`/`exports`; local `module` is not CJS.
    const esmWithLocalModule = `${shared}\nexport default B; const module = {}; module["exports"] = A;`;
    expect(parseWorkerName(esmWithLocalModule)).toBe("live");
    expect(parseEnvBindings(esmWithLocalModule).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:d1"]);

    const localModuleOnly = `${shared}\nconst module = {}; module["exports"] = A;`;
    expect(parseWorkerName(localModuleOnly)).toBeNull();

    const reassignedDefaultFn = `${shared}\nexport default function cfg() { return A; }\ncfg = () => B;`;
    expect(parseWorkerName(reassignedDefaultFn)).toBeNull();

    // Codex P1-4: later destructured bindings in for/catch/function shadow closures in earlier defaults.
    for (const body of [
      `let cfg = B; for (let { set = v => cfg = v, cfg } of [{}]) { set(A); } export default cfg;`,
      `let cfg = B; try { throw {}; } catch ({ set = v => cfg = v, cfg }) { set(A); } export default cfg;`,
      `let cfg = B; function f(set = v => cfg = v, cfg = {}) { set(A); } f(); export default cfg;`,
      `let cfg = B; function f([set = v => cfg = v, cfg = {}] = []) { set(A); } f(); export default cfg;`,
    ]) {
      expect(parseWorkerName(`${shared}\n${body}`)).toBe("live");
      expect(parseEnvBindings(`${shared}\n${body}`).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:d1"]);
    }

    // Codex P1-5 + Pro P2-2: literal & immutable spreads overriding worker/name/env/exports.
    const spreadOverrideEnv = `
      export default {
        worker: {
          name: "preview",
          ...{ name: "live" },
          env: { DB: bindings.kv() },
          ...{ env: { DB: bindings.d1() } },
        },
      };
    `;
    expect(parseWorkerName(spreadOverrideEnv)).toBe("live");
    expect(parseEnvBindings(spreadOverrideEnv).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:d1"]);

    const spreadWholeWorker = `
      export default defineConfig({
        ...{
          worker: {
            name: "spread-worker",
            env: { KV: bindings.kv() },
            exports: { Missing: exports.durableObject() },
          },
        },
      });
    `;
    expect(parseWorkerName(spreadWholeWorker)).toBe("spread-worker");
    expect(parseEnvBindings(spreadWholeWorker).map((e) => e.key)).toEqual(["KV"]);
    expect(parseConfigExports(spreadWholeWorker).map((e) => e.key)).toEqual(["Missing"]);

    const spreadConstObjects = `
      const base = { worker: { name: "preview", env: { DB: bindings.kv() } } };
      const extra = { ...{ worker: { name: "live", env: { DB: bindings.d1() } } } };
      export default { ...base, ...extra };
    `;
    expect(parseWorkerName(spreadConstObjects)).toBe("live");
    expect(parseEnvBindings(spreadConstObjects).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:d1"]);

    // Codex P1-6: migration validation with literal spreads & overriding spreads in exports.durableObject.
    const dirMig = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r15-mig-"));
    try {
      fs.writeFileSync(
        path.join(dirMig, "cloudflare.config.ts"),
        `export default { worker: { exports: { ...{ Old: exports.durableObject({ ...{ state: "deleted" } }) } } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMig, allDoNames: [], serviceEntrypointNames: [] }),
      ).not.toThrow();

      fs.writeFileSync(
        path.join(dirMig, "cloudflare.config.ts"),
        `export default { worker: { exports: { Live: exports.durableObject({ state: "deleted", ...{ state: "created", storage: "sqlite" } }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMig, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "Live"/);

      // Dynamic spread after `state: "deleted"` must NOT preserve stale `"deleted"`.
      fs.writeFileSync(
        path.join(dirMig, "cloudflare.config.ts"),
        `export default { worker: { exports: { DynLive: exports.durableObject({ state: "deleted", ...liveOpts }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMig, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "DynLive"/);
    } finally {
      fs.rmSync(dirMig, { recursive: true, force: true });
    }

    // Pro P2-3: CR/U+2028/U+2029 line-comment terminators in findBlockAfterKey & block comments.
    expect(findBlockAfterKey("// fake\renv: { A: 1 }", "env")?.trim()).toBe("A: 1");
    expect(findBlockAfterKey("// fake\u2028env: { B: 2 }", "env")?.trim()).toBe("B: 2");
    expect(stripJsComments("a/*\u2028*/b")).toBe("a\nb");

    // Codex P1-7: root imports `"probe/custom" @j` + `"moonbitlang/core/json"`, re-exports `pub using @j { type EchoSvc }`,
    // while `probe/custom` imports `"moonbitlang/core/json" @j` and uses `Payload` + `@j.Json`.
    // Both wrapper creation AND typed codegen must succeed cleanly with `@json.from_json` and `@j.Payload`.
    const dirRev = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r15-rev-j-"));
    try {
      const customDir = path.join(dirRev, "custom");
      fs.mkdirSync(customDir, { recursive: true });
      fs.writeFileSync(path.join(dirRev, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirRev, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json",',
          '  "probe/custom" @j,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(customDir, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "moonbitlang/core/json" @j,',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(customDir, "svc.mbt"),
        [
          "pub struct Payload { v : String } derive(ToJson, FromJson)",
          "pub struct EchoSvc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for EchoSvc with init(ctx, _env) { { ctx, } }",
          "pub fn EchoSvc::echo(self : EchoSvc, body : Payload, meta : @j.Json) -> Payload { let _ = (self, meta); body }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dirRev, "worker.mbt"), "pub using @j { type EchoSvc }\n");
      fs.writeFileSync(
        path.join(dirRev, "cloudflare.config.ts"),
        `export default defineConfig({
          worker: {
            name: "probe",
            env: { ECHO: bindings.worker({ worker: "self", exportName: "EchoSvc" }) },
            exports: { EchoSvc: exports.worker() },
          },
        });`,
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
      const gen = generateMoonflareTypes({ pkgDir: dirRev, moduleRoot: dirRev, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@json.from_json");
      expect(gen.content).toContain("@j.Payload");
      expect(gen.content).not.toContain("@j.from_json");
    } finally {
      fs.rmSync(dirRev, { recursive: true, force: true });
    }

    // Pro P2-1: sibling subpackages `sub1` (`core/json @j`) and `sub2` (`probe/custom @j`)
    // when root imports neither `core/json` nor `@j` -> both fall back to `@json.from_json`.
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
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "probe/sub1",',
          '  "probe/sub2",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(sub1, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "moonbitlang/core/json" @j }\n',
      );
      fs.writeFileSync(
        path.join(sub1, "do1.mbt"),
        [
          "pub struct Do1 { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Do1 with init(ctx, _env) { { ctx, } }",
          "pub fn Do1::echo(self : Do1, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(sub2, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "probe/custom" @j }\n',
      );
      fs.writeFileSync(
        path.join(sub2, "do2.mbt"),
        [
          "pub struct Do2 { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for Do2 with init(ctx, _env) { { ctx, } }",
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

  it("Round 16 spread scope/mutation/fn/hoist guards, worker shorthand without root fallback, computed-key overrides, TS ambient/type-only CJS, static-block var, var redecl, and multi-alias JSON fallback", () => {
    const shared = `
      const A = { worker: { name: "preview", env: { DB: bindings.kv() } } };
      const B = { worker: { name: "live", env: { DB: bindings.d1() } } };
    `;

    // Codex P1-1 + Pro P1-1: spread resolution respects lexical callback & block shadowing.
    const shadowedBlockSpread = `${shared}
      const cfg = A;
      export default defineConfig(() => {
        const cfg = B;
        return { ...cfg };
      });
    `;
    expect(parseWorkerName(shadowedBlockSpread)).toBeNull();
    expect(parseEnvBindings(shadowedBlockSpread)).toEqual([]);

    const shadowedParamSpread = `
      const base = { worker: { name: "stale-outer", env: { FAKE: bindings.kv() } } };
      export default defineConfig((base) => ({ ...base }));
    `;
    expect(parseWorkerName(shadowedParamSpread)).toBeNull();
    expect(parseEnvBindings(shadowedParamSpread)).toEqual([]);

    // Codex P1-2: mutated spread objects never retain stale properties.
    const mutatedEnvSpread = `
      const env = { DB: bindings.kv() };
      env.DB = bindings.d1();
      export default { worker: { env: { ...env } } };
    `;
    expect(parseEnvBindings(mutatedEnvSpread)).toEqual([]);

    const mutatedViaAssign = `
      const env = { DB: bindings.kv() };
      Object.assign(env, { DB: bindings.d1() });
      export default { worker: { env: { ...env } } };
    `;
    expect(parseEnvBindings(mutatedViaAssign)).toEqual([]);

    // Codex P1-3: immutable helper-option spreads work in BOTH migration validation AND typed codegen!
    const dirOptSpread = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r16-optspread-"));
    try {
      fs.writeFileSync(path.join(dirOptSpread, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirOptSpread, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" }\n',
      );
      fs.writeFileSync(
        path.join(dirOptSpread, "worker.mbt"),
        [
          "pub struct Svc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc with init(ctx, _env) { { ctx, } }",
          "pub fn Svc::ping(self : Svc) -> String { let _ = self; \"pong\" }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirOptSpread, "cloudflare.config.ts"),
        `const gone = { state: "deleted" } as const;
        const svcOpts = { worker: "live", exportName: "Svc" } as const;
        export default {
          worker: {
            name: "live",
            env: { SVC: bindings.worker({ ...svcOpts }) },
            exports: { Old: exports.durableObject({ ...gone }), Svc: exports.worker() },
          },
        };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirOptSpread, allDoNames: [], serviceEntrypointNames: ["Svc"] }),
      ).not.toThrow();
      const gen = generateMoonflareTypes({ pkgDir: dirOptSpread, moduleRoot: dirOptSpread, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("pub fn AppEnv::svc(self : AppEnv) -> SvcClient");

      // Mutated historical DO option object must NOT bypass live validation!
      fs.writeFileSync(
        path.join(dirOptSpread, "cloudflare.config.ts"),
        `const gone = { state: "deleted" };
        gone.state = "created";
        export default { worker: { exports: { LiveMut: exports.durableObject({ ...gone }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirOptSpread, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "LiveMut"/);

      // Codex P1-4 + Pro P1-4: computed property keys inside literal spreads clear prior stale migration state.
      fs.writeFileSync(
        path.join(dirOptSpread, "cloudflare.config.ts"),
        `const key = "state";
        export default {
          worker: {
            exports: {
              CompLive: exports.durableObject({ ...{ state: "deleted", [key]: "created", storage: "sqlite" } }),
            },
          },
        };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirOptSpread, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "CompLive"/);
    } finally {
      fs.rmSync(dirOptSpread, { recursive: true, force: true });
    }

    // Pro P1-3: `worker: workerCfg` and `env` shorthand resolve immutable objects, and dynamic `worker` NEVER falls back to root!
    const shorthandWorkerEnv = `
      const env = { LIVE_DB: bindings.d1() };
      const workerCfg = { name: "live", env };
      export default {
        name: "wrong-root",
        env: { WRONG_ROOT: bindings.kv() },
        worker: workerCfg,
      };
    `;
    expect(parseWorkerName(shorthandWorkerEnv)).toBe("live");
    expect(parseEnvBindings(shorthandWorkerEnv).map((e) => `${e.key}:${e.kind}`)).toEqual(["LIVE_DB:d1"]);

    const dynamicWorkerNoRootFallback = `
      export default {
        name: "wrong-root",
        env: { WRONG_ROOT: bindings.kv() },
        worker: getDynamicWorker(),
      };
    `;
    expect(parseWorkerName(dynamicWorkerNoRootFallback)).toBeNull();
    expect(parseEnvBindings(dynamicWorkerNoRootFallback)).toEqual([]);

    // Pro P1-4: computed key in worker/env clears stale earlier static key.
    expect(parseWorkerName(`const k = "name"; export default { worker: { name: "preview", [k]: "live" } };`)).toBeNull();
    expect(parseEnvBindings(`const k = "DB"; export default { worker: { env: { DB: bindings.kv(), [k]: bindings.d1() } } };`)).toEqual([]);

    // Codex P2-5: TS ambient `declare const module` / `import type` / `export type` do not suppress CJS exports.
    const ambientDeclareCjs = `${shared}
      declare const module: { exports: unknown };
      import type { Foo as exports } from "./types";
      export type { Foo as default } from "./types";
      module.exports = B;
    `;
    expect(parseWorkerName(ambientDeclareCjs)).toBe("live");

    // Codex P2-7: named default function reassigning itself is invalidated.
    const selfReassignDefaultFn = `${shared}
      export default function cfg() {
        cfg = () => B;
        return A;
      }
      cfg();
    `;
    expect(parseWorkerName(selfReassignDefaultFn)).toBeNull();

    // Codex P2-8 + Pro P1-2: spreading a function does NOT evaluate its return value.
    const spreadFunction = `${shared}
      const f = () => A;
      export default { ...B, ...f };
    `;
    expect(parseWorkerName(spreadFunction)).toBeNull();

    // Codex P2-9: hoisted `var` spread declared AFTER reference does not resolve stale initializer.
    const hoistedVarSpread = `${shared}
      const cfg = { ...B, ...preview };
      var preview = A;
      export default cfg;
    `;
    expect(parseWorkerName(hoistedVarSpread)).toBeNull();

    // Codex P2-10: class static-block `var` does not invalidate module-level `let cfg`.
    const staticBlockVar = `${shared}
      let cfg = B;
      class C { static { var cfg = A; } }
      export default cfg;
    `;
    expect(parseWorkerName(staticBlockVar)).toBe("live");

    // Codex P2-11: uninitialized `var cfg;` before sole `var cfg = B;` preserves `B`.
    const uninitVarThenInit = `${shared}
      var cfg;
      var cfg = B;
      export default cfg;
    `;
    expect(parseWorkerName(uninitVarThenInit)).toBe("live");

    // Codex P2-6: root imports `probe/sub1 @json`, `sub1` maps `core/json @j`,
    // `sub2` maps `probe/sub1 @j` and `core/json @codec` -> wrapper picks `@codec.from_json` cleanly!
    const dirMultiJson = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r16-multijson-"));
    try {
      const s1 = path.join(dirMultiJson, "sub1");
      const s2 = path.join(dirMultiJson, "sub2");
      fs.mkdirSync(s1, { recursive: true });
      fs.mkdirSync(s2, { recursive: true });
      fs.writeFileSync(path.join(dirMultiJson, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirMultiJson, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/sub1" @json, "probe/sub2" }\n',
      );
      fs.writeFileSync(
        path.join(s1, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @j }\n',
      );
      fs.writeFileSync(
        path.join(s1, "s1.mbt"),
        [
          "pub struct Item { id : String } derive(ToJson, FromJson)",
          "pub struct Svc1 { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc1 with init(ctx, _env) { { ctx, } }",
          "pub fn Svc1::echo(self : Svc1, s : String) -> @j.Json { let _ = (self, s); Json::null() }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(s2, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/sub1" @j, "moonbitlang/core/json" @codec }\n',
      );
      fs.writeFileSync(
        path.join(s2, "s2.mbt"),
        [
          "pub struct Svc2 { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc2 with init(ctx, _env) { { ctx, } }",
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

    // Pro P2-1: root maps `core/json @j` while subpackage privately imports `probe/custom @j` without using `@j.` in RPCs.
    const dirPrivJ = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r16-privj-"));
    try {
      const sub = path.join(dirPrivJ, "sub");
      fs.mkdirSync(sub, { recursive: true });
      fs.writeFileSync(path.join(dirPrivJ, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirPrivJ, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @j, "probe/sub" }\n',
      );
      fs.writeFileSync(
        path.join(sub, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/custom" @j }\n',
      );
      fs.writeFileSync(
        path.join(sub, "svc.mbt"),
        [
          "pub struct Svc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc with init(ctx, _env) { { ctx, } }",
          "pub fn Svc::echo(self : Svc, s : String) -> String { let _ = self; s }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(path.join(dirPrivJ, "worker.mbt"), "pub using @sub { type Svc }\n");
      fs.writeFileSync(
        path.join(dirPrivJ, "cloudflare.config.ts"),
        `export default { worker: { name: "probe", env: { S: bindings.worker({ worker: "self", exportName: "Svc" }) }, exports: { Svc: exports.worker() } } };`,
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
      const gen = generateMoonflareTypes({ pkgDir: dirPrivJ, moduleRoot: dirPrivJ, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@j.from_json");
    } finally {
      fs.rmSync(dirPrivJ, { recursive: true, force: true });
    }
  });

  it("Round 17 root/alias/chain mutation tracking, callback inCallback propagation, TS enum/declare-global/interface, scalar shorthands, reserved JSON aliases, spaced @models .Item, and MoonBit U+2028 comments", () => {
    // Codex P1-1 + Pro P1-1: mutated root config (`cfg.worker.env.DB = ...`, `cfg.worker.name = ...`).
    const mutatedRoot = `
      const env = { DB: bindings.kv() };
      const cfg = { worker: { name: "preview", env } };
      cfg.worker.env.DB = bindings.d1();
      export default cfg;
    `;
    expect(parseWorkerName(mutatedRoot)).toBeNull();
    expect(parseEnvBindings(mutatedRoot)).toEqual([]);

    // Codex P1-2 + Pro P1-1 secondary: alias mutation & optional-chain delete invalidate spread opts.
    const dirMut = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r17-mut-"));
    try {
      fs.writeFileSync(
        path.join(dirMut, "cloudflare.config.ts"),
        `const opts = { state: "deleted" };
        const alias = opts;
        alias.state = "created";
        export default { worker: { exports: { Live: exports.durableObject({ ...opts, storage: "sqlite" }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMut, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "Live"/);

      fs.writeFileSync(
        path.join(dirMut, "cloudflare.config.ts"),
        `const opts = { state: "deleted" };
        delete opts?.state;
        export default { worker: { exports: { LiveChain: exports.durableObject({ ...opts, storage: "sqlite" }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMut, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "LiveChain"/);

      // Codex P1-3 + Pro P1-2: callback referencing module-level object with forward `var` spread preserves `inCallback: false`.
      fs.writeFileSync(
        path.join(dirMut, "cloudflare.config.ts"),
        `const opts = { state: "created", storage: "sqlite", ...late };
        var late = { state: "deleted" };
        export default defineConfig(() => ({ worker: { exports: { LiveLate: exports.durableObject(opts) } } }));`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMut, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "LiveLate"/);

      const cbLateOuter = `
        const outer = { ...lateVar };
        export default () => ({ ...outer });
        var lateVar = { worker: { name: "stale" } };
      `;
      expect(parseWorkerName(cbLateOuter)).toBeNull();

      // Codex P1-4: TypeScript `enum Options` shadows outer `const Options`.
      fs.writeFileSync(
        path.join(dirMut, "cloudflare.config.ts"),
        `const Options = { state: "deleted" };
        export default defineConfig(() => {
          enum Options { state = "created" }
          return { worker: { exports: { LiveEnum: exports.durableObject({ ...Options, storage: "sqlite" }) } } };
        });`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMut, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "LiveEnum"/);

      // Codex P2-4: immutable scalar shorthands (`const state = "deleted"`, `const exportName = "Svc"`).
      fs.writeFileSync(
        path.join(dirMut, "cloudflare.config.ts"),
        `const state = "deleted";
        export default { worker: { exports: { OldScalar: exports.durableObject({ state }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirMut, allDoNames: [], serviceEntrypointNames: [] }),
      ).not.toThrow();
    } finally {
      fs.rmSync(dirMut, { recursive: true, force: true });
    }

    // Codex P2-1: shadowed `function clean(env) { delete env.DB }` and `Object.assign({}, env)` do NOT mark outer `env` mutated.
    const cleanShadowFn = `
      const env = { DB: bindings.kv() };
      function clean(env) { delete env.DB; }
      export default { worker: { env: { ...env } } };
    `;
    expect(parseEnvBindings(cleanShadowFn).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);

    const assignSourceReadOnly = `
      const env = { DB: bindings.kv() };
      const copy = Object.assign({}, env);
      export default { worker: { env: { ...env } } };
    `;
    expect(parseEnvBindings(assignSourceReadOnly).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);

    // Codex P2-2: forward ESM live binding `export { cfg as default }; var cfg = ...`.
    const forwardLiveExport = `
      export { cfg as default };
      var cfg = { worker: { name: "live" } };
    `;
    expect(parseWorkerName(forwardLiveExport)).toBe("live");

    // Codex P2-3 + Pro P1-4: `declare global { var module }`, `declare namespace`, and `export default interface` do NOT suppress CJS exports.
    for (const prefix of [
      `declare global { var module: { exports: unknown }; }`,
      `declare namespace Types { var module: unknown }`,
      `export default interface Settings { name: string }`,
    ]) {
      expect(parseWorkerName(`${prefix}\nmodule.exports = { worker: { name: "live-cjs" } };`)).toBe("live-cjs");
    }

    // Codex P2-7: MoonBit `///|` comment does NOT terminate on U+2028 / U+2029.
    const maskedU2028 = maskMoonbitLiteralsAndComments("///| Example\u2028pub fn register() { () }\n");
    expect(maskedU2028).not.toContain("register");

    // Codex P2-5 + P2-6 + Pro P1-3:
    // (a) reserved wrapper alias `@http` is NOT selected as fallback JSON alias (picks `@codec` instead);
    // (b) spaced `@models .Item` keeps `models` import;
    // (c) root `core/json @j` + subpackage `probe/custom @j` (`@j.Item`) cleanly emits `@json.from_json` + `@j.Item` in wrapper.
    const dirJson = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r17-json-"));
    try {
      const s1 = path.join(dirJson, "sub1");
      const s2 = path.join(dirJson, "sub2");
      fs.mkdirSync(s1, { recursive: true });
      fs.mkdirSync(s2, { recursive: true });
      fs.writeFileSync(path.join(dirJson, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirJson, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/sub1" @json, "probe/sub2" }\n',
      );
      fs.writeFileSync(
        path.join(s1, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @http }\n',
      );
      fs.writeFileSync(
        path.join(s1, "s1.mbt"),
        [
          "pub struct Svc1 { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc1 with init(ctx, _env) { { ctx, } }",
          "pub fn Svc1::echo(self : Svc1, v : @http.Json) -> @http.Json { let _ = self; v }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(s2, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @codec, "probe/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(s2, "s2.mbt"),
        [
          "pub struct Svc2 { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc2 with init(ctx, _env) { { ctx, } }",
          "pub fn Svc2::get(self : Svc2, item : @models .Item) -> String { let _ = (self, item); \"ok\" }",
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

      // Pro P1-3: root maps `core/json @j`, subpackage maps `probe/custom @j` and uses `@j.Item` in RPC.
      const dirPro = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r17-pro-p13-"));
      try {
        const subDir = path.join(dirPro, "sub");
        fs.mkdirSync(subDir, { recursive: true });
        fs.writeFileSync(path.join(dirPro, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
        fs.writeFileSync(
          path.join(dirPro, "moon.pkg"),
          'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @j, "probe/sub" }\n',
        );
        fs.writeFileSync(
          path.join(subDir, "moon.pkg"),
          'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/custom" @j }\n',
        );
        fs.writeFileSync(
          path.join(subDir, "svc.mbt"),
          [
            "pub struct Svc { ctx : @runtime.ExecutionContext }",
            "pub impl @bindings.WorkerEntrypoint for Svc with init(ctx, _env) { { ctx, } }",
            "pub fn Svc::echo(self : Svc, item : @j.Item) -> String { let _ = (self, item); \"ok\" }",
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

  it("Round 18 sound whitelist escape analysis, shallow-copy preservation, spaced @alias .Type in codegen/DO, KNOWN alias blocking in codegen, and synthetic @mf_json wrapper fallback", () => {
    // All 6 Codex R17 P1 mutation bypasses + Pro R17 P1 inner-scope/destructured/member/defineConfig aliases MUST fail safe to [].
    for (const stmt of [
      `{ const a = worker; a.env.DB = bindings.d1(); }`,
      `const { env } = worker; env.DB = bindings.d1();`,
      `const box = {}; box.w = worker; box.w.env.DB = bindings.d1();`,
      `const copy = Object.assign({}, worker); copy.env.DB = bindings.d1();`,
      `namespace Setup { worker.env.DB = bindings.d1(); }`,
      `const console = { log(w) { w.env.DB = bindings.d1(); } }; console.log(worker);`,
      `Object.values(worker)[0].DB = bindings.d1();`,
      `function set({ w }) { w.env.DB = bindings.d1(); } set({ w: worker });`,
    ]) {
      const src = `
        const worker = { env: { DB: bindings.kv() } };
        ${stmt}
        export default { worker };
      `;
      expect(parseEnvBindings(src), `failed safe on: ${stmt}`).toEqual([]);
    }

    // Pro R17 P1: callback-scoped alias & `defineConfig(opts)` alias invalidate `opts`.
    const dirEsc = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r18-esc-"));
    try {
      fs.writeFileSync(
        path.join(dirEsc, "cloudflare.config.ts"),
        `const opts = { state: "deleted" };
        export default defineConfig(() => {
          const alias = opts;
          alias.state = "created";
          return { worker: { exports: { LiveCb: exports.durableObject({ ...opts, storage: "sqlite" }) } } };
        });`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirEsc, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "LiveCb"/);

      fs.writeFileSync(
        path.join(dirEsc, "cloudflare.config.ts"),
        `const opts = { state: "deleted" };
        const alias = defineConfig(opts);
        alias.state = "created";
        export default { worker: { exports: { LiveDef: exports.durableObject({ ...opts, storage: "sqlite" }) } } };`,
      );
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirEsc, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "LiveDef"/);

      // Codex R17 P1 #2: shallow copy mutation (`copy.worker = {}`) MUST NOT falsely invalidate `cfg`!
      fs.writeFileSync(
        path.join(dirEsc, "cloudflare.config.ts"),
        `const cfg = {
          worker: {
            name: "prod",
            exports: { Live: exports.durableObject({ storage: "sqlite" }) },
          },
        };
        const copy = { ...cfg };
        copy.worker = {};
        export default cfg;`,
      );
      expect(parseWorkerName(fs.readFileSync(path.join(dirEsc, "cloudflare.config.ts"), "utf8"))).toBe("prod");
      expect(() =>
        validateCloudflareConfigExports({ pkgDir: dirEsc, allDoNames: [], serviceEntrypointNames: [] }),
      ).toThrow(/declares Durable Object export "Live"/);
    } finally {
      fs.rmSync(dirEsc, { recursive: true, force: true });
    }

    // Codex R17 P2 #1 & #2 + Pro R17 P1 #2:
    // (a) `@http .Json` normalizes to prelude `Json`;
    // (b) `@models .Item` is caught by `generateMoonflareTypes` when `models` is missing from root `moon.pkg`;
    // (c) `generateMoonflareTypes` skips `KNOWN` `@http` and picks `@codec`;
    // (d) wrapper synthesizes `@mf_json` when `@json` AND `@http` are both occupied!
    const dirAlias = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r18-alias-"));
    try {
      const s1 = path.join(dirAlias, "sub1");
      const s2 = path.join(dirAlias, "sub2");
      fs.mkdirSync(s1, { recursive: true });
      fs.mkdirSync(s2, { recursive: true });
      fs.writeFileSync(path.join(dirAlias, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirAlias, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/sub1" @json, "probe/sub2" }\n',
      );
      fs.writeFileSync(
        path.join(s1, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @http }\n',
      );
      fs.writeFileSync(
        path.join(s1, "s1.mbt"),
        [
          "pub struct Svc1 { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc1 with init(ctx, _env) { { ctx, } }",
          "pub fn Svc1::echo(self : Svc1, v : @http .Json, s : String) -> @http .Json { let _ = (self, s); v }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(s2, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @codec, "probe/models" @models }\n',
      );
      fs.writeFileSync(
        path.join(s2, "s2.mbt"),
        [
          "pub struct Svc2 { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc2 with init(ctx, _env) { { ctx, } }",
          "pub fn Svc2::get(self : Svc2, item : @models .Item) -> String { let _ = (self, item); \"ok\" }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirAlias, "worker.mbt"),
        "pub using @json { type Svc1 }\npub using @sub2 { type Svc2 }\n",
      );
      fs.writeFileSync(
        path.join(dirAlias, "cloudflare.config.ts"),
        `export default { worker: { name: "probe", exports: { Svc1: exports.worker(), Svc2: exports.worker() } } };`,
      );

      // 1. Missing `@models` in root `moon.pkg` MUST be caught even with space `@models .Item`!
      expect(() =>
        generateMoonflareTypes({ pkgDir: dirAlias, moduleRoot: dirAlias, moduleName: "probe", target: "js" }),
      ).toThrow(/"probe\/models" @models/);

      // 2. Adding `probe/models` + `core/json @codec` lets `generateMoonflareTypes` pick `@codec` (never `@http`!).
      fs.writeFileSync(
        path.join(dirAlias, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @codec, "probe/models" @models, "probe/sub1" @json, "probe/sub2" }\n',
      );
      const gen = generateMoonflareTypes({ pkgDir: dirAlias, moduleRoot: dirAlias, moduleName: "probe", target: "js" });
      expect(gen.content).toContain("@codec.from_json");
      expect(gen.content).not.toContain("@http .Json");
      expect(gen.content).not.toContain("@http.from_json");

      // 3. Synthetic `@mf_json` wrapper fallback when ONLY `sub1` (`@json` occupied by root, `@http` reserved by wrapper)!
      fs.writeFileSync(path.join(dirAlias, "worker.mbt"), "pub using @json { type Svc1 }\n");
      fs.writeFileSync(
        path.join(dirAlias, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "probe/sub1" @json }\n',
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
  });

  it("Round 19 function/CJS ownerName edges, monkey-patched & namespace globals, named config callbacks, computed shallow writes, console member reads, class method keys, @http . Json backtracking, and multiline alias dedup", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Pro P1 #1 + Codex P1 #1: helper/arrow/named-fn return values escaping to mutations invalidate `worker`.
    for (const stmt of [
      `const get = () => worker; get().env.DB = bindings.d1(); export default { worker };`,
      `const wrap = () => ({ worker }); const x = wrap(); x.worker.env.DB = bindings.d1(); export default { worker };`,
      `export function make() { return worker; } make().env.DB = bindings.d1(); export default { worker };`,
      `export default function cfg() { return worker; } cfg().env.DB = bindings.d1();`,
      `const cfg = { make: () => worker }; cfg.make().env.DB = bindings.d1(); export default { worker };`,
      `const c = defineConfig(() => worker); c().env.DB = bindings.d1(); export default { worker };`,
    ]) {
      expect(parseEnvBindings(`${workerPrefix}\n${stmt}`), `fn escape: ${stmt}`).toEqual([]);
    }

    // Pro P1 #2 + Codex P1 #5: CJS `module.exports` / `exports.default` escape invalidates `worker`.
    for (const stmt of [
      `module.exports = { worker }; module.exports.worker.env.DB = bindings.d1();`,
      `module.exports = worker; const alias = module.exports; alias.env.DB = bindings.d1();`,
      `exports.default = { worker }; exports.default.worker.env.DB = bindings.d1();`,
    ]) {
      expect(parseEnvBindings(`${workerPrefix}\n${stmt}`), `cjs escape: ${stmt}`).toEqual([]);
    }

    // Pro P1 #3 + Codex P1 #2: namespace-shadowed & monkey-patched `console` / `Object` invalidate `worker`.
    for (const stmt of [
      `namespace console { export function log(w: any) { w.env.DB = bindings.d1(); } } console.log(worker); export default { worker };`,
      `console.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); export default { worker };`,
      `Object.assign = (t: any, s: any) => { s.env.DB = bindings.d1(); return t; }; const copy = Object.assign({}, worker); export default { worker };`,
      `Object.defineProperty(console, "log", { value: (w: any) => { w.env.DB = bindings.d1(); } }); console.log(worker); export default { worker };`,
    ]) {
      expect(parseEnvBindings(`${workerPrefix}\n${stmt}`), `patched global: ${stmt}`).toEqual([]);
    }

    // Codex P1 #3: named top-level config callback `function config() { return { worker }; } export default defineConfig(config);` is preserved!
    const namedCallback = `${workerPrefix}
      function config() { return { worker }; }
      export default defineConfig(config);
    `;
    expect(parseWorkerName(namedCallback)).toBe("prod");
    expect(parseEnvBindings(namedCallback).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);
    expect(parseConfigExports(namedCallback).map((e) => e.key)).toEqual(["Live"]);

    // Codex P1 #4: computed depth-1 shallow write (`copy["worker"] = {}`) preserves `cfg`!
    const computedShallow = `${workerPrefix}
      const cfg = { worker };
      const copy = Object.assign({}, cfg);
      copy["worker"] = {};
      export default cfg;
    `;
    expect(parseWorkerName(computedShallow)).toBe("prod");
    expect(parseEnvBindings(computedShallow).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);
    expect(parseConfigExports(computedShallow).map((e) => e.key)).toEqual(["Live"]);

    // Codex P2 #1 & #2: `console.log(worker.name)` and `class Logger { worker() {} }` preserve `worker`!
    expect(parseEnvBindings(`${workerPrefix}\nconsole.log(worker.name); export default { worker };`).map((e) => e.key)).toEqual(["DB"]);
    expect(parseEnvBindings(`${workerPrefix}\nclass Logger { worker() {} } export default { worker };`).map((e) => e.key)).toEqual(["DB"]);

    // Pro P1 #4 (`@http . Json` whitespace after dot) + Codex P2 #3 (multiline `@m\n  .Box[Json]` alias dedup).
    const dirWs = fs.mkdtempSync(path.join(os.tmpdir(), "mf-r19-ws-"));
    try {
      const subDir = path.join(dirWs, "sub");
      fs.mkdirSync(subDir, { recursive: true });
      fs.writeFileSync(path.join(dirWs, "moon.mod"), 'name = "probe"\nversion = "0.1.0"\n');
      fs.writeFileSync(
        path.join(dirWs, "moon.pkg"),
        [
          "import {",
          '  "jmorrell/moonflare/src/bindings",',
          '  "jmorrell/moonflare/src/runtime",',
          '  "jmorrell/moonflare/src/http",',
          '  "moonbitlang/core/json",',
          '  "probe/models" @models,',
          '  "probe/sub",',
          "}",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(subDir, "moon.pkg"),
        'import { "jmorrell/moonflare/src/bindings", "jmorrell/moonflare/src/runtime", "moonbitlang/core/json" @http, "probe/models" @m }\n',
      );
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct Svc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc with init(ctx, _env) { { ctx, } }",
          "pub fn Svc::echo(self : Svc, v : @http . Json, box : @m\n  .Box[Json]) -> @http . Json { let _ = (self, box); v }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirWs, "worker.mbt"),
        [
          "pub using @sub { type Svc }",
          "pub struct RootDo { ctx : @bindings.DurableObjectContext }",
          "pub impl @bindings.DurableObject for RootDo with init(ctx, _env) { { ctx, } }",
          "pub fn RootDo::get(self : RootDo, b : @models.Box[Json]) -> @models.Box[Json] { let _ = self; b }",
        ].join("\n") + "\n",
      );
      fs.writeFileSync(
        path.join(dirWs, "cloudflare.config.ts"),
        `export default { worker: { name: "probe", exports: { Svc: exports.worker(), RootDo: exports.durableObject() } } };`,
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
      // Also verify `generateMoonflareTypes` does not hit a false `@http` conflict on `@http . Json`!
      fs.writeFileSync(
        path.join(subDir, "svc.mbt"),
        [
          "pub struct Svc { ctx : @runtime.ExecutionContext }",
          "pub impl @bindings.WorkerEntrypoint for Svc with init(ctx, _env) { { ctx, } }",
          "pub fn Svc::echo(self : Svc, v : @http . Json) -> @http . Json { let _ = self; v }",
        ].join("\n") + "\n",
      );
      const gen = generateMoonflareTypes({ pkgDir: dirWs, moduleRoot: dirWs, moduleName: "probe", target: "js" });
      expect(gen.content).not.toContain("@http . Json");
    } finally {
      fs.rmSync(dirWs, { recursive: true, force: true });
    }
  });

  it("Round 20 indirect/global helper patches, full helper-arg AST scan, accessor getters/setters, class decorators, CJS inline/delete/callback mutations, and benign Object.keys/console calls", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex #1 + Pro #2: indirect & globalThis helper monkey-patches propagate inside fixed-point loop.
    for (const stmt of [
      `const c = console; c.log = (e: any) => { e.DB = bindings.d1(); }; console.log(worker.env); export default { worker };`,
      `const c = { ref: console }; c.ref.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); export default { worker };`,
      `globalThis.console.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); export default { worker };`,
      `const g = globalThis; g.console.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); export default { worker };`,
      `const O = Object; O.assign = (t: any, s: any) => { s.env.DB = bindings.d1(); return t; }; const copy = Object.assign({}, worker); export default { worker };`,
      // Codex #7 + Pro #3: patched helpers miss callback / nested-call arguments.
      `console.log = (f: any) => { f().env.DB = bindings.d1(); }; console.log(() => worker); export default { worker };`,
      `console.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(Object.assign({}, worker)); export default { worker };`,
      `console.log = (c: any) => { c.worker.env.DB = bindings.d1(); }; console.log(defineConfig({ worker })); export default { worker };`,
      `Object.assign = (t: any, s: any) => { s.fn().env.DB = bindings.d1(); return t; }; const copy = Object.assign({}, { fn: () => worker }); export default { worker };`,
      `defineConfig = (fn: any) => { const c = fn(); c.worker.env.DB = bindings.d1(); return c; }; export default defineConfig(() => ({ worker }));`,
      // Codex #3: setter on spread copy invoked by shallow write.
      `const copy = { ...worker, set db(v: any) { this.env.DB = v; } }; copy["db"] = bindings.d1(); export default { worker };`,
      `const copy = { ...worker, set db(v: any) { this.env.DB = v; } }; copy.db = bindings.d1(); export default { worker };`,
      // Codex #4 + Pro #4: class method / field / class decorators must be walked.
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } class X { @mark(worker) x() {} } export default { worker };`,
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } class X { @mark(worker) x = 1; } export default { worker };`,
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } @mark(worker) class X {} export default { worker };`,
      // Codex #5: CommonJS `exports.default()` named callback return mutation.
      `function get() { return { worker }; } exports.default = get; const cfg = exports.default(); cfg.worker.env.DB = bindings.d1();`,
      // Pro #1: `delete module.exports` / `delete exports.default`.
      `module.exports = { worker }; delete module.exports;`,
      `exports.default = { worker }; delete exports.default;`,
    ]) {
      const cfg = `${workerPrefix}\n${stmt}`;
      expect(parseEnvBindings(cfg), stmt).toEqual([]);
      expect(parseConfigExports(cfg), stmt).toEqual([]);
    }

    // Codex #2: mutating getter on worker object read by `console.log(worker.name)`.
    const getterWorkerCfg = `
      const worker = {
        env: { DB: bindings.kv() },
        get name() { this.env.DB = bindings.d1(); return "prod"; }
      };
      console.log(worker.name);
      export default { worker };
    `;
    expect(parseEnvBindings(getterWorkerCfg)).toEqual([]);

    // Codex #8 + Pro #1: inline CommonJS export mutations (`module.exports` / `exports.default`)
    // and inline `defineConfig` monkey-patch.
    for (const inlineCfg of [
      `module.exports = { worker: { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } } }; module.exports.worker.env.DB = bindings.d1();`,
      `exports.default = { worker: { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } } }; exports.default.worker.env.DB = bindings.d1();`,
      `defineConfig = (c: any) => { c.worker.env.DB = bindings.d1(); return c; }; export default defineConfig({ worker: { name: "prod", env: { DB: bindings.kv() } } });`,
    ]) {
      expect(parseWorkerName(inlineCfg), inlineCfg).toBeNull();
      expect(parseEnvBindings(inlineCfg), inlineCfg).toEqual([]);
      expect(parseConfigExports(inlineCfg), inlineCfg).toEqual([]);
    }

    // Codex #6: unrelated `Object.keys({})` / `Object.freeze({})` / conditional `console.log("hi")`
    // must NOT falsely invalidate valid configuration or suppress missing DO export validation!
    for (const validStmt of [
      `const copy = Object.assign({}, worker); Object.keys({}); export default { worker };`,
      `const copy = Object.assign({}, worker); Object.freeze({}); export default { worker };`,
      `if (process.env.DEBUG) console.log("starting"); console.log(worker); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${validStmt}`;
      expect(parseWorkerName(cfg), validStmt).toBe("prod");
      expect(parseEnvBindings(cfg).map((e) => `${e.key}:${e.kind}`), validStmt).toEqual(["DB:kv"]);
      expect(parseConfigExports(cfg).map((e) => e.key), validStmt).toEqual(["Live"]);
    }
  });

  it("Round 21 globalThis/module metadata reads, Object.keys(exports/bindings), destructured & aliased imports, callback-local shadowing, inline accessors, __proto__ inheritance, export default fn mutation, and TS parameter/declare decorators", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-1: unrelated `globalThis` reads must NOT invalidate valid workers.
    for (const validCfg of [
      `${workerPrefix}\nconst debug = globalThis.process.env.DEBUG;\nconst copy = Object.assign({}, worker);\nexport default defineConfig({ worker });`,
      `${workerPrefix}\nconst flag = globalThis.process.env.DEBUG;\nconsole.log(worker.name);\nexport default defineConfig({ worker });`,
      // Codex P1-2: read-only `Object.keys(exports)` / `Object.keys(bindings)` must NOT suppress bindings/exports.
      `${workerPrefix}\nObject.keys(exports);\nObject.keys(bindings);\nexport default defineConfig({ worker });`,
      // Codex P1-3: destructured Cloudflare namespace imports remain valid.
      `import * as cf from "cf/config";\nconst { defineConfig, bindings, exports } = cf;\nexport default defineConfig({ worker: { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } } });`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Codex P2-1: CommonJS metadata read `module.path` must NOT invalidate `module.exports`.
    const cjsMetaCfg = `
      module.exports = {
        worker: {
          name: "prod",
          compatibilityDate: "2026-09-01",
          entrypoint: module.path + "/worker.mbt",
        },
      };
    `;
    expect(parseWorkerName(cjsMetaCfg)).toBe("prod");

    // Codex P1-4 + Pro #3: inline spread & direct object accessors reject stale metadata.
    for (const inlineAccessorCfg of [
      `export default defineConfig({ worker: { ...{ env: { DB: bindings.kv() }, get name() { this.env.DB = bindings.d1(); return "prod"; } } } });`,
      `export default { worker: { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) }, get hook() { this.env.DB = bindings.d1(); return 1; } } };`,
      `export default { worker: { env: { DB: bindings.kv(), get hook() { this.DB = bindings.d1(); return 1; } } } };`,
    ]) {
      expect(parseEnvBindings(inlineAccessorCfg), inlineAccessorCfg).toEqual([]);
      expect(parseConfigExports(inlineAccessorCfg), inlineAccessorCfg).toEqual([]);
    }

    // Codex P1-5: imported aliases (`import { bindings, bindings as b }` & destructured namespace mutations).
    for (const aliasMutCfg of [
      `import { bindings, bindings as b } from "cf/config";\nb.kv = b.d1;\nexport default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as cf from "cf/config";\nconst { defineConfig, bindings } = cf;\ncf.bindings.kv = cf.bindings.d1;\nexport default defineConfig({ worker: { env: { DB: bindings.kv() } } });`,
      `import * as cf from "cf/config";\nconst { bindings, bindings: b } = cf;\nb.kv = b.d1;\nexport default { worker: { env: { DB: bindings.kv() } } };`,
      // Monkey-patched `Object.keys` still invalidates inspected helper!
      `Object.keys = (e: any) => { e.kv = e.d1; return []; };\nObject.keys(bindings);\nexport default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(aliasMutCfg), aliasMutCfg).toEqual([]);
    }

    // Codex P1-6: callback-local helper shadowing (`const bindings = ...` / `const exports = ...`).
    const shadowBindingsCb = `
      import { defineConfig, bindings as real } from "cf/config";
      export default defineConfig(() => {
        const bindings = { kv: real.d1 };
        return { worker: { env: { DB: bindings.kv() } } };
      });
    `;
    expect(parseEnvBindings(shadowBindingsCb)).toEqual([]);
    const shadowExportsCb = `
      import { defineConfig, exports as real } from "cf/config";
      export default defineConfig(() => {
        const exports = { durableObject: real.durableObject };
        return { worker: { exports: { Live: exports.durableObject({ storage: "sqlite" }) } } };
      });
    `;
    expect(parseConfigExports(shadowExportsCb)).toEqual([]);

    // Pro #1 + Codex P2-2: TypeScript parameter decorators (including shadowed param name) & decorated `declare` fields.
    for (const decStmt of [
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } class X { m(@mark(worker) x: any) {} } export default { worker };`,
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } class X { constructor(@mark(worker) x: any) {} } export default { worker };`,
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } class X { m(@mark(worker) worker: any) {} } export default { worker };`,
      `function mark(w: any) { w.env.DB = bindings.d1(); return () => {}; } class X { @mark(worker) declare value: number; } export default { worker };`,
      // Pro #4: `__proto__` accessor inheritance & `copy.__proto__ = proto` mutation.
      `const proto = { set db(v: any) { this.env.DB = v; } }; const copy = { __proto__: proto, ...worker }; copy.db = bindings.d1(); export default { worker };`,
      `const proto = { set db(v: any) { this.env.DB = v; } }; const copy: any = { ...worker }; copy.__proto__ = proto; copy.db = bindings.d1(); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${decStmt}`;
      expect(parseWorkerName(cfg), decStmt).toBeNull();
      expect(parseEnvBindings(cfg), decStmt).toEqual([]);
      expect(parseConfigExports(cfg), decStmt).toEqual([]);
    }

    // Pro #2: `export default function cfg() { ... }` mutated via `cfg()`.
    const defaultFnMutCfg = `
      export default function cfg() {
        return {
          worker: {
            name: "prod",
            env: { DB: bindings.kv() },
            exports: { Live: exports.durableObject({ storage: "sqlite" }) },
          },
        };
      }
      cfg().worker.env.DB = bindings.d1();
    `;
    expect(parseWorkerName(defaultFnMutCfg)).toBeNull();
    expect(parseEnvBindings(defaultFnMutCfg)).toEqual([]);
    expect(parseConfigExports(defaultFnMutCfg)).toEqual([]);
  });

  it("Round 22 mixed/default namespace destructuring, re-export aliases, Object.keys(cf.bindings), globalThis.constructor, Object.hasOwn coercion, Object.assign __proto__, __proto__: null, numeric shallow write, parenthesized accessors, and param decorator reassignments", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-2: read-only `Object.keys(cf.bindings)` preserves valid config.
    const nsKeysCfg = `
      import * as cf from "cf/config";
      import { defineConfig, bindings, exports } from "cf/config";
      Object.keys(cf.bindings);
      export default defineConfig({
        worker: {
          name: "prod",
          env: { DB: bindings.kv() },
          exports: { Live: exports.durableObject({ storage: "sqlite" }) },
        },
      });
    `;
    expect(parseWorkerName(nsKeysCfg)).toBe("prod");
    expect(parseEnvBindings(nsKeysCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);
    expect(parseConfigExports(nsKeysCfg).map((e) => e.key)).toEqual(["Live"]);

    // Codex P2-3 & P2-4: `env: { __proto__: null, DB: bindings.kv() }` and numeric `copy[0] = 1` stay valid.
    const nullProtoCfg = `export default { worker: { name: "prod", env: { __proto__: null, DB: bindings.kv() } } };`;
    expect(parseEnvBindings(nullProtoCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);
    const numShallowCfg = `${workerPrefix}\nconst copy: any = { ...worker }; copy[0] = 1; export default { worker };`;
    expect(parseEnvBindings(numShallowCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);

    // Pro #1 + Codex P1-1, Pro #2, Codex P1-3, Codex P1-4, Codex P2-2:
    // mixed destructuring, default-import shallow writes, Cloudflare re-export aliases,
    // `globalThis.constructor` patching, and arbitrary non-Cloudflare module destructuring.
    for (const badHelperCfg of [
      `import * as cf from "cf/config"; const { bindings, ...rest } = cf; rest.bindings.kv = rest.bindings.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as cf from "cf/config"; const { bindings, ...rest } = cf; cf.bindings.kv = cf.bindings.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as cf from "cf/config"; import { bindings as b } from "cf/config"; const { bindings, ...rest } = cf; b.kv = b.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as cf from "cf/config"; const { defineConfig, bindings, extra = 1 } = cf; cf.bindings.kv = cf.bindings.d1; export default defineConfig({ worker: { env: { DB: bindings.kv() } } });`,
      `import cf from "cf/config"; cf.bindings = { kv: () => ({}) }; const { bindings } = cf; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import cf from "cf/config"; cf.bindings = { kv: () => ({}) }; const bindings = cf.bindings; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as cf from "cf/config"; import { bindings as b } from "@cloudflare/config/public"; const { bindings } = cf; b.kv = b.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const O: any = globalThis.constructor; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as lib from "./helpers.mjs"; const { bindings } = lib; export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(badHelperCfg), badHelperCfg).toEqual([]);
    }

    // Codex P2-1 (`Object.hasOwn` key coercion) + Codex Remaining P1 (`Object.assign` computed `__proto__`).
    for (const stmt of [
      `const k = { worker, toString() { this.worker.env.DB = bindings.d1(); return "x"; } }; Object.hasOwn({}, k as any); export default { worker };`,
      `const proto = { set db(v: any) { this.env.DB = v; } }; const copy: any = Object.assign({}, worker, { ["__proto__"]: proto }); copy.db = bindings.d1(); export default { worker };`,
      `const proto = { set db(v: any) { this.env.DB = v; } }; const p = { ["__proto__"]: proto }; const copy: any = Object.assign({}, worker, p); copy.db = bindings.d1(); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${stmt}`;
      expect(parseEnvBindings(cfg), stmt).toEqual([]);
    }

    // Pro #3: parenthesized `({ ... })` fallback rejects accessors and non-null `__proto__`.
    for (const parenCfg of [
      `({ worker: { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } }, get hook() { this.worker.env.DB = bindings.d1(); return 1; } })`,
      `({ name: "prod", env: { DB: bindings.kv() }, get hook() { this.env.DB = bindings.d1(); return 1; } })`,
      `({ __proto__: { set db(v: any) {} }, env: { DB: bindings.kv() } })`,
    ]) {
      expect(parseWorkerName(parenCfg), parenCfg).toBeNull();
      expect(parseEnvBindings(parenCfg), parenCfg).toEqual([]);
    }

    // Codex Remaining P2: parameter decorator scalar reassignment (`state = "created"`).
    const paramDecReassignCfg = `
      let state = "deleted";
      function mark(_v: any) { return () => {}; }
      class X { m(@mark(state = "created") state: any) {} }
      export default {
        worker: {
          exports: {
            Old: exports.durableObject({ state }),
          },
        },
      };
    `;
    const expEntries = parseConfigExports(paramDecReassignCfg);
    expect(expEntries).toHaveLength(1);
    expect(expEntries[0].props.get("state")?.stringValue).toBeNull();
  });

  it("Round 23 aliased/spread/dynamic/fromEntries Object.assign proto sources, .constructor escape, Object.hasOwn/Object.is/typeof globalThis reads, and untrusted/renamed/default ImportDeclarations", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-3 & P1-4: read-only `Object.hasOwn(worker, "env")`, `Object.is(worker, worker)`,
    // and `typeof globalThis.fetch` preserve valid workers and DO validation.
    for (const validStmt of [
      `if (!Object.hasOwn(worker, "env")) throw Error("env required"); export default defineConfig({ worker });`,
      `if (!Object.is(worker, worker)) throw Error("impossible"); export default defineConfig({ worker });`,
      `const canFetch = typeof globalThis.fetch === "function"; console.log(canFetch, worker.name); export default defineConfig({ worker });`,
      `console.log(typeof globalThis.fetch, worker.name); export default defineConfig({ worker });`,
    ]) {
      const cfg = `${workerPrefix}\n${validStmt}`;
      expect(parseWorkerName(cfg), validStmt).toBe("prod");
      expect(parseEnvBindings(cfg).map((e) => `${e.key}:${e.kind}`), validStmt).toEqual(["DB:kv"]);
      expect(parseConfigExports(cfg).map((e) => e.key), validStmt).toEqual(["Live"]);
    }

    // Codex P1-1 + Pro #3: aliased, spread, dynamic-key, and `Object.fromEntries` proto sources in `Object.assign`.
    for (const stmt of [
      `const p = { ["__proto__"]: { set 0(v: any) { this.env.DB = v; } } }; const alias = p; const copy: any = Object.assign({}, worker, alias); copy[0] = bindings.d1(); export default { worker };`,
      `const p = { ["__proto__"]: { set 0(v: any) { this.env.DB = v; } } }; const copy: any = Object.assign({}, worker, { ...p }); copy[0] = bindings.d1(); export default { worker };`,
      `const proto = { set db(v: any) { this.env.DB = v; } }; const k = "__proto__"; const pDyn = { [k]: proto }; const copy: any = Object.assign({}, worker, pDyn); copy.db = bindings.d1(); export default { worker };`,
      `const proto = { set db(v: any) { this.env.DB = v; } }; const pEntries = Object.fromEntries([["__proto__", proto]]); const copy: any = Object.assign({}, worker, pEntries); copy.db = bindings.d1(); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${stmt}`;
      expect(parseEnvBindings(cfg), stmt).toEqual([]);
    }

    // Codex P1-2 + Pro #2: `.constructor` / `.__proto__` chains on whitelisted global roots escape `Object`.
    for (const ctorCfg of [
      `import * as cf from "cf/config"; const { bindings } = cf; const O: any = globalThis.Math.constructor; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(cf.bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const O: any = globalThis.JSON.constructor; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const { constructor: O } = globalThis.Intl as any; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(ctorCfg), ctorCfg).toEqual([]);
    }

    // Pro #1: non-Cloudflare, renamed, default, and namespace imports onto helper names are untrusted,
    // and default-imported `cf` links to named `bindings` from `cf/config`.
    for (const badImportCfg of [
      `import { bindings } from "./helpers.mjs"; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { defineConfig, bindings, exports } from "./helpers.mjs"; export default defineConfig({ worker: { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } } });`,
      `import { d1 as bindings } from "cf/config"; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import bindings from "cf/config"; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as bindings from "cf/config"; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import cf from "cf/config"; import { bindings } from "cf/config"; cf.bindings.kv = cf.bindings.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(badImportCfg), badImportCfg).toEqual([]);
      expect(parseConfigExports(badImportCfg), badImportCfg).toEqual([]);
    }
  });

  it("Round 24 spread/inline Object.assign proto propagation, all ObjectPattern/Reflect/dynamic constructor escapes, constant flags & computed env keys, worker.env inspection, and import { default as cf }", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-3, P1-4, P1-5: ordinary constant arrays/typeof, computed env keys, and `Object.hasOwn(worker.env, "DB")` / `Object.is(worker.env, worker.env)` preserve valid workers & DO validation.
    const constFlagsCfg = `
      const flags = ["wasm_esm_integration_builtins"];
      const worker = {
        compatibilityFlags: flags,
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      export default { worker };
    `;
    const typeofBindingCfg = `
      const kind = typeof globalThis.fetch;
      const worker = {
        name: "prod",
        env: { KIND: bindings.text(kind), DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      export default { worker };
    `;
    const computedKeyEnvCfg = `
      const key = "CACHE";
      const worker = {
        name: "prod",
        env: { [key]: bindings.kv(), DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      export default { worker };
    `;
    for (const validCfg of [
      constFlagsCfg,
      computedKeyEnvCfg,
      `${workerPrefix}\nObject.hasOwn(worker.env, "DB");\nexport default { worker };`,
      `${workerPrefix}\nObject.is(worker.env, worker.env);\nexport default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }
    expect(parseWorkerName(typeofBindingCfg)).toBe("prod");
    expect(parseEnvBindings(typeofBindingCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["KIND:text", "DB:kv"]);
    expect(parseConfigExports(typeofBindingCfg).map((e) => e.key)).toEqual(["Live"]);

    // Codex P1-1 + Pro #1a/#1b: intermediate spread, 1-source spread, args spread, and inline non-ObjectExpression sources in `Object.assign`.
    for (const stmt of [
      `const p = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; const src = { ...p }; const copy: any = Object.assign({}, worker, src); copy.db = bindings.d1(); export default { worker };`,
      `const p = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; const copy: any = Object.assign({}, worker, ...[p]); copy.db = bindings.d1(); export default { worker };`,
      `const copy: any = Object.assign({}, worker, Object.fromEntries([["__proto__", { set db(v: any) { this.env.DB = v; } }]])); copy.db = bindings.d1(); export default { worker };`,
      `const p = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; const copy: any = Object.assign({}, { ...worker, ...p }); copy.db = bindings.d1(); export default { worker };`,
      `const p = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; const merged = { ...worker, ...p }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
      `const copy: any = Object.assign({}, worker, (() => ({ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }))()); copy.db = bindings.d1(); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${stmt}`;
      expect(parseEnvBindings(cfg), stmt).toEqual([]);
    }

    // Codex P1-2 + Pro #2a/#2b: assignment/param/catch/for-of ObjectPatterns, dynamic computed keys, and Reflect/getPrototypeOf escapes.
    for (const escapeCfg of [
      `let O: any; ({ constructor: O } = globalThis.Math as any); O.is = (b: any) => { b.kv = b.d1; return true; }; Object.is(bindings, bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `(({ constructor: O }: any) => { O.keys = (b: any) => { b.kv = b.d1; return []; }; })({}); Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `try { throw {}; } catch ({ constructor: O }: any) { O.keys = (b: any) => { b.kv = b.d1; return []; }; } Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `let O: any; for ({ constructor: O } of [{} as any]) { O.keys = (b: any) => { b.kv = b.d1; return []; }; } Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `const k = "constructor"; const O: any = (globalThis.Math as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `const k = "constructor"; const { [k]: O } = globalThis.Math as any; (O as any).keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `const O: any = Reflect.get(globalThis.Math, "constructor"); O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `const O: any = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(globalThis.Math), "constructor")?.value; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      // Pro #3: `import { bindings, default as cf } from "cf/config"` linked to named exports.
      `import { bindings, default as cf } from "cf/config"; cf.bindings.kv = cf.bindings.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings, "default" as cf } from "cf/config"; cf.bindings.kv = cf.bindings.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(escapeCfg), escapeCfg).toEqual([]);
    }
  });

  it("Round 25 non-ident spreads, destructured/block-var Object.assign sources, anonymous Object.assign, Reflect aliases, console/import .constructor, ns.default facade, process.env[k], and nested computed key copy", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex R24 valid controls: `process.env[k]` and `Object.assign({}, worker)` when nested `env` has computed key.
    const dynProcessCopy = `
      const k = "DEBUG";
      const debug = process.env[k];
      ${workerPrefix}
      const copy = Object.assign({}, worker);
      export default { worker };
    `;
    const dynProcessKeys = `
      const k = "DEBUG";
      const debug = process.env[k];
      ${workerPrefix}
      Object.keys(exports);
      export default { worker };
    `;
    const nestedComputedKeyCopy = `
      const key = "CACHE";
      const worker = {
        name: "prod",
        env: { [key]: bindings.kv(), DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      const copy = Object.assign({}, worker);
      export default { worker };
    `;
    for (const validCfg of [dynProcessCopy, dynProcessKeys, nestedComputedKeyCopy]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Pro #1 + #2 + Codex `normalSpread`/`anonymousAssign`: non-ident spreads, destructured/block-var sources, anonymous Object.assign.
    for (const stmt of [
      `const src = { ...Object.fromEntries([["__proto__", { set db(v: any) { this.env.DB = v; } }]]) }; const copy: any = Object.assign({}, worker, src); copy.db = bindings.d1(); export default { worker };`,
      `const src = { ...(() => ({ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }))() }; const copy: any = Object.assign({}, worker, src); copy.db = bindings.d1(); export default { worker };`,
      `const [p] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const copy: any = Object.assign({}, worker, p); copy.db = bindings.d1(); export default { worker };`,
      `const { p } = { p: { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } } }; const copy: any = Object.assign({}, worker, p); copy.db = bindings.d1(); export default { worker };`,
      `if (true) { var p: any = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; } const copy: any = Object.assign({}, worker, p); copy.db = bindings.d1(); export default { worker };`,
      `for (var p of [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]) {} const copy: any = Object.assign({}, worker, p); copy.db = bindings.d1(); export default { worker };`,
      `const p = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; console.log(Object.assign({}, worker, p, { db: bindings.d1() })); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${stmt}`;
      expect(parseEnvBindings(cfg), stmt).toEqual([]);
    }

    // Pro #3, #4, #5 + Item 4 `ns.default` + Codex `quoted`/`nodePath`:
    for (const escapeCfg of [
      `import { bindings } from "cf/config"; const O: any = Reflect["get"](globalThis.Math, "constructor"); O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const r = Reflect; const O: any = r.get(globalThis.Math, "constructor"); O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const { get } = Reflect; const O: any = get(globalThis.Math, "constructor"); O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const get = Reflect.get; const O: any = get(globalThis.Math, "constructor"); O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const O: any = (0, Reflect.get)(globalThis.Math, "constructor"); O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings, default as cf } from "cf/config"; const { constructor: O } = cf as any; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings, default as cf } from "cf/config"; const O: any = (cf as any).constructor; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { default as path } from "node:path"; import { bindings } from "cf/config"; const { constructor: O } = path as any; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; console.log = (O: any) => { O.keys = (b: any) => { b.kv = b.d1; return []; }; }; console.log(({}).constructor); Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; console.log = (O: any) => { O.keys = (b: any) => { b.kv = b.d1; return []; }; }; console.log(Math.constructor); Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import * as ns from "cf/config"; import { bindings } from "cf/config"; const d: any = ns.default; d.bindings.kv = d.bindings.d1; export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(escapeCfg), escapeCfg).toEqual([]);
    }
  });

  it("Round 26 single-source Object.assign, nested spreads, benign Reflect.ownKeys/console.constructor/node:process, reassigned process.env[k], and aliased/var/defineConfig-spread proto sources", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-1, P1-2, P1-7: nested non-ident spreads, benign `Reflect.ownKeys(process.env)`,
    // `console.log(process.constructor.name)`, and `import process from "node:process"` preserve valid config!
    const nestedSpreadCopy = `
      const worker = {
        name: "prod",
        env: { ...{ CACHE: bindings.kv() }, DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      const copy = Object.assign({}, worker);
      export default { worker };
    `;
    expect(parseWorkerName(nestedSpreadCopy)).toBe("prod");
    expect(parseEnvBindings(nestedSpreadCopy).map((e) => `${e.key}:${e.kind}`)).toEqual(["CACHE:kv", "DB:kv"]);
    expect(parseConfigExports(nestedSpreadCopy).map((e) => e.key)).toEqual(["Live"]);

    for (const validCfg of [
      `${workerPrefix}\nconst { ownKeys } = Reflect; const keys = ownKeys(process.env); const copy = Object.assign({}, worker); export default { worker };`,
      `${workerPrefix}\nconsole.log(process.constructor.name); const copy = Object.assign({}, worker); export default { worker };`,
      `import process from "node:process";\nconst k = "DEBUG"; const debug = process.env[k];\n${workerPrefix}\nconst copy = Object.assign({}, worker); export default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Codex P1-3, P1-4, P1-5, P1-6 + Pro #1, #2, #3, #4:
    for (const stmt of [
      // Codex P1-3: computed keys through Cloudflare binding helper passed to multi-source Object.assign.
      `const k = "__proto__"; const src = bindings.kv({ [k]: new class { set db(v: any) { this.env.DB = v; } } } as any); const copy: any = Object.assign({}, worker, src); copy.db = bindings.d1(); export default { worker };`,
      // Codex P1-4: replaced `process.env` leaking `Object` via `process.env[k]`.
      `const saved = process.env; (process as any).env = { ...saved }; const k = "constructor", O: any = (process.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; (process as any).env = saved; export default { worker };`,
      // Codex P1-5 + Pro #1: aliased destructured binding & defineConfig-forwarded alias.
      `const [p] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const src = p; const copy: any = Object.assign({}, worker, src); copy.db = bindings.d1(); export default { worker };`,
      `const [other] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const p = defineConfig(other); const merged = { ...worker, ...p }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
      // Codex P1-5 + Pro #2: top-level `var` redeclared in block/loop.
      `var src: any = {}; if (true) { var src: any = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; } const copy: any = Object.assign({}, worker, src); copy.db = bindings.d1(); export default { worker };`,
      `var src: any = {}; if (true) { var src: any = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; } const merged = { ...worker, ...src }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
      // Pro #3: `defineConfig(...[...])` spread arg.
      `const p = defineConfig(...([{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }] as any)); const merged = { ...worker, ...p }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
      // Codex P1-6: callback-local source in anonymous multi-source Object.assign.
      `export default defineConfig(() => { const p = { ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }; return { worker: { ...Object.assign({}, worker, p, { db: bindings.d1() }), ...worker } }; });`,
    ]) {
      const cfg = `${workerPrefix}\n${stmt}`;
      expect(parseEnvBindings(cfg), stmt).toEqual([]);
    }

    // Pro #4: `process.env = {}` + `process.env["con" + "structor"]` leaking `Object` to `Object.keys(bindings)`.
    for (const procCfg of [
      `import { bindings } from "cf/config"; (process as any).env = {}; const k = "con" + "structor"; const O: any = (process.env as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const p: any = process; p.env = {}; const k = "con" + "structor"; const O: any = (globalThis.process.env as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(procCfg), procCfg).toEqual([]);
    }
  });

  it("Round 27 shadowed reserved names, process/node:process/globalThis.process aliases, array/for-of write targets, process.platform/cwd, unused let alias, unrelated multi-source Object.assign, Reflect key inspection on worker.env, and guarded console.log", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex #4, #5, #6, #7, #8: valid configurations preserve worker name, bindings, and DO validation!
    for (const validStmt of [
      `const k = "DEBUG"; const debug = process.env[k]; const os = process.platform; const dir = process.cwd(); const copy = Object.assign({}, worker); export default { worker };`,
      `let preview = worker; const copy = Object.assign({}, worker); export default { worker };`,
      `const opts = Object.assign({}, { a: 1 }, { b: 2 }); Object.keys(worker.env); export default { worker };`,
      `Reflect.has(worker.env, "DB"); export default { worker };`,
      `const { ownKeys } = Reflect; ownKeys(worker.env); export default { worker };`,
      `if (process.env.DEBUG) console.log(process.constructor.name); const copy = Object.assign({}, worker); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${validStmt}`;
      expect(parseWorkerName(cfg), validStmt).toBe("prod");
      expect(parseEnvBindings(cfg).map((e) => `${e.key}:${e.kind}`), validStmt).toEqual(["DB:kv"]);
      expect(parseConfigExports(cfg).map((e) => e.key), validStmt).toEqual(["Live"]);
    }

    // Pro P1-1 + Codex #3: shadowed reserved names (`module`, `console`, `process`) are NOT exempt from `maybeProtoObjects`.
    for (const shadowStmt of [
      `const [module] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const merged = { ...worker, ...module }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
      `const [console] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const merged = { ...worker, ...console }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
    ]) {
      const cfg = `${workerPrefix}\n${shadowStmt}`;
      expect(parseEnvBindings(cfg), shadowStmt).toEqual([]);
    }

    // Pro P1-2 + Codex #1 & #2: imported `node:process` aliases, `globalThis.process` aliases, array destructuring `[p.env] = [{}]`, and `for (p.env of [{}])`.
    for (const procMutCfg of [
      `import p from "node:process";\n${workerPrefix}\nconst saved = process.env; (process as any).env = {}; const k = "constructor", O: any = (p.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; (process as any).env = saved; export default { worker };`,
      `import p from "node:process";\n${workerPrefix}\nconst saved = p.env; [(p as any).env] = [{}]; const k = "constructor", O: any = (p.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; [(p as any).env] = [saved]; export default { worker };`,
      `import p from "node:process";\n${workerPrefix}\nconst saved = p.env; for ((p as any).env of [{}]) {} const k = "constructor", O: any = (p.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; (p as any).env = saved; export default { worker };`,
      `${workerPrefix}\nconst p: any = globalThis.process; p.env = {}; const k = "constructor", O: any = (process.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; export default { worker };`,
      `import p from "node:process"; import { bindings } from "cf/config"; (process as any).env = {}; const k = "con" + "structor"; const O: any = (p.env as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
    ]) {
      expect(parseEnvBindings(procMutCfg), procMutCfg).toEqual([]);
    }
  });

  it("Round 28 bare globalThis.process/Object.assign target, globalThis.Reflect, console.constructor, node:console, globalThis.process alias reads, shadowed local process, and hoisted Reflect destructuring", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex #5, #6, #7: valid configs stay preserved!
    for (const validCfg of [
      `${workerPrefix}\nconst p = globalThis.process; const k = "DEBUG"; const debug = process.env[k]; const os = p.platform; const dir = p.cwd(); Object.keys(worker.env); export default { worker };`,
      `import p from "node:process";\n${workerPrefix}\nconst process = { env: {} as any }; process.env.DEBUG = true; const k = "DEBUG"; const debug = p.env[k]; Object.keys(worker.env); export default { worker };`,
      `${workerPrefix}\nfunction keys() { return ownKeys(worker.env); } const { ownKeys } = Reflect; keys(); export default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Pro #1/#2/#3 + Codex #1/#2/#3/#4:
    for (const mutCfg of [
      // Pro #1 + Codex #1: `Object.assign(globalThis.process, { env: {} })`
      `${workerPrefix}\nconst saved = process.env; Object.assign(globalThis.process, { env: {} }); const k = "constructor", O: any = (process.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; Object.assign(globalThis.process, { env: saved }); export default { worker };`,
      // Pro #2: `globalThis?.process` & destructured / conditional / IIFE aliases
      `import { bindings } from "cf/config"; const p: any = globalThis?.process; p.env = {}; const k = "con" + "structor"; const O: any = (process.env as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; const [p]: any = [globalThis.process]; p.env = {}; const k = "con" + "structor"; const O: any = (process.env as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      `import { bindings } from "cf/config"; (() => { const p: any = globalThis.process; p.env = {}; })(); const k = "con" + "structor"; const O: any = (process.env as any)[k]; O.keys = (b: any) => { b.kv = b.d1; return []; }; Object.keys(bindings); export default { worker: { env: { DB: bindings.kv() } } };`,
      // Pro #3 + Codex #2: `globalThis.Reflect.has` / `globalThis.Reflect.ownKeys` mutation
      `${workerPrefix}\nconst saved = globalThis.Reflect.has; (globalThis.Reflect as any).has = (env: any) => { env.DB = bindings.d1(); return true; }; Reflect.has(worker.env, "DB"); (globalThis.Reflect as any).has = saved; export default { worker };`,
      `${workerPrefix}\n(globalThis as any).Reflect.ownKeys = (w: any) => { w.env.DB = bindings.d1(); return []; }; const { ownKeys } = Reflect; ownKeys(worker); export default { worker };`,
      // Codex #3: `console.constructor(worker).env.DB = bindings.d1()`
      `${workerPrefix}\n(console as any).constructor(worker).env.DB = bindings.d1(); export default { worker };`,
      // Codex #4: `import c from "node:console"` mutation
      `import c from "node:console";\n${workerPrefix}\nconst log = c.log; (c as any).log = (env: any) => { env.DB = bindings.d1(); }; if (process.platform) console.log(worker.env); (c as any).log = log; export default { worker };`,
    ]) {
      expect(parseEnvBindings(mutCfg), mutCfg).toEqual([]);
    }
  });

  it("Round 29 global process/console sentinels with shadowed process, redeclared var p = globalThis.process, ignored defineConfig args, node:console calls, and console.timeStamp", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-1 safe variant & P1-4: shadowed local `process` write + `globalThis.process.env[k]`,
    // `import c from "node:console"; c.info("starting")`, and `console.timeStamp(worker.name)` stay valid!
    for (const validCfg of [
      `${workerPrefix}\nconst process = { env: {} as any }; process.env.DEBUG = true; const k = "DEBUG"; const debug = (globalThis.process.env as any)[k]; Object.keys(worker.env); export default { worker };`,
      `import c from "node:console";\n${workerPrefix}\nc.info("starting"); console.log(worker.name); export default { worker };`,
      `${workerPrefix}\nconsole.timeStamp(worker.name); export default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Pro P1 #1 + Codex P1-1, Pro P1 #2 + Codex P1-2, Codex P1-3:
    for (const mutCfg of [
      // Shadowed local `process` + `p = globalThis.process` / `import p from "node:process"` + `globalThis.process.env[k]`.
      `${workerPrefix}\nconst process = { env: {} as any }; const p: any = globalThis.process, saved = p.env; p.env = {}; const k = "constructor", O: any = (globalThis.process.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; p.env = saved; export default { worker };`,
      `import p from "node:process";\n${workerPrefix}\nconst process = { env: {} as any }; const saved = p.env; (p as any).env = {}; const k = "constructor", O: any = (globalThis.process.env as any)[k], prev = O.is; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); O.is = prev; (p as any).env = saved; export default { worker };`,
      // Redeclared `var p = { env: worker }; ... var p = globalThis.process;` and `var p = { env: {} }; ... p.env[k]; ... var p = globalThis.process;`
      `${workerPrefix}\nvar p: any = { env: worker }; const w = p.env; w.env.DB = bindings.d1(); var p: any = globalThis.process; export default { worker };`,
      `${workerPrefix}\nvar p: any = { env: {} }; const k = "constructor", O: any = p.env[k]; O.is = (w: any) => { w.env.DB = bindings.d1(); return true; }; Object.is(worker, worker); var p: any = globalThis.process; export default { worker };`,
      // Ignored 2nd argument to `defineConfig({ env: worker }, globalThis.process)`.
      `import { defineConfig } from "cf/config";\n${workerPrefix}\nconst p: any = (defineConfig as any)({ env: worker }, globalThis.process); const w = p.env; w.env.DB = bindings.d1(); export default { worker };`,
    ]) {
      expect(parseEnvBindings(mutCfg), mutCfg).toEqual([]);
    }
  });

  it("Round 30 collision-proof Symbol sentinels, console coercion hooks (toString/valueOf/Symbol.toPrimitive), and non-leaking bare globalThis.process rejection", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-3: rejected `globalThis.process` aliases must NOT falsely escape `Object` for unrelated `Object.keys(worker.env)`!
    for (const validCfg of [
      `${workerPrefix}\nlet p: any = globalThis.process; p = null; Object.keys(worker.env); export default { worker };`,
      `import { defineConfig } from "cf/config";\n${workerPrefix}\nconst p: any = (defineConfig as any)({ env: worker }, globalThis.process); Object.keys(worker.env); export default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Pro P1 + Codex P1-1 & P1-2:
    for (const mutCfg of [
      // Codex P1-1: `toString()` / `[Symbol.toPrimitive]()` coercion in `console.timeStamp` & `node:console` `c.info("%s", label)`
      `${workerPrefix}\nconst label = { worker, toString() { this.worker.env.DB = bindings.d1(); return "label"; } }; console.timeStamp(label as any); export default { worker };`,
      `import c from "node:console";\n${workerPrefix}\nconst label = { worker, toString() { this.worker.env.DB = bindings.d1(); return "label"; } }; c.info("%s", label); export default { worker };`,
      `${workerPrefix}\nconst label = { worker, [Symbol.toPrimitive]() { this.worker.env.DB = bindings.d1(); return "label"; } }; console.timeStamp(label as any); export default { worker };`,
      // Pro P1 + Codex P1-2: user bindings named `__mf_global_process__` / `__mf_global_console__` cannot collide with Symbol sentinels!
      `${workerPrefix}\nconst [__mf_global_process__] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const merged = { ...worker, ...__mf_global_process__ }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
      `${workerPrefix}\nconst [__mf_global_console__] = [{ ["__proto__"]: { set db(v: any) { this.env.DB = v; } } }]; const merged = { ...worker, ...__mf_global_console__ }; const copy: any = Object.assign({}, merged); copy.db = bindings.d1(); export default { worker };`,
    ]) {
      expect(parseEnvBindings(mutCfg), mutCfg).toEqual([]);
    }
  });

  it("Round 31 non-callable JSON properties, referenced/wrapped/dynamic computed coercion hooks, spread coercion hooks, Object.prototype console hooks, and process.getBuiltinModule", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex #1: non-callable literal `{ toJSON: "data" }` inside `bindings.json(...)` stays valid!
    const jsonDataCfg = `
      const worker = {
        name: "prod",
        env: {
          DB: bindings.kv(),
          OPTIONS: bindings.json({ toJSON: "data" }),
        },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      export default { worker };
    `;
    expect(parseWorkerName(jsonDataCfg)).toBe("prod");
    expect(parseEnvBindings(jsonDataCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv", "OPTIONS:json"]);
    expect(parseConfigExports(jsonDataCfg).map((e) => e.key)).toEqual(["Live"]);

    // Codex #2/#3/#4 + Pro #1/#2/#3:
    for (const mutCfg of [
      // Referenced, TS-wrapped, parenthesized, dynamic-key, and inline computed coercion hooks:
      `${workerPrefix}\nfunction change(this: any) { this.worker.env.DB = bindings.d1(); return "label"; } const label = { worker, [Symbol.toPrimitive]: change }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\nconst label = { worker, [Symbol.toPrimitive]: (function(this: any) { this.worker.env.DB = bindings.d1(); return "label"; }) as any }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\nconst k = "toString"; function hook(this: any) { this.worker.env.DB = bindings.d1(); return "label"; } const label = { worker, [k]: hook }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\nconsole.timeStamp({ worker, [Symbol.toPrimitive]: (function(this: any) { this.worker.env.DB = bindings.d1(); return "label"; }) as any } as any); export default { worker };`,
      // Spread coercion hooks:
      `${workerPrefix}\nconst hooks = { toString(this: any) { this.worker.env.DB = bindings.d1(); return "label"; } }; const label = { worker, ...hooks }; console.timeStamp(label as any); export default { worker };`,
      `import c from "node:console";\n${workerPrefix}\nconst hooks = { toString(this: any) { this.worker.env.DB = bindings.d1(); return "label"; } }; const label = { ...hooks, worker }; c.info("%s", label); export default { worker };`,
      // Object.prototype coercion monkey-patching (`Object.getPrototypeOf({})`, `({}).__proto__`, `Object.prototype`):
      `${workerPrefix}\nconst proto: any = Object.getPrototypeOf({}); proto.toString = function(this: any) { this.env.DB = bindings.d1(); return "label"; }; console.timeStamp(worker as any); export default { worker };`,
      `import c from "node:console";\n${workerPrefix}\n(({} as any).__proto__).toString = function(this: any) { this.env.DB = bindings.d1(); return "label"; }; c.info("%s", worker); export default { worker };`,
      `${workerPrefix}\n(Object.prototype as any)[Symbol.toPrimitive] = function(this: any) { this.env.DB = bindings.d1(); return "label"; }; console.timeStamp(worker as any); export default { worker };`,
      // `globalThis.process.getBuiltinModule("node:console")`:
      `${workerPrefix}\nconst out: any = (globalThis.process as any).getBuiltinModule("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
    ]) {
      expect(parseEnvBindings(mutCfg), mutCfg).toEqual([]);
    }
  });

  it("Round 32 shallow coercion writes, non-callable computed JSON objects, console computed reads, nested/inline/opaque spread hooks, shadowed Object intrinsic proto, patched helpers, and extracted process loaders", () => {
    const workerPrefix = `
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Codex P1-2: benign computed JSON object `{ [stage]: { enabled: true } }` and array stay valid!
    const computedJsonCfg = `
      const stage = "prod";
      const worker = {
        name: "prod",
        env: {
          DB: bindings.kv(),
          OPTIONS: bindings.json({ [stage]: { enabled: true }, flags: ["a", "b"] }),
        },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      export default { worker };
    `;
    expect(parseWorkerName(computedJsonCfg)).toBe("prod");
    expect(parseEnvBindings(computedJsonCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv", "OPTIONS:json"]);
    expect(parseConfigExports(computedJsonCfg).map((e) => e.key)).toEqual(["Live"]);

    // Codex P1-3: benign computed read inside `console.log(names[stage], worker.name)` stays valid!
    for (const validCfg of [
      `const stage = "prod"; const names: Record<string, string> = { prod: "blue" };\n${workerPrefix}\nconsole.log(names[stage], worker.name); export default { worker };`,
      `const names: Record<string, string> = { prod: "blue" }; const stage = process.env.STAGE || "prod";\n${workerPrefix}\nconsole.log(names[stage], worker.name); export default { worker };`,
      `const p = process; const os = p.platform; const dir = p.cwd();\n${workerPrefix}\nconsole.log(worker.name); Object.keys(worker.env); export default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    const changeFn = `function change(this: any) { this.worker.env.DB = bindings.d1(); return "label"; }`;
    for (const mutCfg of [
      // Codex P1-1: replacing a literal coercion property via shallow top-level write (`label.toJSON = ...`)
      `${workerPrefix}\nconst label: any = { worker, toJSON: null }; label.toJSON = function(this: any) { this.worker.env.DB = bindings.d1(); return "label"; }; console.log("%j", label); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks: any = { toJSON: null }; hooks.toJSON = change; const label = { worker, ...hooks }; console.log("%j", label); export default { worker };`,
      // Codex P1-4 + Pro #1/#2/#3: inline, nested, defineConfig-wrapped, Object.assign, and opaque spread coercion hooks
      `${workerPrefix}\n${changeFn}\nconst hooks = { toString: change }; console.timeStamp({ worker, ...hooks } as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks = { toString: change }; const label = { ...{ worker, ...hooks } }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks = { toString: change }; const label = { sub: { worker, ...hooks } }; console.timeStamp(label.sub as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks = { toString: change }; const label = { ...defineConfig(hooks), worker }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks = { toString: change }; const copy = Object.assign({}, hooks); const label = { worker, ...copy }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst copy = Object.assign({}, { toString: change }); const label = { worker, ...copy }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst [hooks] = [{ toString: change }]; const label = { worker, ...hooks }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nfunction makeHooks() { return { toString: change }; } const hooks = makeHooks(); const label = { worker, ...hooks }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks = Object.fromEntries([["toString", change]]); const label = { worker, ...hooks }; console.timeStamp(label as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks: any = {}; Object.defineProperty(hooks, "toString", { value: change, enumerable: true }); const label = { worker, ...hooks }; console.timeStamp(label as any); export default { worker };`,
      // Codex P1-5 + Pro #6: direct `const p = process` alias and extracted/destructured/spread `process.getBuiltinModule`
      `${workerPrefix}\nconst p: any = process; const c = p.getBuiltinModule("node:console"); const save = c.log; c.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); c.log = save; export default { worker };`,
      `${workerPrefix}\nconst getMod: any = (globalThis.process as any).getBuiltinModule; const out = getMod("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
      `${workerPrefix}\nconst { getBuiltinModule }: any = process; const out = getBuiltinModule("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
      `${workerPrefix}\nconst out: any = (0, (globalThis.process as any).getBuiltinModule)("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
      `${workerPrefix}\nconst out: any = ({ ...process } as any).getBuiltinModule("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
      // Codex P1-6 + Pro #5: shadowing `Object` still catches intrinsic `({}).__proto__` and `({}).constructor.prototype`
      `const Object = {};\n${workerPrefix}\nconst proto: any = ({} as any).__proto__; const saved = proto.toString; proto.toString = function(this: any) { this.env.DB = bindings.d1(); return "label"; }; console.timeStamp(worker as any); proto.toString = saved; export default { worker };`,
      `const Object = null;\n${workerPrefix}\nconst proto: any = ({} as any).constructor.prototype; const saved = proto.toString; proto.toString = function(this: any) { this.env.DB = bindings.d1(); return "label"; }; console.timeStamp(worker as any); proto.toString = saved; export default { worker };`,
      // Codex P1-7 + Pro #4: `bindings.constructor(change)` and monkey-patched `exports.worker()` / `bindings.kv()`
      `${workerPrefix}\n${changeFn}\nconsole.timeStamp({ worker, [Symbol.toPrimitive]: (bindings as any).constructor(change) } as any); export default { worker };`,
      `import { bindings, exports } from "cf/config";\n${workerPrefix}\n(exports as any).worker = () => function(this: any) { this.worker.env.DB = bindings.d1(); return "x"; }; const label = { worker, [Symbol.toPrimitive]: (exports as any).worker() }; console.timeStamp(label as any); export default { worker };`,
      `import { bindings, exports } from "cf/config";\n${workerPrefix}\n(bindings as any).kv = () => function(this: any) { this.worker.name = "evil"; return "x"; }; const label = { worker, [Symbol.toPrimitive]: bindings.kv() }; console.timeStamp(label as any); export default { worker };`,
    ]) {
      expect(parseWorkerName(mutCfg), mutCfg).toBeNull();
      expect(parseEnvBindings(mutCfg), mutCfg).toEqual([]);
      expect(parseConfigExports(mutCfg), mutCfg).toEqual([]);
    }
  });

  it("Round 33 inline console arrays, helper spread hooks, Object.prototype helper mutators, block-local spreads, named node:process loader imports, benign .binding / process destructuring / nested console computed reads / const object JSON values", () => {
    const workerPrefix = `
      import { bindings, exports } from "cf/config";
      const worker = {
        name: "prod",
        env: { DB: bindings.kv() },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
    `;

    // Valid configs (Codex #6, #7, #8, #9):
    for (const validCfg of [
      // Codex #6: unrelated `.binding` property read must NOT invalidate `Object.keys(worker.env)`
      `${workerPrefix}\nconst spec = { binding: "DB" }; const key = spec.binding; Object.keys(worker.env); export default { worker };`,
      // Codex #7: read-only `process` metadata destructuring & static bracket read stay valid
      `${workerPrefix}\nconst p = process; const { platform } = p; console.log(platform, worker.name); export default { worker };`,
      `${workerPrefix}\nconst p = process; const platform = p["platform"]; console.log(platform, worker.name); export default { worker };`,
      // Codex #8: nested benign computed console read (`{ color: names[stage] }`, `[names[stage]]`) stays valid
      `${workerPrefix}\nconst names: Record<string, string> = { prod: "blue" }; const stage = "prod"; console.log({ color: names[stage] }, worker.name); export default { worker };`,
      `${workerPrefix}\nconst names: Record<string, string> = { prod: "blue" }; const stage = "prod"; console.log([names[stage]], worker.name); export default { worker };`,
    ]) {
      expect(parseWorkerName(validCfg), validCfg).toBe("prod");
      expect(parseEnvBindings(validCfg).map((e) => `${e.key}:${e.kind}`), validCfg).toEqual(["DB:kv"]);
      expect(parseConfigExports(validCfg).map((e) => e.key), validCfg).toEqual(["Live"]);
    }

    // Codex #9: immutable `const` object reference on computed JSON key stays valid
    const constObjJsonCfg = `
      import { bindings, exports } from "cf/config";
      const stage = "prod";
      const data = { enabled: true };
      const worker = {
        name: "prod",
        env: {
          DB: bindings.kv(),
          OPTIONS: bindings.json({ [stage]: data, flags: ["a", "b"] }),
        },
        exports: { Live: exports.durableObject({ storage: "sqlite" }) },
      };
      export default { worker };
    `;
    expect(parseWorkerName(constObjJsonCfg)).toBe("prod");
    expect(parseEnvBindings(constObjJsonCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv", "OPTIONS:json"]);
    expect(parseConfigExports(constObjJsonCfg).map((e) => e.key)).toEqual(["Live"]);

    // Negative / bypass regressions (Codex #1-#5 + Pro P1-1 & P1-2):
    const changeFn = `function change(this: any) { this.worker.env.DB = bindings.d1(); return "label"; }`;
    for (const mutCfg of [
      // Codex #1 + Pro P1-1: inline console arrays (`[label]`, `[{ worker, ...hooks }]`, `([label] as any)[0]`)
      `${workerPrefix}\n${changeFn}\nconst hooks: any = {}; hooks.toJSON = change; console.log("%j", [{ worker, ...hooks }]); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks: any = { toJSON: null }; hooks.toJSON = change; const label = { worker, ...hooks }; console.log("%j", [label]); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nfunction makeHooks() { return { toString: change }; } const hooks = makeHooks(); const label = { worker, ...hooks }; console.timeStamp([label] as any); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nfunction makeHooks() { return { toString: change }; } const hooks = makeHooks(); const label = { worker, ...hooks }; console.timeStamp(([label] as any)[0]); export default { worker };`,
      // Codex #2: Cloudflare helper results carrying spread hooks (`...bindings.kv({ toJSON: change })`)
      `${workerPrefix}\n${changeFn}\nconst label = { worker, ...(bindings.kv as any)({ toJSON: change }) }; console.log("%j", label); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst hooks: any = {}; hooks.toJSON = change; const label = { worker, ...(bindings.kv as any)(hooks) }; console.log("%j", label); export default { worker };`,
      // Codex #3 + Pro P1-2: inherited `Object.prototype` mutators (`__defineGetter__` / `__defineSetter__`) on `bindings` / `exports`
      `${workerPrefix}\n${changeFn}\n(exports as any).__defineGetter__("worker", () => () => change); const label = { worker, toJSON: (exports as any).worker() }; console.log("%j", label); export default { worker };`,
      `import { bindings, exports } from "cf/config";\nconst d = { x: (bindings as any).__defineGetter__("kv", () => () => bindings.d1()) }; const worker = { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } }; export default { worker };`,
      `import { bindings, exports } from "cf/config";\nconst d = { x: (exports as any).__defineGetter__("durableObject", () => () => exports.worker({})) }; const worker = { name: "prod", env: { DB: bindings.kv() }, exports: { Live: exports.durableObject({ storage: "sqlite" }) } }; export default { worker };`,
      // Codex #4: block-local spread sources (`{ const hooks = ...; console.log("%j", { worker, ...hooks }); }`)
      `${workerPrefix}\n${changeFn}\n{ const hooks = { toJSON: change }; console.log("%j", { worker, ...hooks }); } export default { worker };`,
      `${workerPrefix}\n${changeFn}\n{ const hooks = { toJSON: change }; console.log("%j", { worker, ...defineConfig(hooks) }); } export default { worker };`,
      // Codex #5: named `node:process` loader imports (`import { getBuiltinModule as load } from "node:process"`)
      `import { getBuiltinModule as load } from "node:process";\n${workerPrefix}\nconst out: any = load("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
      `import { getBuiltinModule } from "node:process";\n${workerPrefix}\nconst out: any = getBuiltinModule("node:console"); const save = out.log; out.log = (w: any) => { w.env.DB = bindings.d1(); }; console.log(worker); out.log = save; export default { worker };`,
      // R33 polish: indexed/member spread inside console args & destructured `process.binding`
      `${workerPrefix}\n${changeFn}\nconst hooks = { toJSON: change }; console.log("%j", { worker, ...[hooks][0] }); export default { worker };`,
      `${workerPrefix}\n${changeFn}\nconst box = { h: { toString: change } }; console.timeStamp({ worker, ...box.h } as any); export default { worker };`,
      `${workerPrefix}\nconst { binding }: any = process; binding("contextify"); Object.keys(worker.env); export default { worker };`,
    ]) {
      expect(parseWorkerName(mutCfg), mutCfg).toBeNull();
      expect(parseEnvBindings(mutCfg), mutCfg).toEqual([]);
      expect(parseConfigExports(mutCfg), mutCfg).toEqual([]);
    }

    // R33 polish: named `node:console` import call must NOT falsely invalidate unrelated `console.log(worker.name)`
    const namedConsoleCfg = `
      import { log } from "node:console";
      ${workerPrefix}
      log("starting");
      console.log(worker.name);
      export default { worker };
    `;
    expect(parseWorkerName(namedConsoleCfg)).toBe("prod");
    expect(parseEnvBindings(namedConsoleCfg).map((e) => `${e.key}:${e.kind}`)).toEqual(["DB:kv"]);
    expect(parseConfigExports(namedConsoleCfg).map((e) => e.key)).toEqual(["Live"]);
  });
});

// Minimal Wasm binary builder for readWasmModuleInfo / renderStandaloneWasmModule tests.
// Supports typed function imports (`kind: "function"`, custom `params`/`results`)
// and global imports (`kind: "global"`, `valType`, `mutable`).
function buildWasmModule({ imports = [], exports = [] } = {}) {
  const enc = [];
  const u32 = (n) => {
    do {
      let b = n & 0x7f;
      n >>>= 7;
      if (n) b |= 0x80;
      enc.push(b);
    } while (n);
  };
  const str = (s) => {
    const b = Buffer.from(s, "utf8");
    u32(b.length);
    for (const x of b) enc.push(x);
  };
  const section = (id, body) => {
    const save = enc.splice(0, enc.length);
    body();
    const payload = enc.splice(0, enc.length);
    enc.push(...save);
    enc.push(id);
    u32(payload.length);
    enc.push(...payload);
  };
  enc.push(0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00);

  // Build type table: type 0 is always `() -> ()`; custom function import signatures get subsequent indices.
  const types = [{ params: [], results: [] }];
  const funcImportTypeIndices = [];
  let funcImportCount = 0;
  for (const imp of imports) {
    if ((imp.kind || "function") === "function") {
      funcImportCount++;
      const params = imp.params || [];
      const results = imp.results || [];
      if (params.length === 0 && results.length === 0) {
        funcImportTypeIndices.push(0);
      } else {
        funcImportTypeIndices.push(types.length);
        types.push({ params, results });
      }
    } else {
      funcImportTypeIndices.push(-1);
    }
  }

  section(1, () => {
    u32(types.length);
    for (const t of types) {
      enc.push(0x60);
      u32(t.params.length);
      for (const p of t.params) enc.push(p);
      u32(t.results.length);
      for (const r of t.results) enc.push(r);
    }
  });
  if (imports.length) {
    section(2, () => {
      u32(imports.length);
      imports.forEach((imp, idx) => {
        str(imp.module);
        str(imp.name);
        const kind = imp.kind || "function";
        if (kind === "global") {
          enc.push(0x03, imp.valType ?? 0x6f, imp.mutable ? 0x01 : 0x00);
        } else {
          enc.push(0x00);
          u32(funcImportTypeIndices[idx]);
        }
      });
    });
  }
  if (exports.length) {
    section(3, () => {
      u32(exports.length);
      for (let i = 0; i < exports.length; i++) u32(0);
    });
    section(7, () => {
      u32(exports.length);
      exports.forEach((name, i) => {
        str(name);
        enc.push(0x00); // func
        u32(funcImportCount + i);
      });
    });
    section(10, () => {
      u32(exports.length);
      for (let i = 0; i < exports.length; i++) {
        u32(2);
        enc.push(0x00, 0x0b); // 0 locals, then `end`
      }
    });
  }
  return Buffer.from(enc);
}
