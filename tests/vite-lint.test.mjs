import { describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  KNOWN_RULES,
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
    durableObjectNames: opts.durableObjectNames ?? null,
    workflowNames: opts.workflowNames ?? null,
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

  describe("rule: no-alarm-in-init", () => {
    it("flags .set_alarm() and .delete_alarm() inside a discovered Durable Object's ::init()", () => {
      const src = [
        "pub struct Ticker {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Ticker",
        "pub async fn Ticker::init(ctx : @workers.DurableObjectContext, _env : AppEnv) -> Ticker {",
        "  ctx.storage.set_alarm(1_000L)",
        "  if true {",
        "    ctx.storage.delete_alarm()",
        "  }",
        "  { ctx }",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-alarm-in-init", "error", 6],
        ["no-alarm-in-init", "error", 8],
      ]);
      expect(diags[0].message).toContain("cold wake");
      expect(diags[0].message).toContain("Fix:");
      expect(diags[0].message).toContain("no-alarm-in-init");
    });

    it("detects ::init() when DurableObject class name is supplied externally (cross-file)", () => {
      const src = [
        "pub async fn CrossFileDo::init(ctx : @workers.DurableObjectContext, _env : AppEnv) -> CrossFileDo {",
        "  ctx.storage.set_alarm(1_000L)",
        "  { ctx }",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
      const diags = lint(src, { durableObjectNames: ["CrossFileDo"] });
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-alarm-in-init", "error", 2],
      ]);
    });

    it("does not flag alarms in DO RPC/fetch/alarm handlers or non-DO ::init()", () => {
      const src = [
        "pub struct Ticker {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub impl @workers.DurableObject for Ticker with fn alarm(self) {",
        "  self.ctx.storage.delete_alarm()",
        "}",
        "pub async fn Ticker::schedule(self : Ticker, at : Int64) -> Unit {",
        "  self.ctx.storage.set_alarm(at)",
        "}",
        "pub struct PlainHelper {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub async fn PlainHelper::init(ctx : @workers.DurableObjectContext) -> PlainHelper {",
        "  ctx.storage.set_alarm(1_000L)",
        "  { ctx }",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });

    it("supports inline suppression with // moonflare-lint-ignore no-alarm-in-init", () => {
      const src = [
        "pub impl @workers.DurableObject for Ticker",
        "pub async fn Ticker::init(ctx : @workers.DurableObjectContext, _env : AppEnv) -> Ticker {",
        "  // moonflare-lint-ignore no-alarm-in-init -- guarded by schema version",
        "  ctx.storage.set_alarm(1_000L)",
        "  ctx.storage.delete_alarm() // moonflare-lint-ignore no-alarm-in-init",
        "  { ctx }",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });
  });

  describe("rule: no-wait-until-in-do", () => {
    it("flags .wait_until() inside DO inherent methods and trait impls (with or without fn)", () => {
      const src = [
        "pub struct Counter {",
        "  ctx : @workers.DurableObjectContext",
        "}",
        "pub fn Counter::bump(self : Counter) -> Unit {",
        "  self.ctx.wait_until(async fn() noraise { () })",
        "}",
        "pub impl @workers.DurableObject for Counter with fn fetch(self, _req) {",
        "  self.ctx.wait_until(async fn() noraise { () })",
        '  @http.Response::text("ok")',
        "}",
        "pub impl @workers.DurableObject for Counter with alarm(self) {",
        "  @workers.wait_until(async fn() noraise { () })",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-wait-until-in-do", "warn", 5],
        ["no-wait-until-in-do", "warn", 8],
        ["no-wait-until-in-do", "warn", 12],
      ]);
      expect(diags[0].message).toContain("eviction");
      expect(diags[0].message).toContain("set_alarm");
      expect(diags[0].message).toContain("Fix:");
    });

    it("does not flag .wait_until() in top-level handlers or WorkerEntrypoint", () => {
      const src = [
        "pub async fn fetch(_req : @http.Request, _env : AppEnv, ctx : @workers.ExecutionContext) -> @http.Response {",
        "  ctx.wait_until(async fn() noraise { () })",
        '  @http.Response::text("ok")',
        "}",
        "pub fn queue(_batch : @workers.MessageBatch, _env : AppEnv, ctx : @workers.ExecutionContext) -> Unit {",
        "  ctx.wait_until(async fn() noraise { () })",
        "}",
        "pub fn scheduled(_ev : @workers.ScheduledEvent, _env : AppEnv, ctx : @workers.ExecutionContext) -> Unit {",
        "  ctx.wait_until(async fn() noraise { () })",
        "}",
        "pub fn email(_msg : @workers.EmailMessage, _env : AppEnv, ctx : @workers.ExecutionContext) -> Unit {",
        "  ctx.wait_until(async fn() noraise { () })",
        "}",
        "pub fn tail(_events : Array[@workers.TailEvent], _env : AppEnv, ctx : @workers.ExecutionContext) -> Unit {",
        "  ctx.wait_until(async fn() noraise { () })",
        "}",
        "pub struct MySvc {",
        "  ctx : @workers.ExecutionContext",
        "}",
        "pub impl @workers.WorkerEntrypoint for MySvc",
        "pub fn MySvc::ping(self : MySvc) -> Unit {",
        "  self.ctx.wait_until(async fn() noraise { () })",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });

    it("supports inline suppression with // moonflare-lint-ignore no-wait-until-in-do", () => {
      const src = [
        "pub impl @workers.DurableObject for Counter",
        "pub fn Counter::bump(self : Counter) -> Unit {",
        "  // moonflare-lint-ignore no-wait-until-in-do -- best-effort telemetry",
        "  self.ctx.wait_until(async fn() noraise { () })",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });
  });

  describe("rule: no-delete-all-in-tx", () => {
    it("flags .delete_all() inside .transaction_sync(...) including nested calls once", () => {
      const src = [
        "pub async fn reset(self : MyDo) -> Unit {",
        "  self.ctx.storage.transaction_sync(() => {",
        "    if true {",
        "      self.ctx.storage.delete_all()",
        "    }",
        "    self.ctx.storage.transaction_sync(() => {",
        "      self.ctx.storage.delete_all()",
        "    })",
        "  })",
        "  let _ = self.ctx.storage.transaction_sync(fn() { self.ctx.storage.delete_all() })",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-delete-all-in-tx", "error", 4],
        ["no-delete-all-in-tx", "error", 7],
        ["no-delete-all-in-tx", "error", 10],
      ]);
      expect(diags[0].message).toContain("transaction_sync");
      expect(diags[0].message).toContain("Fix:");
    });

    it("allows .delete_all() outside .transaction_sync(...) and ignores strings/comments", () => {
      const src = [
        "pub async fn reset(self : MyDo) -> Unit {",
        "  self.ctx.storage.transaction_sync(() => {",
        "    // self.ctx.storage.delete_all()",
        '    let _ = "self.ctx.storage.delete_all()"',
        "    self.ctx.storage.kv.delete(\"temp\")",
        "  })",
        "  self.ctx.storage.delete_all()",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });

    it("supports inline suppression with // moonflare-lint-ignore no-delete-all-in-tx", () => {
      const src = [
        "pub async fn reset(self : MyDo) -> Unit {",
        "  self.ctx.storage.transaction_sync(() => {",
        "    // moonflare-lint-ignore no-delete-all-in-tx",
        "    self.ctx.storage.delete_all()",
        "  })",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });
  });

  describe("rule: no-side-effects-outside-workflow-step", () => {
    it("flags side-effecting calls outside step.do_step*(...) / step.do*(...) in Workflow run()", () => {
      const src = [
        "pub impl @workers.WorkflowEntrypoint for OrderWf",
        "pub async fn OrderWf::run(",
        "  self : OrderWf,",
        "  _event : @workers.WorkflowEvent,",
        "  step : @workers.WorkflowStep,",
        ") -> Json raise Error {",
        '  println("starting")',
        '  let _ = @http.fetch("https://example.com")',
        '  let _ = @cf.fetch("https://example.com")',
        '  self.env.kv().put("k", "v")',
        '  self.env.kv().delete("k")',
        '  self.env.q().send("msg")',
        '  self.env.q().send_value("msg")',
        '  self.env.q().send_batch(["a"])',
        '  self.env.q().send_batch_values(["a"])',
        '  step.do_step("ok", fn(_ctx) { { "ok": true } })',
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-side-effects-outside-workflow-step", "warn", 7],
        ["no-side-effects-outside-workflow-step", "warn", 8],
        ["no-side-effects-outside-workflow-step", "warn", 9],
        ["no-side-effects-outside-workflow-step", "warn", 10],
        ["no-side-effects-outside-workflow-step", "warn", 11],
        ["no-side-effects-outside-workflow-step", "warn", 12],
        ["no-side-effects-outside-workflow-step", "warn", 13],
        ["no-side-effects-outside-workflow-step", "warn", 14],
        ["no-side-effects-outside-workflow-step", "warn", 15],
      ]);
      expect(diags[0].message).toContain("replay");
      expect(diags[0].message).toContain("Fix:");
    });

    it("works with trait impl `with fn run(...)` and custom WorkflowStep parameter name", () => {
      const src = [
        "pub impl @workers.WorkflowEntrypoint for JobWf with fn run(self, _ev, s) {",
        '  println("outside")',
        '  s.do("inside", async fn() {',
        '    println("ok inside step.do")',
        '    let _ = @http.fetch("https://example.com")',
        "  })",
        '  s.do_value("inside-val", async fn() {',
        '    self.env.kv().put("k", "v")',
        "  })",
        '  s.do_json("inside-json", async fn() {',
        '    self.env.q().send("m")',
        "  })",
        "}",
      ].join("\n");

      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-side-effects-outside-workflow-step", "warn", 2],
      ]);
    });

    it("does not flag calls inside step.do_step / do_step_as / do_step_js / do_step_structured or outside Workflows", () => {
      const src = [
        "pub impl @workers.WorkflowEntrypoint for SafeWf",
        "pub async fn SafeWf::run(",
        "  self : SafeWf,",
        "  _event : @workers.WorkflowEvent,",
        "  step : @workers.WorkflowStep,",
        ") -> Json raise Error {",
        '  let _ = step.do_step("s1", async fn(_ctx) {',
        '    println("ok")',
        '    let _ = @http.fetch("https://example.com")',
        '    self.env.kv().put("a", "b")',
        "    Json::null()",
        "  })",
        '  let _ = step.do_step_as("s2", async fn(_ctx) {',
        '    self.env.q().send("ok")',
        "    1",
        "  })",
        '  let _ = step.do_step_js("s3", async fn(_ctx) {',
        '    self.env.kv().delete("a")',
        "    @cf.js_null()",
        "  })",
        '  let _ = step.do_step_structured("s4", async fn(_ctx) {',
        '    let _ = @cf.fetch("https://example.com")',
        "    @cf.StructuredValue::Null",
        "  })",
        "  Json::null()",
        "}",
        "pub struct RegularStruct {}",
        "pub async fn RegularStruct::run() -> Unit {",
        '  println("not a workflow")',
        '  let _ = @http.fetch("https://example.com")',
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });

    it("supports inline suppression with // moonflare-lint-ignore no-side-effects-outside-workflow-step", () => {
      const src = [
        "pub impl @workers.WorkflowEntrypoint for OrderWf",
        "pub async fn OrderWf::run(self : OrderWf, _e : @workers.WorkflowEvent, _step : @workers.WorkflowStep) -> Json raise Error {",
        "  // moonflare-lint-ignore no-side-effects-outside-workflow-step -- idempotent debug log",
        '  println("starting")',
        "  Json::null()",
        "}",
      ].join("\n");

      expect(lint(src)).toEqual([]);
    });
  });

  describe("cross-file class discovery in runBuildLints", () => {
    it("discovers DO classes in one file and flags violations in another file in the same package", () => {
      const dir = makeTempDir();
      try {
        const srcDir = path.join(dir, "src");
        fs.mkdirSync(srcDir);
        fs.writeFileSync(
          path.join(srcDir, "types.mbt"),
          [
            "pub struct SplitDo { ctx : @workers.DurableObjectContext }",
            "pub impl @workers.DurableObject for SplitDo",
          ].join("\n"),
        );
        fs.writeFileSync(
          path.join(srcDir, "handlers.mbt"),
          [
            "pub async fn SplitDo::init(ctx : @workers.DurableObjectContext, _env : AppEnv) -> SplitDo {",
            "  ctx.storage.set_alarm(1_000L)",
            "  { ctx }",
            "}",
            "pub fn SplitDo::work(self : SplitDo) -> Unit {",
            "  self.ctx.wait_until(async fn() noraise { () })",
            "}",
          ].join("\n"),
        );

        const warnSpy = vi.fn();
        expect(() =>
          runBuildLints({
            pkgDir: srcDir,
            moduleRoot: dir,
            mode: "default",
            warn: warnSpy,
          }),
        ).toThrow(/no-alarm-in-init/);
        expect(warnSpy).toHaveBeenCalledTimes(1);
        expect(warnSpy.mock.calls[0][0]).toContain("no-wait-until-in-do");
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    });
  });

  describe("skill drift check", () => {
    it("documents every lint rule from vite-plugin/lint.mjs in skills/moonflare/SKILL.md", () => {
      const skill = fs.readFileSync(
        path.join(ROOT, "skills/moonflare/SKILL.md"),
        "utf8",
      );
      expect(KNOWN_RULES.size).toBe(17);
      for (const rule of KNOWN_RULES) {
        expect(skill, `SKILL.md missing lint rule ${rule}`).toContain(
          `\`${rule}\``,
        );
      }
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
        .filter(
          (n) =>
            !n.startsWith(".") &&
            n !== "_build" &&
            n !== "target" &&
            n !== "node_modules" &&
            !n.startsWith("moonflare_") &&
            fs.statSync(path.join(EXAMPLES_DIR, n)).isDirectory(),
        )
        .sort();
      expect(exampleNames.length, JSON.stringify(exampleNames)).toBe(11);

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

  describe("P2 upgraded existing rules", () => {
    it("sql-quote-interpolation warns on raw interpolation inside query_sql/prepare/exec", () => {
      const src = [
        "pub fn run(db : @cf.D1Database, sql : @cf.AnalyticsSQLBinding, id : String) -> Unit {",
        '  let _ = db.prepare("SELECT * FROM users WHERE id = \\{id}")',
        '  let _ = db.exec("DELETE FROM users WHERE id = \\{id}")',
        '  let _ = sql.query_sql("SELECT count() FROM events WHERE kind = \'\\{id}\'")',
        '  let _ = db.prepare("SELECT * FROM users WHERE id = ?")',
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["sql-quote-interpolation", "warn", 2],
        ["sql-quote-interpolation", "warn", 3],
        ["sql-quote-interpolation", "warn", 4],
      ]);
    });

    it("unknown-binding catches bare @workers.assets(env) and env.js_binding(\"NAME\")", () => {
      const src = [
        "pub fn f(env : @workers.Env) -> Unit {",
        "  let _ = @workers.assets(env)",
        '  let _ = env.js_binding("NO_BINDING")',
        '  let _ = env.js_binding("DECLARED")',
        "}",
      ].join("\n");
      const diags = lint(src, { declaredBindings: new Set(["DECLARED"]) });
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["unknown-binding", "error", 2],
        ["unknown-binding", "error", 3],
      ]);
      expect(
        lint(src, { declaredBindings: new Set(["ASSETS", "DECLARED"]) }).map((d) => [
          d.rule,
          d.line,
        ]),
      ).toEqual([["unknown-binding", 3]]);
      expect(
        lint(src, { declaredBindings: new Set(["ASSETS", "NO_BINDING", "DECLARED"]) }),
      ).toEqual([]);
    });

    it("unsafe-html-href checks form action attribute as well as href/src", () => {
      const src = [
        "pub fn form(target : String) -> @http.Html {",
        "  let doc = @http.Html::new()",
        '  doc <+ "<form action=\\"\\{target}\\"></form>"',
        '  doc <+ "<form action=\\"\\{@http.Html::safe_url(target)}\\"></form>"',
        "  doc",
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["unsafe-html-href", "warn", 3],
      ]);
    });

    it("no-wait-until-in-do catches wait_until_promise, spawn_background, and DurableObjectContext helpers", () => {
      const src = [
        "pub struct JobDo { ctx : @workers.DurableObjectContext }",
        "pub impl @workers.DurableObject for JobDo",
        "pub fn JobDo::kick(self : JobDo) -> Unit {",
        "  self.ctx.wait_until_promise(async fn() noraise { () })",
        "  spawn_background(async fn() noraise { () })",
        "}",
        "fn helper(ctx : @workers.DurableObjectContext) -> Unit {",
        "  ctx.wait_until(async fn() noraise { () })",
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-wait-until-in-do", "warn", 4],
        ["no-wait-until-in-do", "warn", 5],
        ["no-wait-until-in-do", "warn", 8],
      ]);
    });

    it("no-side-effects-outside-workflow-step catches D1, R2, send_email, Ai::run_*, now_ms, random_uuid", () => {
      const src = [
        "pub impl @workers.WorkflowEntrypoint for SideWf",
        "pub async fn SideWf::run(self : SideWf, _e : @workers.WorkflowEvent, step : @workers.WorkflowStep) -> Json raise Error {",
        "  let _ = self.env.db().run_query(q)",
        "  let _ = self.env.db().batch([])",
        '  let _ = self.env.db().exec("SELECT 1")',
        '  let _ = self.env.r2().put_text("k", "v")',
        '  let _ = self.env.r2().put_bytes("k", b"v")',
        '  let _ = self.env.r2().put_json("k", Json::null())',
        '  let _ = self.env.r2().put_value("k", 1)',
        '  let _ = self.env.r2().put_stream("k", s)',
        '  let _ = self.env.r2().delete_key("k")',
        '  let _ = self.env.r2().delete_keys(["k"])',
        "  let _ = self.env.mailer().send_email(msg)",
        '  let _ = @cf.Ai::run_text(ai, "m", "hi")',
        "  let _ = @workers.now_ms()",
        "  let _ = @cf.crypto().random_uuid()",
        '  step.do_step("safe", async fn(_ctx) {',
        "    let _ = @workers.now_ms()",
        "    let _ = @cf.crypto().random_uuid()",
        "    Json::null()",
        "  })",
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.line])).toEqual([
        ["no-side-effects-outside-workflow-step", 3],
        ["no-side-effects-outside-workflow-step", 4],
        ["no-side-effects-outside-workflow-step", 5],
        ["no-side-effects-outside-workflow-step", 6],
        ["no-side-effects-outside-workflow-step", 7],
        ["no-side-effects-outside-workflow-step", 8],
        ["no-side-effects-outside-workflow-step", 9],
        ["no-side-effects-outside-workflow-step", 10],
        ["no-side-effects-outside-workflow-step", 11],
        ["no-side-effects-outside-workflow-step", 12],
        ["no-side-effects-outside-workflow-step", 13],
        ["no-side-effects-outside-workflow-step", 14],
        ["no-side-effects-outside-workflow-step", 15],
        ["no-side-effects-outside-workflow-step", 16],
      ]);
    });
  });

  describe("P2 new static lint rules", () => {
    it("no-ws-accept-in-do flags ws.accept() in DO methods and helpers", () => {
      const src = [
        "pub struct Chat { ctx : @workers.DurableObjectContext }",
        "pub impl @workers.DurableObject for Chat with fn fetch(self, _req) {",
        "  let (client, server) = @http.WebSocketPair::new()",
        "  server.accept()",
        "  // moonflare-lint-ignore no-ws-accept-in-do",
        "  server.accept()",
        "  self.ctx.accept_websocket(server)",
        "  @http.websocket_upgrade_response(client)",
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-ws-accept-in-do", "error", 4],
      ]);
    });

    it("no-set-ws-auto-response-in-fetch flags fetch() calls and allows init()", () => {
      const src = [
        "pub struct Chat { ctx : @workers.DurableObjectContext }",
        "pub impl @workers.DurableObject for Chat",
        "pub fn Chat::init(ctx : @workers.DurableObjectContext, _env : AppEnv) -> Chat {",
        '  ctx.set_websocket_auto_response("ping", "pong")',
        "  { ctx }",
        "}",
        "pub impl @workers.DurableObject for Chat with fn fetch(self, _req) {",
        '  self.ctx.set_websocket_auto_response("ping", "pong")',
        '  @http.Response::text("ok")',
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["no-set-ws-auto-response-in-fetch", "warn", 8],
      ]);
    });

    it("do-ws-close-missing-reply warns when web_socket_close omits close/acknowledge_close", () => {
      const bad = [
        "pub impl @workers.DurableObject for Chat with fn web_socket_close(_self, _ws, _c, _r, _w) {",
        "  ()",
        "}",
      ].join("\n");
      expect(lint(bad).map((d) => [d.rule, d.severity])).toEqual([
        ["do-ws-close-missing-reply", "warn"],
      ]);
      const good = [
        "pub impl @workers.DurableObject for Chat with fn web_socket_close(_self, ws, code, reason, _w) {",
        "  ws.acknowledge_close(code~, reason~)",
        "}",
      ].join("\n");
      expect(lint(good)).toEqual([]);
    });

    it("do-block-concurrency-in-hot-path warns in fetch/ws/RPC or external I/O, allows schema init()", () => {
      const src = [
        "pub struct Room { ctx : @workers.DurableObjectContext }",
        "pub impl @workers.DurableObject for Room",
        "pub fn Room::init(ctx : @workers.DurableObjectContext, _env : AppEnv) -> Room {",
        "  ctx.block_concurrency_while(async fn() { let _ = ctx.storage.sql.exec(\"CREATE TABLE t(x)\") })",
        '  ctx.block_concurrency_while(async fn() { let _ = @http.fetch("https://example.com") })',
        "  { ctx }",
        "}",
        "pub impl @workers.DurableObject for Room with fn fetch(self, _req) {",
        "  self.ctx.block_concurrency_while(async fn() { () })",
        '  @http.Response::text("ok")',
        "}",
        "pub fn Room::rpc(self : Room) -> Unit {",
        "  self.ctx.block_concurrency_while(async fn() { () })",
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["do-block-concurrency-in-hot-path", "warn", 5],
        ["do-block-concurrency-in-hot-path", "warn", 9],
        ["do-block-concurrency-in-hot-path", "warn", 13],
      ]);
    });

    it("do-global-singleton flags global/default/singleton/main names", () => {
      const src = [
        "pub fn get(env : AppEnv, user_id : String) -> Unit {",
        '  let _ = env.rooms().get_by_name("global")',
        '  let _ = env.rooms().get_by_name("default")',
        '  let _ = env.rooms().get_by_name("singleton")',
        '  let _ = env.rooms().get_by_name("main")',
        "  let _ = env.rooms().get_by_name(user_id)",
        '  let _ = env.rooms().get_by_name("room-42")',
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["do-global-singleton", "warn", 2],
        ["do-global-singleton", "warn", 3],
        ["do-global-singleton", "warn", 4],
        ["do-global-singleton", "warn", 5],
      ]);
    });

    it("do-alarm-ack-before-work flags delete_alarm() before work and allows early return guard", () => {
      const src = [
        "pub struct Ticker { ctx : @workers.DurableObjectContext }",
        "pub impl @workers.DurableObject for Ticker with fn alarm(self) {",
        "  if empty {",
        "    self.ctx.storage.delete_alarm()",
        "    return",
        "  }",
        "  self.ctx.storage.delete_alarm()",
        '  let _ = @http.fetch("https://example.com")',
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["do-alarm-ack-before-work", "warn", 7],
      ]);
    });

    it("router-mount-param-prefix flags : and * in Router::mount prefix literal", () => {
      const src = [
        "pub fn setup(app : @router.Router[AppEnv], sub : @router.Router[AppEnv]) -> Unit {",
        '  app.mount("/tenants/:id", sub)',
        '  app.mount("/files/*", sub)',
        '  app.mount("/api/v1", sub)',
        "}",
      ].join("\n");
      const diags = lint(src);
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["router-mount-param-prefix", "error", 2],
        ["router-mount-param-prefix", "error", 3],
      ]);
    });

    it("missing-config-trigger warns when exported queue/scheduled/email lacks worker.triggers entry", () => {
      const src = [
        "pub async fn queue(_b : @workers.MessageBatch, _e : AppEnv, _c : @workers.ExecutionContext) -> Unit { () }",
        "pub async fn scheduled(_ev : @workers.ScheduledEvent, _e : AppEnv, _c : @workers.ExecutionContext) -> Unit { () }",
        "pub async fn email(_m : @workers.EmailMessage, _e : AppEnv, _c : @workers.ExecutionContext) -> Unit { () }",
      ].join("\n");
      const diags = lintMoonbitSource({
        source: src,
        file: "src/worker.mbt",
        declaredTriggers: new Set(["scheduled"]),
      });
      expect(diags.map((d) => [d.rule, d.severity, d.line])).toEqual([
        ["missing-config-trigger", "warn", 1],
        ["missing-config-trigger", "warn", 3],
      ]);
      expect(
        lintMoonbitSource({
          source: src,
          file: "src/worker.mbt",
          declaredTriggers: null,
        }),
      ).toEqual([]);
    });
  });
});
