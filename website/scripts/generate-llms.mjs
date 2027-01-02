import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { sidebar } from "../src/sidebar.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEBSITE_DIR = path.resolve(__dirname, "..");
const ROOT_DIR = path.resolve(WEBSITE_DIR, "..");
const DOCS_DIR = path.join(WEBSITE_DIR, "src/content/docs");
const DIST_DIR = path.join(WEBSITE_DIR, "dist");
const SITE_ORIGIN = "https://jmorrell.github.io";
const BASE_PATH = "/moonflare";

function walkDocs(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...walkDocs(full));
    } else if (/\.(mdx|md)$/.test(entry.name)) {
      out.push(full);
    }
  }
  return out.sort();
}

function parseFrontmatter(raw) {
  const m = raw.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?/);
  if (!m) return { data: {}, body: raw };
  const fm = m[1];
  const body = raw.slice(m[0].length);
  const data = {};
  for (const line of fm.split(/\r?\n/)) {
    const kv = line.match(/^([a-zA-Z0-9_-]+):\s*(.+)$/);
    if (kv) {
      let val = kv[2].trim();
      if (
        (val.startsWith('"') && val.endsWith('"')) ||
        (val.startsWith("'") && val.endsWith("'"))
      ) {
        val = val.slice(1, -1);
      }
      data[kv[1]] = val;
    }
  }
  return { data, body };
}

function loadBenchmarkSummary(section) {
  const jsonPath = path.join(ROOT_DIR, "benchmarks/results.json");
  if (!fs.existsSync(jsonPath)) {
    return `See raw benchmark data: https://github.com/jmorrell/moonflare/blob/main/benchmarks/results.json`;
  }
  const data = JSON.parse(fs.readFileSync(jsonPath, "utf8"));
  const runtimes = data.runtimes || {};
  if (section === "bundle") {
    const rows = [
      "| Runtime | Total raw (KiB) | Total gzip (KiB) |",
      "| :--- | ---: | ---: |",
    ];
    for (const [id, rt] of Object.entries(runtimes)) {
      if (rt?.bundle) {
        rows.push(
          `| ${rt.name || id} | ${rt.bundle.totalRawKb} | ${rt.bundle.totalGzipKb} |`,
        );
      }
    }
    return rows.join("\n");
  }
  if (section === "startup") {
    const rows = [
      "| Runtime | First request mean (ms) | p50 (ms) |",
      "| :--- | ---: | ---: |",
    ];
    for (const [id, rt] of Object.entries(runtimes)) {
      const f = rt?.coldStart?.firstRequestMs;
      if (f) {
        rows.push(`| ${rt.name || id} | ${f.mean} | ${f.p50} |`);
      }
    }
    return rows.join("\n");
  }
  if (section === "summary") {
    const mbJs = runtimes["moonbit-js"];
    if (mbJs?.bundle) {
      return `MoonBit JS benchmark Worker bundle: **${mbJs.bundle.totalGzipKb} KiB** gzip (${mbJs.bundle.totalRawKb} KiB raw). See [results.json](https://github.com/jmorrell/moonflare/blob/main/benchmarks/results.json) for full local and live metrics.`;
    }
  }
  if (section === "live") {
    return `Live Cloudflare Workers results: [benchmarks/results-live.json](https://github.com/jmorrell/moonflare/blob/main/benchmarks/results-live.json).`;
  }
  return `Local throughput and latency results: [benchmarks/results.json](https://github.com/jmorrell/moonflare/blob/main/benchmarks/results.json).`;
}

function stripInlineHtmlAnchors(text) {
  return text.replace(
    /<a\s+[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/g,
    (_, href, label) => `[${label.replace(/\s+/g, " ").trim()}](${href})`,
  );
}

function cleanOutsideCode(chunk) {
  let s = chunk;

  // Strip ESM import lines used by MDX components.
  s = s.replace(/^\s*import\s+[\s\S]*?\s+from\s+["'][^"']+["'];?\s*$/gm, "");

  // Remove HeroEclipse and expand ArchitectureDiagram and BenchmarkReport placeholders.
  s = s.replace(/<HeroEclipse\s*\/>/g, "");
  s = s.replace(
    /<ArchitectureDiagram\s*\/>/g,
    [
      "- **Your Worker** (`src/*.mbt` + `cloudflare.config.ts`) — handlers, Durable Objects, Entrypoints, and binding declarations.",
      "- **Moonflare Packages** (`@http`, `@workers`, `@router`, `@cf`) — idiomatic HTTP, runtime, routing, and re-exported binding APIs.",
      "- **Vite Plugin** (`moonflare/vite`) — `AppEnv` / `AppExports` codegen, lints, `--target js` compilation, and sourcemaps.",
      "- **Generated FFI (`@cf_sys`) → Cloudflare Workers (`workerd` / Edge)** — direct V8 bindings generated from `@cloudflare/workers-types`.",
    ].join("\n"),
  );
  s = s.replace(
    /<BenchmarkReport\s+section="([^"]+)"\s*\/>/g,
    (_, section) => loadBenchmarkSummary(section),
  );

  // Convert Starlight LinkCard and Card components to Markdown list items.
  s = s.replace(
    /<LinkCard\b((?:"[^"]*"|'[^']*'|[^'">])*?)\/>/g,
    (_, attrs) => {
      const title = attrs.match(/\btitle="([^"]+)"/)?.[1] || "";
      const href = attrs.match(/\bhref="([^"]+)"/)?.[1] || "";
      const desc = attrs.match(/\bdescription="([^"]+)"/)?.[1] || "";
      return desc ? `- [${title}](${href}): ${desc}` : `- [${title}](${href})`;
    },
  );

  s = s.replace(
    /<Card\b[^>]*title="([^"]+)"[^>]*>([\s\S]*?)<\/Card>/g,
    (_, title, body) => {
      const cleaned = stripInlineHtmlAnchors(body)
        .replace(/&lt;/g, "<")
        .replace(/&gt;/g, ">")
        .replace(/\s+/g, " ")
        .trim();
      return `- **${title}** — ${cleaned}`;
    },
  );

  // Strip CardGrid wrappers.
  s = s.replace(/<\/?CardGrid\b[^>]*>/g, "");

  // Convert Starlight Tabs / TabItem to clean headings.
  s = s.replace(/<\/?Tabs\b[^>]*>/g, "");
  s = s.replace(/<TabItem\b[^>]*label="([^"]+)"[^>]*>/g, "\n#### $1\n");
  s = s.replace(/<\/TabItem>/g, "");

  // Convert Starlight admonitions (:::tip[Title] ... :::) to blockquotes.
  s = s.replace(
    /^:::(tip|note|caution|danger)(?:\[([^\]]+)\])?\s*$/gm,
    (_, kind, label) => {
      const cap = kind.charAt(0).toUpperCase() + kind.slice(1);
      return label ? `> **${cap} — ${label}:**` : `> **${cap}:**`;
    },
  );
  s = s.replace(/^:::\s*$/gm, "");

  // Convert <details><summary>...</summary> wrappers cleanly.
  s = s.replace(
    /<summary>([\s\S]*?)<\/summary>/g,
    (_, text) => `**${text.trim()}**\n`,
  );
  s = s.replace(/<\/?details\b[^>]*>/g, "");

  // Strip layout wrapper divs and turn inline anchors into Markdown links.
  s = stripInlineHtmlAnchors(s);
  s = s.replace(/<\/?div\b[^>]*>/g, "");

  return s;
}

function cleanMdxBody(body) {
  // Split strictly on fenced code blocks so code contents are never modified.
  const lines = body.split(/\r?\n/);
  const parts = [];
  let buffer = [];
  let inFence = false;
  let fenceMarker = "";

  for (const line of lines) {
    const fenceMatch = line.match(/^(\s*)(`{3,}|~{3,})/);
    if (!inFence && fenceMatch) {
      if (buffer.length > 0) {
        parts.push({ code: false, text: buffer.join("\n") });
        buffer = [];
      }
      inFence = true;
      fenceMarker = fenceMatch[2].charAt(0);
      buffer.push(line);
    } else if (
      inFence &&
      line.match(new RegExp(`^\\s*${fenceMarker}{3,}\\s*$`))
    ) {
      buffer.push(line);
      parts.push({ code: true, text: buffer.join("\n") });
      buffer = [];
      inFence = false;
      fenceMarker = "";
    } else {
      buffer.push(line);
    }
  }
  if (buffer.length > 0) {
    parts.push({ code: inFence, text: buffer.join("\n") });
  }

  const out = parts
    .map((p) => (p.code ? p.text : cleanOutsideCode(p.text)))
    .join("\n");

  return out
    .replace(/[ \t]+$/gm, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

function slugFromFile(filePath) {
  const rel = path.relative(DOCS_DIR, filePath).replace(/\\/g, "/");
  return rel.replace(/\.(mdx|md)$/, "");
}

function mdOutPath(slug) {
  return path.join(DIST_DIR, `${slug}.md`);
}

function mdUrl(slug) {
  return `${SITE_ORIGIN}${BASE_PATH}/${slug}.md`;
}

function htmlUrl(slug) {
  if (slug === "index") return `${SITE_ORIGIN}${BASE_PATH}/`;
  return `${SITE_ORIGIN}${BASE_PATH}/${slug}/`;
}

function main() {
  if (!fs.existsSync(DIST_DIR)) {
    throw new Error(`Missing dist directory: ${DIST_DIR}`);
  }

  const allFiles = walkDocs(DOCS_DIR);
  const pagesBySlug = new Map();

  for (const file of allFiles) {
    const slug = slugFromFile(file);
    const raw = fs.readFileSync(file, "utf8");
    const { data, body } = parseFrontmatter(raw);
    const title = data.title || slug;
    const description = data.description || "";
    const cleaned = cleanMdxBody(body);

    const headerLines = [`# ${title}`];
    if (description) headerLines.push("", `> ${description}`);
    headerLines.push("", `Source: ${htmlUrl(slug)}`);
    const pageMd = `${headerLines.join("\n")}\n\n${cleaned}\n`;

    const outPath = mdOutPath(slug);
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, pageMd, "utf8");

    pagesBySlug.set(slug, { slug, title, description, pageMd });
  }

  // Build llms.txt grouped by sidebar section.
  const llmsLines = [
    "# Moonflare",
    "",
    "> Write Cloudflare Workers in MoonBit targeting native V8 JavaScript (`--target js`) with Vite, Cloudflare's `cf` CLI, typed `AppEnv`/`AppExports` codegen, `SqlQuery <+`, and `Html <+`.",
    "",
    "## Agent Setup",
    "",
    "- Install the Moonflare Agent Skill: `npx skills add jmorrell/moonflare`",
    "- Bundled inside every project's npm package: `node_modules/moonflare/skills/moonflare/SKILL.md`",
    `- Complete concatenated documentation: ${SITE_ORIGIN}${BASE_PATH}/llms-full.txt`,
    "",
  ];

  const orderedSlugs = [];
  if (pagesBySlug.has("index")) {
    const home = pagesBySlug.get("index");
    llmsLines.push("## Overview", "");
    llmsLines.push(
      `- [${home.title}](${mdUrl("index")}): ${home.description}`,
    );
    llmsLines.push("");
    orderedSlugs.push("index");
  }

  for (const group of sidebar) {
    llmsLines.push(`## ${group.label}`, "");
    for (const item of group.items) {
      const page = pagesBySlug.get(item.slug);
      if (!page) continue;
      const desc = page.description ? `: ${page.description}` : "";
      llmsLines.push(`- [${page.title}](${mdUrl(page.slug)})${desc}`);
      orderedSlugs.push(page.slug);
    }
    llmsLines.push("");
  }

  // Include any docs page not listed in the sidebar.
  const extras = [...pagesBySlug.keys()].filter(
    (slug) => !orderedSlugs.includes(slug),
  );
  if (extras.length > 0) {
    llmsLines.push("## Additional Pages", "");
    for (const slug of extras) {
      const page = pagesBySlug.get(slug);
      const desc = page.description ? `: ${page.description}` : "";
      llmsLines.push(`- [${page.title}](${mdUrl(slug)})${desc}`);
      orderedSlugs.push(slug);
    }
    llmsLines.push("");
  }

  fs.writeFileSync(
    path.join(DIST_DIR, "llms.txt"),
    `${llmsLines.join("\n").trimEnd()}\n`,
    "utf8",
  );

  // Build llms-full.txt with all cleaned pages in reading order.
  const fullHeader = [
    "# Moonflare — Complete Documentation",
    "",
    `> Index: ${SITE_ORIGIN}${BASE_PATH}/llms.txt`,
    "> Agent Skill: `npx skills add jmorrell/moonflare` (`node_modules/moonflare/skills/moonflare/SKILL.md`)",
    "",
  ].join("\n");

  const fullSections = orderedSlugs.map(
    (slug) => pagesBySlug.get(slug).pageMd.trimEnd(),
  );
  fs.writeFileSync(
    path.join(DIST_DIR, "llms-full.txt"),
    `${fullHeader}\n---\n\n${fullSections.join("\n\n---\n\n")}\n`,
    "utf8",
  );

  console.log(
    `[llms] Generated llms.txt, llms-full.txt, and ${pagesBySlug.size} per-page .md files in dist/`,
  );
}

main();
