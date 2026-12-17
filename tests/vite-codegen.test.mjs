import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { moonflare, moonflareJs, moonflareWasm } from "../vite-plugin/index.mjs";
import { parseMbti, discoverPackage, parseMoonPkgImports, appEnvOwnerAlias } from "../vite-plugin/mbti.mjs";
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
  compileMoonbitPackage,
  createZeroBoilerplateWrapper,
  withMoonPath,
  maskMoonbitLiteralsAndComments,
  maskInactiveTargetItems,
  stripJsComments,
  findWorkerScopedBlock,
} from "../vite-plugin/shared.mjs";
import { readWasmModuleInfo, renderStandaloneWasmModule } from "../vite-plugin/wasm.mjs";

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
    expect(handlers.fetchUsesAppEnv).toBe(false);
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
    // The getter double-checks the cache INSIDE block_concurrency_while so
    // concurrent requests never run init() twice.
    const occurrences = source.split("mf_do_Notes_instances.get(ctx.do_id)").length - 1;
    expect(occurrences).toBeGreaterThanOrEqual(2);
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
    const { dir } = createProbePackage();
    let wrapper = null;
    try {
      generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: ROOT,
        moduleName: MODULE_NAME,
      });

      const { handlers, durableObjects, serviceEntrypoints, importedAliases } =
        discoverPackage({ moduleRoot: ROOT, moduleName: MODULE_NAME, pkgDir: dir });
      expect(durableObjects.map((d) => d.name)).toEqual(["Notes"]);

      wrapper = createZeroBoilerplateWrapper({
        moduleRoot: ROOT,
        moduleName: MODULE_NAME,
        pkgDir: dir,
        target: "js",
        handlers,
        durableObjects,
        serviceEntrypoints,
        importedAliases,
      });

      for (const target of ["js", "wasm-gc", "wasm"]) {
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
      }
    } finally {
      if (wrapper) wrapper.cleanup();
      fs.rmSync(dir, { recursive: true, force: true });
    }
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

  it("detects fetch and sockets groups from compiled Wasm/WasmGC artifacts", () => {
    const { dir } = createSocketProbe();
    try {
      for (const target of ["wasm-gc", "wasm"]) {
        const result = compileMoonbitPackage({
          pkgDir: dir,
          target,
          release: false,
          wasmOpt: false,
        });
        const groups = detectUsedBindings(result.artifact, {
          durableObjects: [],
        });
        expect(groups).toContain("fetch");
        expect(groups).toContain("sockets");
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
      '  const host = "example.com";',
      "  const url = `https://${host}/path`;",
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
        "pub fn fetch() -> Int32 { 42 }",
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
      // js-string builtins are allowed → render must not throw.
      const out = renderStandaloneWasmModule(result.artifact);
      expect(out).toContain("new WebAssembly.Instance(wasmModule)");
      expect(out).not.toContain("createWorker");
      expect(out).toContain("export default __exports;");
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("readWasmModuleInfo accepts js-string builtins and rejects mf imports", () => {
    const bytes = buildWasmModule({
      imports: [
        { module: "wasm:js-string", name: "foo" },
        { module: "wasm:js/string-constants", name: "bar" },
      ],
      exports: ["add"],
    });
    const tmp = path.join(os.tmpdir(), `moonflare-wasm-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmp, bytes);
    try {
      const info = readWasmModuleInfo(tmp);
      const mods = info.imports.map((i) => i.module);
      expect(mods).toContain("wasm:js-string");
      expect(mods).toContain("wasm:js/string-constants");
      expect(() => renderStandaloneWasmModule(tmp)).not.toThrow();
    } finally {
      fs.rmSync(tmp, { force: true });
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

  it("guards reserved/invalid JS export names", () => {
    const bytes = buildWasmModule({
      imports: [],
      exports: ["add", "default", "eval", "__exports", "1bad"],
    });
    const tmp = path.join(os.tmpdir(), `moonflare-wasm-resv-${process.pid}-${Math.random().toString(36).slice(2, 8)}.wasm`);
    fs.writeFileSync(tmp, bytes);
    try {
      const out = renderStandaloneWasmModule(tmp);
      expect(out).toContain("export const add = __exports.add;");
      expect(out).not.toContain("export const default");
      expect(out).not.toContain("export const eval");
      expect(out).not.toContain("export const __exports");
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

  it("detects cache.open without falsely triggering outbound fetch", () => {
    const { dir } = createCacheProbe();
    try {
      for (const target of ["wasm-gc", "wasm"]) {
        const result = compileMoonbitPackage({
          pkgDir: dir,
          target,
          release: false,
          wasmOpt: false,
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
    const { dir } = createRichProbePackage();
    let wrapper = null;
    try {
      generateMoonflareTypes({
        pkgDir: dir,
        moduleRoot: ROOT,
        moduleName: MODULE_NAME,
      });

      const { handlers, durableObjects, serviceEntrypoints, importedAliases } =
        discoverPackage({ moduleRoot: ROOT, moduleName: MODULE_NAME, pkgDir: dir });
      expect(durableObjects.map((d) => d.name)).toEqual(["Notes"]);
      expect(serviceEntrypoints.map((s) => s.name)).toEqual(["Greeter"]);
      expect(handlers.fetchUsesAppEnv).toBe(true);
      expect(handlers.scheduledUsesAppEnv).toBe(true);

      wrapper = createZeroBoilerplateWrapper({
        moduleRoot: ROOT,
        moduleName: MODULE_NAME,
        pkgDir: dir,
        target: "js",
        handlers,
        durableObjects,
        serviceEntrypoints,
        importedAliases,
      });

      for (const target of ["js", "wasm-gc", "wasm"]) {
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
      }
    } finally {
      if (wrapper) wrapper.cleanup();
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

// Minimal Wasm binary builder for readWasmModuleInfo / renderStandaloneWasmModule tests.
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
  section(1, () => {
    u32(1);
    enc.push(0x60, 0x00, 0x00); // () -> ()
  });
  if (imports.length) {
    section(2, () => {
      u32(imports.length);
      for (const { module, name } of imports) {
        str(module);
        str(name);
        enc.push(0x00, 0x00); // kind=func, type 0
      }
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
        u32(imports.length + i);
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
