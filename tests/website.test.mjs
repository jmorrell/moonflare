import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { beforeAll, describe, expect, it } from "vitest";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const WEBSITE_DIR = path.join(ROOT, "website");
const DIST = path.join(WEBSITE_DIR, "dist");
const DOCS_DIR = path.join(WEBSITE_DIR, "src/content/docs");

const EXPECTED_ROUTES = [
  "index.html",
  "cookbook/index.html",
  "start/quickstart/index.html",
  "start/why-moonbit/index.html",
  "start/from-typescript/index.html",
  "start/workers-for-moonbit/index.html",
  "start/vite/index.html",
  "workers/http-and-routing/index.html",
  "workers/entrypoints-and-rpc/index.html",
  "workers/durable-objects/index.html",
  "workers/workflows/index.html",
  "workers/js-ffi/index.html",
  "bindings/overview/index.html",
  "bindings/storage-and-data/index.html",
  "bindings/platform-and-ai/index.html",
  "bindings/observability/index.html",
  "reference/architecture/index.html",
  "reference/packages/index.html",
  "testing/index.html",
  "benchmarks/index.html",
];

function walkFiles(dir, ext) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...walkFiles(full, ext));
    } else if (full.endsWith(ext)) {
      out.push(full);
    }
  }
  return out;
}

describe("Moonflare Astro Starlight docs site", () => {
  beforeAll(() => {
    execFileSync("npm", ["--prefix", WEBSITE_DIR, "run", "build"], {
      cwd: ROOT,
      stdio: "pipe",
      timeout: 60_000,
    });
  }, 60_000);

  it("generates all expected Starlight pages and Pagefind search index", () => {
    for (const rel of EXPECTED_ROUTES) {
      const full = path.join(DIST, rel);
      expect(fs.existsSync(full), `missing built page: ${rel}`).toBe(true);
      const html = fs.readFileSync(full, "utf8");
      expect(html).toContain("<!DOCTYPE html>");
      expect(html).toContain("Moonflare");
    }
    expect(fs.existsSync(path.join(DIST, "pagefind/pagefind.js"))).toBe(true);
    expect(fs.existsSync(path.join(DIST, "sitemap-index.xml"))).toBe(true);
    expect(fs.existsSync(path.join(DIST, "start/why-js-only/index.html"))).toBe(false);
    expect(fs.existsSync(path.join(DIST, "start/targets/index.html"))).toBe(false);
  });

  it("has zero broken internal /moonflare/ links or #fragment anchors", () => {
    const htmlFiles = walkFiles(DIST, ".html");
    const idsByRoute = new Map();

    for (const file of htmlFiles) {
      const rel = "/" + path.relative(DIST, file).replace(/index\.html$/, "");
      const route = "/moonflare" + (rel === "/" ? "/" : rel);
      const html = fs.readFileSync(file, "utf8");
      const ids = new Set();
      for (const m of html.matchAll(/\bid="([^"]+)"/g)) {
        ids.add(m[1]);
      }
      idsByRoute.set(route, ids);
      if (route.endsWith("/") && route !== "/moonflare/") {
        idsByRoute.set(route.slice(0, -1), ids);
      }
    }

    const broken = [];
    for (const file of htmlFiles) {
      const relFile = path.relative(DIST, file);
      const html = fs.readFileSync(file, "utf8");
      for (const m of html.matchAll(/\bhref="(\/moonflare\/[^"]*)"/g)) {
        const href = m[1];
        if (
          href.startsWith("/moonflare/_astro/") ||
          href.startsWith("/moonflare/pagefind/") ||
          /\.(svg|png|xml|ico|css|js)$/.test(href)
        ) {
          continue;
        }
        const [rawPath, frag] = href.split("#");
        if (/\.(md|txt)$/.test(rawPath)) {
          const assetRel = rawPath.replace(/^\/moonflare\//, "");
          if (!fs.existsSync(path.join(DIST, assetRel))) {
            broken.push(`${relFile}: missing static doc ${href}`);
          }
          continue;
        }
        const normPath = rawPath.endsWith("/") ? rawPath : `${rawPath}/`;
        const ids = idsByRoute.get(normPath) || idsByRoute.get(rawPath);
        if (!ids) {
          broken.push(`${relFile}: broken path ${href}`);
        } else if (frag && !ids.has(frag)) {
          broken.push(`${relFile}: broken anchor ${href}`);
        }
      }
    }
    expect(broken).toEqual([]);
  });

  it("renders the Home page with 3 scannable example tabs and official Cloudflare links", () => {
    const html = fs.readFileSync(path.join(DIST, "index.html"), "utf8");
    expect(html).toContain("Fetch");
    expect(html).toContain("Workers KV");
    expect(html).toContain("Durable Object");
    expect(html).toContain("developers.cloudflare.com");
    expect(html).toContain("/moonflare/start/quickstart/");
    expect(html).toContain("/moonflare/start/from-typescript/");
    expect(html).toContain("/moonflare/start/workers-for-moonbit/");
  });

  it("renders real benchmark JSON data with TOC headings and no EXT badges", () => {
    const results = JSON.parse(
      fs.readFileSync(path.join(ROOT, "benchmarks/results.json"), "utf8"),
    );
    const html = fs.readFileSync(
      path.join(DIST, "benchmarks/index.html"),
      "utf8",
    );
    expect(html).toContain("Bundle sizes");
    expect(html).toContain("Local throughput and latency");
    expect(html).toContain("Live Workers");
    expect(html).toContain(String(results.runtimes["moonbit-js"].bundle.totalGzipKb));
    expect(html).toContain(
      String(results.runtimes["moonbit-wasm-gc"].bundle.totalGzipKb),
    );
    expect(html).not.toMatch(/>\s*EXT\s*</);
  });

  it("renders a desktop sidebar collapse toggle on docs pages and zero #warnings(\"-67\") in docs", () => {
    const quickstartHtml = fs.readFileSync(
      path.join(DIST, "start/quickstart/index.html"),
      "utf8",
    );
    expect(quickstartHtml).toContain('class="mf-sidebar-toggle"');
    expect(quickstartHtml).toContain("moonflare-sidebar-collapsed");

    const homeHtml = fs.readFileSync(path.join(DIST, "index.html"), "utf8");
    expect(homeHtml).not.toContain('class="mf-sidebar-toggle"');

    const mdxFiles = walkFiles(DOCS_DIR, ".mdx");
    const warningHits = [];
    for (const file of mdxFiles) {
      const text = fs.readFileSync(file, "utf8");
      if (text.includes('#warnings("-67")')) {
        warningHits.push(path.relative(ROOT, file));
      }
    }
    expect(warningHits).toEqual([]);
  });

  it("contains zero stale removed @runtime/@bindings, fetch_request, TestEnv mock, or dropped Wasm/Bridge-A references", () => {
    const mdxFiles = walkFiles(DOCS_DIR, ".mdx");
    const stalePattern =
      /jmorrell\/moonflare\/(?:runtime|bindings)\b|@(?:runtime|bindings)\b|\bfetch_request\b|\.(with_kv|with_r2|with_d1_mock|with_queue|with_cache|fetch_http)\(|moonflareJs|moonflareWasm|vite\/wasm|vite\/js|DurableObjectRequest|DurableObjectResponse|FetchResponse|StreamingFetchResponse|host_ffi|wasm-engine/;
    const hits = [];
    for (const file of mdxFiles) {
      const text = fs.readFileSync(file, "utf8");
      const m = text.match(stalePattern);
      if (m) {
        hits.push(`${path.relative(ROOT, file)}: ${m[0]}`);
      }
    }
    expect(hits).toEqual([]);
  });

  it("ships a valid Moonflare Agent Skill, package.json wiring, and starter AGENTS.md without stale references", () => {
    const skillPath = path.join(ROOT, "skills/moonflare/SKILL.md");
    expect(fs.existsSync(skillPath), "missing skills/moonflare/SKILL.md").toBe(true);
    const skill = fs.readFileSync(skillPath, "utf8");

    const fm = skill.match(/^---\n([\s\S]*?)\n---\n/);
    expect(fm, "SKILL.md must start with valid YAML frontmatter").toBeTruthy();
    expect(fm[1]).toMatch(/^name:\s*moonflare$/m);
    expect(fm[1]).toMatch(/^description:\s*\S+/m);

    const pkg = JSON.parse(
      fs.readFileSync(path.join(ROOT, "package.json"), "utf8"),
    );
    expect(pkg.files).toContain("skills/");
    expect(pkg.exports?.["./skill"]).toBe("./skills/moonflare/SKILL.md");

    const staleSkillPattern =
      /@(?:bindings|runtime)\b|\b(?:moonflareJs|moonflareWasm|DurableObjectRequest|FetchResponse|TypedBox|retryable_methods)\b/;
    const staleMatch = skill.match(staleSkillPattern);
    expect(staleMatch, `stale reference in SKILL.md: ${staleMatch?.[0]}`).toBeNull();

    // Allow `fetch_request` only when explicitly documenting low-level `cf_sys`.
    const badFetchReqLines = skill
      .split("\n")
      .filter((line) => /\bfetch_request\b/.test(line) && !/\bcf_sys\b/.test(line));
    expect(badFetchReqLines).toEqual([]);

    const agentsPath = path.join(ROOT, "examples/cf-vite-starter/AGENTS.md");
    expect(fs.existsSync(agentsPath), "missing examples/cf-vite-starter/AGENTS.md").toBe(true);
    const agents = fs.readFileSync(agentsPath, "utf8");
    expect(agents).toContain("node_modules/moonflare/skills/moonflare/SKILL.md");
  });

  it("emits llms.txt, llms-full.txt, and clean per-page .md files for every doc route", () => {
    const llmsTxtPath = path.join(DIST, "llms.txt");
    const llmsFullPath = path.join(DIST, "llms-full.txt");
    expect(fs.existsSync(llmsTxtPath), "missing dist/llms.txt").toBe(true);
    expect(fs.existsSync(llmsFullPath), "missing dist/llms-full.txt").toBe(true);

    const llmsTxt = fs.readFileSync(llmsTxtPath, "utf8");
    const llmsFull = fs.readFileSync(llmsFullPath, "utf8");
    expect(llmsTxt.length).toBeGreaterThan(200);
    expect(llmsTxt).toContain("npx skills add jmorrell/moonflare");
    expect(llmsTxt).toContain("https://jmorrell.github.io/moonflare/llms-full.txt");
    expect(llmsFull.length).toBeGreaterThan(20_000);

    const stripFences = (md) => {
      const out = [];
      let inFence = false;
      for (const line of md.split("\n")) {
        if (/^\s*```/.test(line)) {
          inFence = !inFence;
          continue;
        }
        if (!inFence) out.push(line);
      }
      return out.join("\n");
    };

    const rawMdxLeaks =
      /(?:^\s*import\s+[\s\S]*?\s+from\s+["']|<\/?(?:Tabs|TabItem|CardGrid|Card|LinkCard)\b|<HeroEclipse\b|<ArchitectureDiagram\b|<BenchmarkReport\b)/m;

    for (const rel of EXPECTED_ROUTES) {
      const mdRel = rel === "index.html" ? "index.md" : rel.replace(/\/index\.html$/, ".md");
      const mdPath = path.join(DIST, mdRel);
      expect(fs.existsSync(mdPath), `missing built markdown: ${mdRel}`).toBe(true);
      const md = fs.readFileSync(mdPath, "utf8");
      expect(md.length, `empty built markdown: ${mdRel}`).toBeGreaterThan(100);
      expect(llmsTxt, `llms.txt missing ${mdRel}`).toContain(
        `https://jmorrell.github.io/moonflare/${mdRel}`,
      );
      const prose = stripFences(md);
      const leak = prose.match(rawMdxLeaks);
      expect(leak, `raw MDX leak in ${mdRel}: ${leak?.[0]}`).toBeNull();
    }

    const fullProse = stripFences(llmsFull);
    expect(fullProse.match(rawMdxLeaks)).toBeNull();
  });

  it("renders PageActions bar on doc pages only, llms.txt alternate link, #agent-setup, and synced lang tabs", () => {
    const homeHtml = fs.readFileSync(path.join(DIST, "index.html"), "utf8");
    expect(homeHtml).not.toContain("mf-page-actions");
    expect(homeHtml).toContain('rel="alternate"');
    expect(homeHtml).toContain('href="/moonflare/llms.txt"');

    const quickstartHtml = fs.readFileSync(
      path.join(DIST, "start/quickstart/index.html"),
      "utf8",
    );
    expect(quickstartHtml).toContain("mf-page-actions");
    expect(quickstartHtml).toContain('data-copy-md="/moonflare/start/quickstart.md"');
    expect(quickstartHtml).toContain('href="/moonflare/start/quickstart.md"');
    expect(quickstartHtml).toContain('href="/moonflare/start/quickstart/#agent-setup"');
    expect(quickstartHtml).toContain('id="agent-setup"');

    for (const rel of ["start/from-typescript/index.html", "cookbook/index.html"]) {
      const html = fs.readFileSync(path.join(DIST, rel), "utf8");
      expect(html, `${rel} missing synced lang tabs`).toContain('data-sync-key="lang"');
      const idxMb = html.indexOf('role="tab"');
      expect(idxMb, `${rel} missing tab role`).toBeGreaterThan(-1);
      // Verify MoonBit is listed before TypeScript inside the first synced tab group.
      const langGroupStart = html.indexOf('data-sync-key="lang"');
      const slice = html.slice(langGroupStart, langGroupStart + 2500);
      const mbPos = slice.indexOf("MoonBit");
      const tsPos = slice.indexOf("TypeScript");
      expect(mbPos, `${rel} missing MoonBit tab`).toBeGreaterThan(-1);
      expect(tsPos, `${rel} missing TypeScript tab`).toBeGreaterThan(-1);
      expect(mbPos, `${rel} should place MoonBit tab before TypeScript`).toBeLessThan(tsPos);
    }
  });
});
