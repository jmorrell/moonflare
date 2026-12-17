import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { moonflare, moonflareJs, moonflareWasm } from "../vite-plugin/index.mjs";
import { parseMbti, discoverPackage } from "../vite-plugin/mbti.mjs";
import { generateMoonflareTypes } from "../vite-plugin/codegen.mjs";
import {
  parseConfigExports,
  parseEnvBindings,
  qualifyType,
  renderDurableObjectMoonbitCode,
  validateCloudflareConfigExports,
} from "../vite-plugin/durable-objects.mjs";
import { detectUsedBindings } from "../vite-plugin/optimize.mjs";
import {
  compileMoonbitPackage,
  createZeroBoilerplateWrapper,
  withMoonPath,
} from "../vite-plugin/shared.mjs";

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
