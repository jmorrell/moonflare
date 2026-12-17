import { describe, expect, it } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { moonflare, moonflareJs, moonflareWasm } from "../vite-plugin/index.mjs";
import { parseMbti, discoverPackage } from "../vite-plugin/mbti.mjs";
import { generateMoonflareTypes } from "../vite-plugin/codegen.mjs";
import { renderDurableObjectMoonbitCode } from "../vite-plugin/durable-objects.mjs";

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
