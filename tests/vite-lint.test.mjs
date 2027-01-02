import { describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  collectDeclaredBindings,
  collectWorkerSourceFiles,
  lintMoonbitSource,
  normalizeLintMode,
  runBuildLints,
} from "../vite-plugin/lint.mjs";
import { loadCloudflareWorkerConfig } from "../vite-plugin/config-loader.mjs";
import { discoverPackage } from "../vite-plugin/mbti.mjs";
import { moonflare } from "../vite-plugin/index.mjs";
import {
  findCloudflareConfig,
  findDirUp,
  readModuleName,
} from "../vite-plugin/shared.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const EXAMPLES_DIR = path.join(ROOT, "examples");

function lint(source, opts = {}) {
  return lintMoonbitSource({
    source,
    file: opts.file ?? "src/worker.mbt",
    declaredBindings: opts.declaredBindings ?? null,
  });
}

function makeTempDir(prefix = "mf-lint-") {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

describe("vite-plugin/lint.mjs", () => {
  describe("normalizeLintMode & plugin option validation", () => {
    it("accepts default, warn, error, off, and undefined", () => {
      expect(normalizeLintMode(undefined)).toBe("default");
      expect(normalizeLintMode(null)).toBe("default");
      expect(normalizeLintMode("default")).toBe("default");
      expect(normalizeLintMode("warn")).toBe("warn");
      expect(normalizeLintMode("error")).toBe("error");
      expect(normalizeLintMode("off")).toBe("off");
    });

    it("rejects invalid lint modes in moonflare()", () => {
      expect(() => moonflare({ lint: "strict" })).toThrow(/Invalid lint option/);
    });
  });

  describe("rule: sql-quote-interpolation", () => {
    it("flags interpolation inside single quotes in inline and multiline SQL <+ templates", () => {
      const src = [
        "pub fn search(term : String, val : String) -> @cf.SqlQuery {",
        "  let q = @cf.SqlQuery::new()",
        '  q <+ "SELECT * FROM articles WHERE title LIKE \'%\\{term}%\'"',
        "  q <+",
        "    $|SELECT id FROM users",
        "    $|WHERE email = '\\{val}'",
        "  q",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags).toHaveLength(2);
      expect(diags[0]).toMatchObject({
        rule: "sql-quote-interpolation",
        severity: "error",
        file: "src/worker.mbt",
        line: 3,
      });
      expect(diags[0].message).toContain("src/worker.mbt:3");
      expect(diags[0].message).toContain("Fix:");
      expect(diags[0].message).toContain('let pattern = "%\\{term}%"');
      expect(diags[1]).toMatchObject({
        rule: "sql-quote-interpolation",
        severity: "error",
        line: 6,
      });
    });

    it("flags SQL fragment appended to a SqlQuery::new() variable even without SQL keywords", () => {
      const src = [
        "pub fn add_filter(term : String) -> @cf.SqlQuery {",
        "  let q = @cf.SqlQuery::new()",
        '  q <+ "\'%\\{term}%\'"',
        "  q",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags).toHaveLength(1);
      expect(diags[0]).toMatchObject({
        rule: "sql-quote-interpolation",
        line: 3,
      });
    });

    it("respects escaped '' quotes inside SQL strings", () => {
      const src = [
        "pub fn f(x : String, y : String) -> @cf.SqlQuery {",
        "  let q = @cf.SqlQuery::new()",
        '  q <+ "SELECT \'it\'\'s ok\', name FROM users WHERE id = \\{x}"',
        '  q <+ "SELECT \'it\'\'s \\{y}\' FROM users"',
        "  q",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags).toHaveLength(1);
      expect(diags[0]).toMatchObject({
        rule: "sql-quote-interpolation",
        line: 4,
      });
    });

    it("ignores apostrophes inside SQL -- line comments and /* */ block comments", () => {
      const src = [
        "pub fn f(term : String) -> @cf.SqlQuery {",
        "  let q = @cf.SqlQuery::new()",
        '  let pattern = "%\\{term}%"',
        "  q <+",
        "    $|-- don't break parameterization",
        "    $|/* it's also fine in block comments */",
        "    $|SELECT id FROM articles WHERE title LIKE \\{pattern}",
        "  q",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });

    it("does not false-positive on HTML templates containing SQL words or apostrophes", () => {
      const src = [
        "pub fn render(x : String) -> @http.Html {",
        "  let doc = @http.Html::new()",
        '  doc <+ "<p class=\\"foo\\" title=\'it\'s \\{x}\'>select and update</p>"',
        "  let el = unknown_builder()",
        '  el <+ "<div title=\'it\'s \\{x}\'>select and delete or set values</div>"',
        "  doc",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });
  });

  describe("rule: no-unwrap-panic", () => {
    it("flags .unwrap() and panic() calls with explanation", () => {
      const src = [
        "pub fn boom(opt : String?) -> String {",
        "  let a = opt.unwrap()",
        '  if a == "" { panic("empty") }',
        "  panic()",
        "  a",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-unwrap-panic", "warn", 2],
        ["no-unwrap-panic", "warn", 3],
        ["no-unwrap-panic", "warn", 4],
      ]);
      expect(diags[0].message).toContain("@router.on_error");
      expect(diags[0].message).toContain("500");
      expect(diags[0].message).toContain("Fix:");
    });

    it("ignores .unwrap_or, .unwrap_or_else, comments, string literals, and unrelated names", () => {
      const src = [
        "// opt.unwrap() and panic() in comment",
        "pub fn safe(opt : String?) -> String {",
        '  let msg = "do not call .unwrap() or panic()"',
        '  let a = opt.unwrap_or("fallback")',
        '  let b = opt.unwrap_or_else(fn() { "lazy" })',
        "  let c = my_panic()",
        "  let d = helper.panic()",
        '  "\\{msg}\\{a}\\{b}\\{c}\\{d}"',
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });
  });

  describe("rule: unknown-binding", () => {
    const declared = new Set(["MY_KV", "MY_DO", "MY_SVC", "ASSETS", "GREETING"]);

    it("flags every supported undeclared string-literal binding and var lookup", () => {
      const src = [
        "pub fn f(env : @workers.Env) -> Unit {",
        '  let _ = @cf.KVNamespace::from_env(env, "NO_KV")',
        "  let _ = @cf.D1Database::from_env(",
        "    env,",
        '    "NO_D1",',
        "  )",
        '  let _ = @workers.durable_object(env, "NO_DO")',
        '  let _ = @workers.service(env, "NO_SVC")',
        '  let _ = @workers.assets(env, binding="NO_ASSETS")',
        '  let _ = env.var_required("NO_VAR")',
        '  let _ = env.var_opt("NO_OPT")',
        '  let _ = env.var_json("NO_JSON")',
        "}",
      ].join("\n");

      const diags = lint(src, { declaredBindings: declared });
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["unknown-binding", "error", 2],
        ["unknown-binding", "error", 3],
        ["unknown-binding", "error", 7],
        ["unknown-binding", "error", 8],
        ["unknown-binding", "error", 9],
        ["unknown-binding", "error", 10],
        ["unknown-binding", "error", 11],
        ["unknown-binding", "error", 12],
      ]);
      expect(diags[0].message).toContain('"NO_KV"');
      expect(diags[0].message).toContain("cloudflare.config.ts");
      expect(diags[0].message).toContain("AppEnv");
      expect(diags[0].message).toContain("Fix:");
    });

    it("allows declared bindings, non-literal lookups, and skips when no config is loaded", () => {
      const src = [
        "pub fn f(env : @workers.Env, name : String) -> Unit {",
        '  let _ = @cf.KVNamespace::from_env(env, "MY_KV")',
        "  let _ = @cf.KVNamespace::from_env(env, name)",
        '  let _ = @cf.KVNamespace::from_env(env, "PREFIX_\\{name}")',
        '  let _ = @workers.durable_object(env, "MY_DO")',
        '  let _ = @workers.service(env, "MY_SVC")',
        '  let _ = @workers.assets(env, binding="ASSETS")',
        '  let _ = env.var_required("GREETING")',
        '  let _ = env.var_opt("GREETING")',
        '  let _ = env.var_json("GREETING")',
        "}",
      ].join("\n");

      expect(lint(src, { declaredBindings: declared })).toEqual([]);
      expect(
        lint(src.replace('"MY_KV"', '"UNKNOWN"'), { declaredBindings: null }),
      ).toEqual([]);
    });

    it("collects bindings from normalized workerConfig, empty env array, and raw config.env", () => {
      expect(collectDeclaredBindings(null)).toBeNull();
      expect(
        collectDeclaredBindings({
          worker: { name: "x", env: [{ key: "KV", kind: "kv" }], exports: [] },
        }),
      ).toEqual(new Set(["KV"]));
      expect(
        collectDeclaredBindings({
          worker: { name: "empty", env: [], exports: [] },
        }),
      ).toEqual(new Set());
      expect(collectDeclaredBindings({ env: { FOO: {}, BAR: {} } })).toEqual(
        new Set(["FOO", "BAR"]),
      );
    });
  });

  describe("rule: router-in-fetch", () => {
    it("flags @router.Router::new() and @router.new() inside pub [async] fn fetch", () => {
      const src1 = [
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
        "  let app : @router.Router[AppEnv] = @router.Router::new()",
        "  app.handle(req, env, ctx)",
        "}",
      ].join("\n");
      const diags1 = lint(src1);
      expect(diags1).toHaveLength(1);
      expect(diags1[0]).toMatchObject({
        rule: "router-in-fetch",
        severity: "warn",
        line: 2,
      });
      expect(diags1[0].message).toContain("re-parses every route pattern");
      expect(diags1[0].message).toContain("Fix:");

      const src2 = [
        "pub fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
        "  let app = @router.new()",
        "  app.handle(req, env, ctx)",
        "}",
      ].join("\n");
      const diags2 = lint(src2);
      expect(diags2).toHaveLength(1);
      expect(diags2[0]).toMatchObject({
        rule: "router-in-fetch",
        severity: "warn",
        line: 2,
      });
    });

    it("does not flag hoisted module-scope routers or helper builders", () => {
      const src = [
        "pub fn build_app() -> @router.Router[AppEnv] {",
        "  @router.Router::new()",
        "}",
        "let app : @router.Router[AppEnv] = @router.Router::new()",
        "pub async fn fetch(req : @http.Request, env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
        "  // @router.Router::new()",
        "  app.handle(req, env, ctx)",
        "}",
      ].join("\n");
      expect(lint(src)).toEqual([]);
    });
  });

  describe("rule: unsafe-html-href", () => {
    it("flags unsanitized href and src interpolations in <+ HTML templates", () => {
      const src = [
        "pub fn page(url : String, img : String) -> @http.Html {",
        "  let doc = @http.Html::new()",
        "  doc <+",
        '    $|<a href="\\{url}">Link</a>',
        "    $|<img src='\\{img}' />",
        '  doc <+ "<a href=\\"\\{url}\\">Inline</a>"',
        '  doc <+ "<a href=\\"\\{@http.Html::safe_url(url) + img}\\">Bypass</a>"',
        "  doc",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["unsafe-html-href", "warn", 4],
        ["unsafe-html-href", "warn", 5],
        ["unsafe-html-href", "warn", 6],
        ["unsafe-html-href", "warn", 7],
      ]);
      expect(diags[0].message).toContain("javascript:");
      expect(diags[0].message).toContain("@http.Html::safe_url");
      expect(diags[0].message).toContain("Fix:");
    });

    it("allows direct safe_url(...), local vars initialized from safe_url(...), and fixed-scheme prefixes", () => {
      const src = [
        "pub fn page(url : String, slug : String, img : String) -> @http.Html {",
        "  let safe_href = @http.Html::safe_url(url)",
        "  let safe_img = safe_url(",
        "    img,",
        "  )",
        "  let doc = @http.Html::new()",
        "  doc <+",
        '    $|<a href="\\{@http.Html::safe_url(url)}">Direct</a>',
        '    $|<a href="\\{safe_href}">Local</a>',
        '    $|<img src="\\{safe_img}" />',
        '    $|<a href="https://example.com/posts/\\{slug}">Fixed scheme</a>',
        "  doc",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });

    it("does not leak safe_url local vars across separate functions", () => {
      const src = [
        "pub fn a(url : String) -> Unit {",
        "  let link = @http.Html::safe_url(url)",
        "  let _ = link",
        "}",
        "pub fn b(link : String) -> @http.Html {",
        "  let doc = @http.Html::new()",
        '  doc <+ "<a href=\\"\\{link}\\">Oops</a>"',
        "  doc",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags).toHaveLength(1);
      expect(diags[0]).toMatchObject({ rule: "unsafe-html-href", line: 7 });
    });
  });

  describe("inline suppression comments", () => {
    it("supports same-line, preceding-line, bare wildcard, reason suffix, and multiline <+", () => {
      const src = [
        "pub fn f(opt : String?, term : String, env : @workers.Env, url : String) -> Unit {",
        "  let _ = opt.unwrap() // moonflare-lint-ignore no-unwrap-panic",
        "  let _ = opt.unwrap() // NOT suppressed by previous trailing comment",
        "  // moonflare-lint-ignore no-unwrap-panic -- verified non-empty",
        "  let _ = opt.unwrap()",
        "  // moonflare-lint-ignore",
        '  let _ = @cf.KVNamespace::from_env(env, "MISSING")',
        "  // moonflare-lint-ignore no-unwrap-panic",
        '  let _ = @cf.KVNamespace::from_env(env, "STILL_FLAGGED")',
        "  let q = @cf.SqlQuery::new()",
        "  // moonflare-lint-ignore sql-quote-interpolation",
        "  q <+",
        "    $|SELECT * FROM t WHERE k LIKE '%\\{term}%'",
        "  let doc = @http.Html::new()",
        "  // moonflare-lint-ignore unsafe-html-href",
        "  doc <+",
        '    $|<a href="\\{url}">Link</a>',
        "}",
      ].join("\n");

      const diags = lint(src, { declaredBindings: new Set() });
      expect(diags.map((d) => [d.rule, d.line])).toEqual([
        ["no-unwrap-panic", 3],
        ["unknown-binding", 9],
      ]);
    });
  });

  describe("collectWorkerSourceFiles & lint modes", () => {
    it("skips *_test.mbt, *_wbtest.mbt, and *.generated.mbt", () => {
      const dir = makeTempDir();
      try {
        const srcDir = path.join(dir, "src");
        fs.mkdirSync(srcDir);
        fs.writeFileSync(path.join(srcDir, "worker.mbt"), "pub fn fetch() { () }");
        fs.writeFileSync(path.join(srcDir, "worker_test.mbt"), "test { panic() }");
        fs.writeFileSync(path.join(srcDir, "worker_wbtest.mbt"), "test { panic() }");
        fs.writeFileSync(
          path.join(srcDir, "moonflare.generated.mbt"),
          'pub fn x(e : Env) { e.var_required("NO") }',
        );

        const files = collectWorkerSourceFiles({ pkgDir: srcDir, moduleRoot: dir });
        expect(files).toEqual([path.join(srcDir, "worker.mbt")]);
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    });

    it("enforces default, warn, error, and off modes accurately", () => {
      const dir = makeTempDir();
      try {
        const srcDir = path.join(dir, "src");
        fs.mkdirSync(srcDir);
        fs.writeFileSync(
          path.join(srcDir, "worker.mbt"),
          [
            "pub fn f(opt : String?, env : @workers.Env) -> String {",
            '  let _ = @cf.KVNamespace::from_env(env, "MISSING")',
            "  opt.unwrap()",
            "}",
          ].join("\n"),
        );
        const workerConfig = { worker: { name: "t", env: [], exports: [] } };

        // off: skips everything
        expect(
          runBuildLints({ pkgDir: srcDir, moduleRoot: dir, workerConfig, mode: "off" }),
        ).toEqual({ diagnostics: [], errors: [], warnings: [] });

        // warn: warns for both bug and advisory rules, never throws
        const warnSpy = vi.fn();
        const warnRes = runBuildLints({
          pkgDir: srcDir,
          moduleRoot: dir,
          workerConfig,
          mode: "warn",
          warn: warnSpy,
        });
        expect(warnRes.errors).toHaveLength(0);
        expect(warnRes.warnings).toHaveLength(2);
        expect(warnSpy).toHaveBeenCalledTimes(2);
        for (const [msg] of warnSpy.mock.calls) {
          expect(msg).toContain("Fix:");
          expect(msg).toContain(
            "Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md",
          );
        }

        // default: throws on unknown-binding, warns on no-unwrap-panic
        const defaultWarnSpy = vi.fn();
        expect(() =>
          runBuildLints({
            pkgDir: srcDir,
            moduleRoot: dir,
            workerConfig,
            mode: "default",
            warn: defaultWarnSpy,
          }),
        ).toThrow(/unknown-binding/);
        expect(defaultWarnSpy).toHaveBeenCalledTimes(1);

        // error: fails on BOTH rules
        let errMsg = "";
        try {
          runBuildLints({
            pkgDir: srcDir,
            moduleRoot: dir,
            workerConfig,
            mode: "error",
          });
        } catch (err) {
          errMsg = err.message;
        }
        expect(errMsg).toContain("2 error(s)");
        expect(errMsg).toContain("unknown-binding");
        expect(errMsg).toContain("no-unwrap-panic");
        expect(errMsg).toContain("Fix:");
        expect(errMsg).toContain(
          "Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md",
        );
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    });
  });

  describe("integration: all 11 examples pass lint: 'default' with zero warnings/errors", () => {
    it("reports 0 diagnostics across every example in examples/", async () => {
      const exampleNames = fs
        .readdirSync(EXAMPLES_DIR)
        .filter((n) => fs.statSync(path.join(EXAMPLES_DIR, n)).isDirectory())
        .sort();
      expect(exampleNames.length).toBe(11);

      for (const name of exampleNames) {
        const exDir = path.join(EXAMPLES_DIR, name);
        const cfgPath = findCloudflareConfig(exDir);
        expect(cfgPath, `${name} should have cloudflare.config.ts`).toBeTruthy();
        const workerConfig = await loadCloudflareWorkerConfig(cfgPath);
        const entry = workerConfig.config?.worker?.entrypoint;
        const pkgDir = path.dirname(path.resolve(exDir, entry));
        const moduleRoot = findDirUp(pkgDir, ["moon.mod", "moon.mod.json"]);
        const moduleName = readModuleName(moduleRoot);
        const discovery = discoverPackage({
          moduleRoot,
          moduleName,
          pkgDir,
          target: "js",
        });

        const warnSpy = vi.fn();
        const res = runBuildLints({
          pkgDir,
          moduleRoot,
          watchFiles: discovery.watchFiles,
          workerConfig,
          mode: "default",
          warn: warnSpy,
        });
        expect(res.diagnostics, `${name} diagnostics`).toEqual([]);
        expect(warnSpy, `${name} warnings`).not.toHaveBeenCalled();
      }
    });
  });
});
