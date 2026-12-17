import { describe, it, expect, beforeAll } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const WEBSITE_DIR = path.join(REPO_ROOT, "website");
const DIST_DIR = path.join(WEBSITE_DIR, "dist");

const PAGES = [
  "index.html",
  "getting-started.html",
  "dual-target.html",
  "bindings.html",
  "vite.html",
  "benchmarks.html",
];

function readJson(rel) {
  return JSON.parse(fs.readFileSync(path.join(REPO_ROOT, rel), "utf8"));
}

function num(value, maxDecimals = 1) {
  const factor = 10 ** maxDecimals;
  return String(Math.round(Number(value) * factor) / factor);
}

describe("MoonFlare documentation website", () => {
  let buildResult;
  const htmlByPage = {};

  beforeAll(() => {
    buildResult = spawnSync(process.execPath, [path.join(WEBSITE_DIR, "build.mjs")], {
      cwd: REPO_ROOT,
      encoding: "utf8",
    });
    for (const page of PAGES) {
      const file = path.join(DIST_DIR, page);
      if (fs.existsSync(file)) htmlByPage[page] = fs.readFileSync(file, "utf8");
    }
  });

  it("builds cleanly with node website/build.mjs", () => {
    expect(buildResult.status, buildResult.stderr).toBe(0);
    expect(buildResult.stdout).toContain("Built MoonFlare docs site");
  });

  it("emits all six pages, .nojekyll, and CSS/JS assets", () => {
    for (const page of PAGES) {
      const file = path.join(DIST_DIR, page);
      expect(fs.existsSync(file), `${page} should exist`).toBe(true);
      expect(fs.statSync(file).size, `${page} should be non-empty`).toBeGreaterThan(2000);
    }
    expect(fs.existsSync(path.join(DIST_DIR, ".nojekyll"))).toBe(true);

    const css = path.join(DIST_DIR, "assets", "styles.css");
    const js = path.join(DIST_DIR, "assets", "app.js");
    expect(fs.existsSync(css)).toBe(true);
    expect(fs.existsSync(js)).toBe(true);
    expect(fs.statSync(css).size).toBeGreaterThan(1000);
    expect(fs.statSync(js).size).toBeGreaterThan(1000);

    for (const page of PAGES) {
      const html = htmlByPage[page];
      expect(html).toContain('href="./assets/styles.css"');
      expect(html).toContain('src="./assets/app.js"');
      expect(html).toContain('id="sidebar"');
      expect(html).toContain('data-theme-toggle');
      expect(html).toContain('class="menu-toggle"');
    }
  });

  it("uses relative asset and page links with zero broken internal .html links", () => {
    for (const page of PAGES) {
      const html = htmlByPage[page];
      const hrefMatches = [...html.matchAll(/(?:href|src)="([^"]+)"/g)].map((m) => m[1]);
      for (const rawHref of hrefMatches) {
        if (/^(https?:|mailto:|tel:|data:|#)/i.test(rawHref)) continue;
        expect(rawHref.startsWith("/"), `${page}: "${rawHref}" must be relative`).toBe(false);
        const clean = rawHref.split("#")[0].split("?")[0];
        if (!clean) continue;
        const target = path.resolve(DIST_DIR, clean);
        expect(fs.existsSync(target), `${page}: broken local link ${rawHref}`).toBe(true);
      }

      for (const match of html.matchAll(/<a\b[^>]*\bhref="([^"]+\.html(?:#[^"]*)?)"/g)) {
        const href = match[1];
        const clean = href.split("#")[0];
        expect(clean.startsWith("./"), `${page}: link ${href} should be relative ./`).toBe(true);
        expect(fs.existsSync(path.resolve(DIST_DIR, clean)), `${page}: broken html link ${href}`).toBe(true);
      }
    }
  });

  it("renders the required hero copy, CTAs, and showcase tabs on index.html", () => {
    const html = htmlByPage["index.html"];
    expect(html).toContain(
      "Cloudflare Workers in MoonBit. Compile to JS, WasmGC, or Wasm from one codebase.",
    );
    expect(html).toContain(">Get Started");
    expect(html).toContain('href="./getting-started.html"');
    expect(html).toContain(">Benchmarks<");
    expect(html).toContain('href="./benchmarks.html"');
    expect(html).toContain('href="https://github.com/jmorrell/moonflare"');
    expect(html).toContain("worker.mbt");
    expect(html).toContain("Typed AppEnv + SSE");
    expect(html).toContain("chat_room.mbt");
    expect(html).toContain("WS Hibernation DO");
    expect(html).toContain("notes.mbt");
    expect(html).toContain("SQLite DO + typed RPC");
    expect(html).toContain("vite.config.ts");
    expect(html).toContain("@bindings.DurableObject");
    expect(html).toContain("done : Int32");
    expect(html).not.toContain("done : Bool");
    expect(html).toContain("cf build");
    expect(html).toContain("Smallest Wasm target");
    expect(html).toContain("data-tabs-root");
    expect(html).toContain("data-copy");
    expect(html).toContain("CPU Sieve 100k speedup vs TS");
    expect(html).toContain("1 ms");
    expect(html).toContain("Full Cloudflare bindings matrix");
    expect(html).not.toContain("8 <small>surfaces</small>");
    expect(html).toContain("arch-svg");
  });

  it("renders benchmark numbers read from results.json into index.html and benchmarks.html", () => {
    const results = readJson("benchmarks/results.json");
    const live = readJson("benchmarks/results-live.json");
    const reference = readJson("benchmarks/sharpflare-reference.json");
    const indexHtml = htmlByPage["index.html"];
    const benchHtml = htmlByPage["benchmarks.html"];

    for (const key of [
      "typescript",
      "moonbit-js",
      "moonbit-wasm-gc",
      "moonbit-wasm",
      ...(results.runtimes.rust ? ["rust"] : []),
      ...(results.runtimes["sharpflare-netwasm"] ? ["sharpflare-netwasm"] : []),
      ...(results.runtimes["sharpflare-wasi"] ? ["sharpflare-wasi"] : []),
    ]) {
      const totalGzip = num(results.runtimes[key].bundle.totalGzipKb, 2);
      expect(benchHtml, `benchmarks.html missing ${key} gzip ${totalGzip}`).toContain(totalGzip);
      expect(indexHtml, `index.html missing ${key} gzip ${totalGzip}`).toContain(totalGzip);
    }
    if (results.runtimes["sharpflare-netwasm"] && results.runtimes["sharpflare-wasi"]) {
      expect(benchHtml).not.toContain(">EXT<");
    }

    const tsCompute = Number(results.runtimes.typescript.workloads.compute100k.rps);
    const gcCompute = Number(results.runtimes["moonbit-wasm-gc"].workloads.compute100k.rps);
    expect(benchHtml).toContain(num(tsCompute, 1));
    expect(benchHtml).toContain(num(gcCompute, 1));
    expect(indexHtml).toContain(num(gcCompute, 1));
    expect(indexHtml).toContain(num(tsCompute, 1));
    expect(indexHtml).toContain(`${(gcCompute / tsCompute).toFixed(2)}×`);

    const liveGcPlaintext = live.runtimes["moonbit-wasm-gc"].workloads.plaintext.rps;
    const liveGcJson = live.runtimes["moonbit-wasm-gc"].workloads.json.rps;
    const liveGcCompute = live.runtimes["moonbit-wasm-gc"].workloads.compute100k.rps;
    const bestLivePlaintext = Math.max(
      ...Object.values(live.runtimes).map((rt) => rt.workloads.plaintext.rps),
    );
    expect(benchHtml).toContain(num(liveGcPlaintext, 1));
    expect(benchHtml).toContain(num(liveGcJson, 1));
    expect(benchHtml).toContain(num(liveGcCompute, 1));
    expect(indexHtml).toContain(num(bestLivePlaintext, 1));
    expect(indexHtml).toContain(num(liveGcCompute, 1));

    for (const url of Object.values(live.urls)) {
      expect(benchHtml).toContain(url);
      expect(benchHtml).toContain("jeremymorrell.workers.dev");
    }
    expect(benchHtml).toContain("1 ms MoonBit Worker startup time");
    expect(benchHtml).not.toContain("2 ms Worker startup time");
    expect(benchHtml).toContain("--mode live --urls");
  });

  it("renders valid, non-empty SVG charts on index.html and benchmarks.html", () => {
    const indexSvgs = [...htmlByPage["index.html"].matchAll(/<svg\b[\s\S]*?<\/svg>/g)].map((m) => m[0]);
    expect(indexSvgs.length).toBeGreaterThanOrEqual(2);
    const arch = indexSvgs.find((svg) => svg.includes("arch-svg"));
    expect(arch).toBeTruthy();
    expect(arch).toContain("viewBox=");
    expect(arch).toContain("<rect");

    const benchHtml = htmlByPage["benchmarks.html"];
    const chartSvgs = [...benchHtml.matchAll(/<svg\b[^>]*class="bar-chart"[^>]*>[\s\S]*?<\/svg>/g)].map(
      (m) => m[0],
    );
    // bundle size + compute100k + 8 local workloads + 8 live workloads
    expect(chartSvgs.length).toBeGreaterThanOrEqual(18);
    for (const svg of chartSvgs) {
      expect(svg).toContain("viewBox=");
      expect(svg).toContain("chart-bar");
      expect(svg).toContain("<rect");
      expect(svg).not.toContain("NaN");
      expect(svg).not.toContain("undefined");
      expect(svg).toMatch(/width="[0-9.]+"/);
    }

    for (const page of PAGES) {
      expect(htmlByPage[page]).not.toContain("NaN");
      expect(htmlByPage[page]).not.toContain("[object Object]");
    }
  });

  it("renders the bindings reference from docs/bindings.md with a clean TOC", () => {
    const html = htmlByPage["bindings.html"];
    expect(html).toContain('class="side-nav"');
    expect(html).toContain('class="toc"');
    expect(html).toContain('href="#workers-kv"');
    expect(html).toContain('href="#durable-objects"');
    expect(html).toContain('id="workers-kv"');
    expect(html).toContain('id="typed-appenv-and-rpc-codegen"');
    expect(html).toContain('href="#typed-appenv-and-rpc-codegen"');
    expect(html).toContain("KvNamespace::list");
    expect(html).toContain("D1PreparedStatement::bind");
    expect(html).toContain("on_durable_object_alarm");
    expect(html).toContain("on_queue");
    expect(html).toContain("on_scheduled");
    expect(html).toContain("data-copy");
    expect(html).toContain("<table>");
    expect(html).not.toContain("/blob/main/examples/");
    expect(html).toContain("/tree/main/examples/");
  });

  it("renders checksum verification and workload tabs on benchmarks.html", () => {
    const results = readJson("benchmarks/results.json");
    const html = htmlByPage["benchmarks.html"];
    for (const workload of Object.keys(results.verification.workloads)) {
      expect(html).toContain(`data-tab="wl-${workload}"`);
      expect(html).toContain(`data-tab-panel="wl-${workload}"`);
      expect(html).toContain(results.verification.workloads[workload].checksum);
    }
    for (const workload of ["plaintext", "json", "compute100k", "kv", "markdown"]) {
      expect(html).toContain(`data-tab-panel="live-${workload}"`);
    }
    expect(html).toContain(
      `All ${Object.keys(results.verification.workloads).length} local workloads verified`,
    );
  });
});
