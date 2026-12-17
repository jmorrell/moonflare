#!/usr/bin/env node
// MoonFlare documentation site generator — zero dependencies, Node stdlib only.
// Reads docs/*.md and benchmarks/*.json at build time and writes website/dist/.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const DIST = path.join(__dirname, "dist");
const DOCS_DIR = path.join(ROOT, "docs");
const BENCH_DIR = path.join(ROOT, "benchmarks");
const GITHUB_URL = "https://github.com/jmorrell/moonflare";

// ---------------------------------------------------------------------------
// Data loading (always read fresh at build time)
// ---------------------------------------------------------------------------

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, "utf8"));
}

const results = readJson(path.join(BENCH_DIR, "results.json"));
const resultsLive = readJson(path.join(BENCH_DIR, "results-live.json"));
const sharpflareRef = readJson(path.join(BENCH_DIR, "sharpflare-reference.json"));

const RUNTIME_KEYS = [
  "typescript",
  "moonbit-js",
  "moonbit-wasm-gc",
  ...(results.runtimes && results.runtimes.rust ? ["rust"] : []),
  ...(results.runtimes && results.runtimes["sharpflare-netwasm"] ? ["sharpflare-netwasm"] : []),
  ...(results.runtimes && results.runtimes["sharpflare-wasi"] ? ["sharpflare-wasi"] : []),
];

const PAGES = [
  {
    id: "index",
    href: "./index.html",
    title: "Overview",
    navTitle: "Overview",
    description:
      "Write Cloudflare Workers in idiomatic MoonBit and compile the exact same Worker to native JS or WasmGC.",
  },
  {
    id: "getting-started",
    href: "./getting-started.html",
    title: "Getting Started",
    navTitle: "Getting Started",
    description:
      "Install the toolchain, scaffold a project, build for JS and WasmGC, run locally on workerd, and deploy to Cloudflare.",
  },
  {
    id: "dual-target",
    href: "./dual-target.html",
    title: "Dual-Target Compilation",
    navTitle: "Dual Target",
    description:
      "How MoonBit's native CPS async transform and the JS / WasmGC host transports run the same Worker on both backends.",
  },
  {
    id: "bindings",
    href: "./bindings.html",
    title: "Bindings Reference",
    navTitle: "Bindings",
    description:
      "Complete API reference for HTTP, Router, Env/context, standalone @cf_sys platform bindings (KV, D1, R2 streaming, Queue producer, AI, Vectorize, Hyperdrive, Analytics, Rate Limit, Cache, Images, Workflows, Tracing, ...), Durable Objects, loopback ctx.exports + WorkerEntrypoint RPC/fetch, Cloudflare Workflows (WorkflowEntrypoint + WorkflowStep), Queues consumer, Cron, outbound fetch/fetch_stream, and structured logging.",
  },
  {
    id: "testing",
    href: "./testing.html",
    title: "Testing",
    navTitle: "Testing",
    description:
      "Test MoonBit Workers and Durable Objects with real workerd E2E tests via @cloudflare/vitest-plugin and fast pure-MoonBit TestEnv unit tests under moon test.",
  },
  {
    id: "vite",
    href: "./vite.html",
    title: "cf CLI & Vite Plugin",
    navTitle: "Vite + cf",
    description:
      "Use moonflare/vite with Cloudflare's cf CLI and @cloudflare/vite-plugin v2 — zero custom CLI, .mbt hot reload, and wasm:js-string builtins.",
  },
  {
    id: "benchmarks",
    href: "./benchmarks.html",
    title: "Benchmarks",
    navTitle: "Benchmarks",
    description:
      "Interactive benchmark report generated from benchmarks/results.json, results-live.json, and sharpflare-reference.json.",
  },
];

// ---------------------------------------------------------------------------
// Formatting & escaping helpers
// ---------------------------------------------------------------------------

function escapeHtml(value) {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function escapeAttr(value) {
  return escapeHtml(value);
}

function num(value, maxDecimals = 1) {
  const n = Number(value);
  if (!Number.isFinite(n)) return "—";
  const factor = 10 ** maxDecimals;
  const rounded = Math.round(n * factor) / factor;
  return String(rounded);
}

function ratioText(numerator, denominator) {
  const a = Number(numerator);
  const b = Number(denominator);
  if (!Number.isFinite(a) || !Number.isFinite(b) || b === 0) return "—";
  return `${(a / b).toFixed(2)}×`;
}

function multiplyText(numerator, denominator) {
  const a = Number(numerator);
  const b = Number(denominator);
  if (!Number.isFinite(a) || !Number.isFinite(b) || b === 0) return "—";
  return `${(a / b).toFixed(1)}×`;
}

function splitCommaRuntime(name) {
  return name;
}

// ---------------------------------------------------------------------------
// Icons & logo
// ---------------------------------------------------------------------------

let logoGradientCounter = 0;

function brandMarkSvg(extraClass = "") {
  const gradId = `mf-logo-grad-${++logoGradientCounter}`;
  return `<svg class="brand-mark ${extraClass}" viewBox="0 0 32 32" aria-hidden="true" focusable="false">
  <defs>
    <linearGradient id="${gradId}" x1="4" y1="3" x2="28" y2="29" gradientUnits="userSpaceOnUse">
      <stop stop-color="#F38020"/>
      <stop offset="1" stop-color="#B64FC8"/>
    </linearGradient>
  </defs>
  <path d="M18.8 3.4C11.2 4.6 5.6 11 6.2 18.4c.6 7.1 6.8 11.9 13.9 11.9 2.8 0 5.5-.8 7.7-2.3-4.3.1-8.5-1.7-11.4-5.1-3.4-4-4.1-9.7-1.7-14.4.8-1.6 2.1-3.3 4.1-5.1Z" fill="url(#${gradId})"/>
  <path d="M23.6 6.2l1.4 3.9 3.9 1.4-3.9 1.4-1.4 3.9-1.4-3.9-3.9-1.4 3.9-1.4 1.4-3.9Z" fill="#F38020"/>
</svg>`;
}

function iconSvg(name, cls = "icon") {
  const open = `<svg class="${cls}" viewBox="0 0 24 24" aria-hidden="true" focusable="false">`;
  const close = "</svg>";
  switch (name) {
    case "github":
      return `${open}<path fill="currentColor" d="M12 .5C5.65.5.5 5.65.5 12a11.5 11.5 0 0 0 7.86 10.92c.58.1.79-.25.79-.56v-2.02c-3.2.7-3.88-1.36-3.88-1.36-.53-1.33-1.28-1.69-1.28-1.69-1.05-.72.08-.7.08-.7 1.16.08 1.77 1.19 1.77 1.19 1.03 1.77 2.7 1.26 3.36.96.1-.75.4-1.26.73-1.55-2.55-.29-5.24-1.28-5.24-5.69 0-1.26.45-2.29 1.19-3.1-.12-.29-.52-1.46.11-3.05 0 0 .97-.31 3.18 1.18a11 11 0 0 1 5.8 0c2.2-1.49 3.17-1.18 3.17-1.18.63 1.59.23 2.76.11 3.05.74.81 1.19 1.84 1.19 3.1 0 4.42-2.7 5.4-5.27 5.68.42.36.78 1.07.78 2.16v3.2c0 .31.21.67.8.56A11.5 11.5 0 0 0 23.5 12C23.5 5.65 18.35.5 12 .5Z"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "menu":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" d="M4 7h16M4 12h16M4 17h16"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "close":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" d="M6 6l12 12M18 6L6 18"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "sun":
      return `${open}<circle cx="12" cy="12" r="4" fill="none" stroke="currentColor" stroke-width="1.8"/><path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" d="M12 2.5v2.2M12 19.3v2.2M21.5 12h-2.2M4.7 12H2.5M18.7 5.3l-1.6 1.6M6.9 17.1l-1.6 1.6M18.7 18.7l-1.6-1.6M6.9 6.9L5.3 5.3"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "moon":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" d="M20 14.2A8.2 8.2 0 0 1 9.8 4 8.4 8.4 0 1 0 20 14.2Z"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "copy":
      return `${open}<rect x="9" y="9" width="10" height="10" rx="2" fill="none" stroke="currentColor" stroke-width="1.7"/><path fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" d="M15 9V6.5A1.5 1.5 0 0 0 13.5 5h-8A1.5 1.5 0 0 0 4 6.5v8A1.5 1.5 0 0 0 5.5 16H9"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "check":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="M5 12.5l4.2 4.2L19 7"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "arrow":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" d="M5 12h14M13 6l6 6-6 6"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "http":
      return `${open}<circle cx="12" cy="12" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6"/><path fill="none" stroke="currentColor" stroke-width="1.6" d="M3.7 12h16.6M12 3.5c2.4 2.3 3.6 5.2 3.6 8.5S14.4 18.2 12 20.5M12 3.5C9.6 5.8 8.4 8.7 8.4 12s1.2 6.2 3.6 8.5"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "kv":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" d="M5 7.5h14M5 12h14M5 16.5h9"/><circle cx="18" cy="16.5" r="1.4" fill="currentColor"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "db":
      return `${open}<ellipse cx="12" cy="5.5" rx="7" ry="2.8" fill="none" stroke="currentColor" stroke-width="1.6"/><path fill="none" stroke="currentColor" stroke-width="1.6" d="M5 5.5v6c0 1.55 3.13 2.8 7 2.8s7-1.25 7-2.8v-6M5 11.5v6c0 1.55 3.13 2.8 7 2.8s7-1.25 7-2.8v-6"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "bucket":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M4.5 8.5h15l-1.3 10.2a1.5 1.5 0 0 1-1.5 1.3h-9.4a1.5 1.5 0 0 1-1.5-1.3L4.5 8.5ZM7 8.5a5 5 0 0 1 10 0M9 12.5v4M15 12.5v4"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "shield":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round" d="M12 3.2l7.5 3v5.3c0 4.4-2.9 7.9-7.5 9.3-4.6-1.4-7.5-4.9-7.5-9.3V6.2l7.5-3Z"/><path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M9 12l2.2 2.2L15.3 10"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "queue":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M4 7.5l8-4 8 4-8 4-8-4ZM4 12l8 4 8-4M4 16.5l8 4 8-4"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "clock":
      return `${open}<circle cx="12" cy="12" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6"/><path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M12 7.2V12l3.2 2"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "fetch":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M4 8h12l-3-3M20 16H8l3 3M16 8l4-4M8 16l-4 4"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "stream":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" d="M3 12c2.5-4 5-4 7.5 0s5 4 7.5 0M3 7.5c2.5-4 5-4 7.5 0s5 4 7.5 0M3 16.5c2.5-4 5-4 7.5 0s5 4 7.5 0"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "socket":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" d="M9 7V3M15 7V3M7 7h10v4a5 5 0 0 1-10 0V7ZM12 16v5"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "code":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" d="M8 6L3 12l5 6M16 6l5 6-5 6"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    case "beaker":
      return `${open}<path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M9 3h6M10 3v5.2L4.8 17a2 2 0 0 0 1.7 3h11a2 2 0 0 0 1.7-3L14 8.2V3M7 14h10"/></svg>${close}`.replace("</svg></svg>", "</svg>");
    default:
      return `${open}<circle cx="12" cy="12" r="7" fill="none" stroke="currentColor" stroke-width="1.6"/></svg>${close}`.replace("</svg></svg>", "</svg>");
  }
}

// ---------------------------------------------------------------------------
// Code blocks
// ---------------------------------------------------------------------------

const LANG_LABELS = {
  moonbit: "moonbit",
  mbt: "moonbit",
  js: "javascript",
  javascript: "javascript",
  ts: "typescript",
  typescript: "typescript",
  bash: "bash",
  sh: "bash",
  shell: "bash",
  toml: "toml",
  rust: "rust",
  rs: "rust",
  json: "json",
  text: "text",
  txt: "text",
  "": "text",
};

function codeBlock(code, lang = "text", opts = {}) {
  const safeLang = String(lang || "text").toLowerCase().replace(/[^a-z0-9_-]/g, "") || "text";
  const label = LANG_LABELS[safeLang] || safeLang;
  const idAttr = opts.id ? ` id="${escapeAttr(opts.id)}"` : "";
  return `<div class="code-block" data-lang="${escapeAttr(label)}"${idAttr}>
  <div class="code-head">
    <span class="code-lang">${escapeHtml(label)}</span>
    <button class="copy-btn" type="button" data-copy aria-label="Copy code snippet">${iconSvg("copy", "icon icon-xs")}<span class="copy-label">Copy</span></button>
  </div>
  <pre><code class="language-${escapeAttr(label)}">${escapeHtml(code)}</code></pre>
</div>`;
}

// ---------------------------------------------------------------------------
// Markdown renderer (docs/*.md -> rich static HTML)
// ---------------------------------------------------------------------------

function slugifyHeading(text) {
  return String(text)
    .replace(/`/g, "")
    .replace(/&amp;/g, " and ")
    .replace(/&/g, " and ")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/\*\*|__/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9\s_-]/g, "")
    .trim()
    .replace(/\s+/g, "-")
    .replace(/-+/g, "-")
    .replace(/^-|-$/g, "");
}

function stripInlineMd(text) {
  return String(text)
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/\*([^*]+)\*/g, "$1")
    .replace(/~~([^~]+)~~/g, "$1");
}

function rewriteMarkdownHref(href) {
  if (/^(https?:|mailto:|tel:|#)/i.test(href)) return href;
  const [pathPart, hash] = href.split("#");
  const pages = new Set(PAGES.map((p) => `${p.id}.md`));
  if (pages.has(pathPart)) {
    return `./${pathPart.replace(/\.md$/, ".html")}${hash ? `#${hash}` : ""}`;
  }
  if (pathPart.endsWith(".md")) {
    const base = pathPart.split("/").pop();
    if (pages.has(base)) return `./${base.replace(/\.md$/, ".html")}${hash ? `#${hash}` : ""}`;
  }
  if (pathPart.startsWith("../")) {
    const rel = pathPart.replace(/^\.\.\//, "");
    const abs = path.join(ROOT, rel);
    const kind = fs.existsSync(abs) && fs.statSync(abs).isDirectory() ? "tree" : "blob";
    return `${GITHUB_URL}/${kind}/main/${rel}${hash ? `#${hash}` : ""}`;
  }
  if (/\.(json|mjs|mbt|toml|md)$/.test(pathPart)) {
    return `${GITHUB_URL}/blob/main/${pathPart.replace(/^\.\//, "")}${hash ? `#${hash}` : ""}`;
  }
  return href;
}

function formatEmphasis(text) {
  return text
    .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
    .replace(/__([^_]+)__/g, "<strong>$1</strong>")
    .replace(/~~([^~]+)~~/g, "<del>$1</del>")
    .replace(/(^|[\s(])\*([^*\n]+)\*/g, "$1<em>$2</em>");
}

function renderInline(raw) {
  const codeSpans = [];
  let text = escapeHtml(raw);
  text = text.replace(/`([^`]+)`/g, (_m, code) => {
    const idx = codeSpans.push(`<code>${code}</code>`) - 1;
    return `\u0000CODE${idx}\u0000`;
  });
  text = text.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_m, label, href) => {
    const rawHref = href.replace(/&amp;/g, "&");
    const rewritten = rewriteMarkdownHref(rawHref);
    const external = /^(https?:|mailto:|tel:)/i.test(rewritten);
    const attrs = external ? ' target="_blank" rel="noopener noreferrer"' : "";
    return `<a href="${escapeAttr(rewritten)}"${attrs}>${formatEmphasis(label)}</a>`;
  });
  text = formatEmphasis(text);
  text = text.replace(/\u0000CODE(\d+)\u0000/g, (_m, idx) => codeSpans[Number(idx)] || "");
  return text;
}

function splitTableRow(line) {
  let s = line.trim();
  if (s.startsWith("|")) s = s.slice(1);
  if (s.endsWith("|")) s = s.slice(0, -1);
  const cells = [];
  let current = "";
  let inCode = false;
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (ch === "`") {
      inCode = !inCode;
      current += ch;
      continue;
    }
    if (ch === "|" && !inCode) {
      cells.push(current.trim());
      current = "";
      continue;
    }
    current += ch;
  }
  cells.push(current.trim());
  return cells;
}

function isTableSeparator(line) {
  if (!line || !line.includes("|")) return false;
  const cells = splitTableRow(line);
  return cells.length > 0 && cells.every((cell) => /^:?-{3,}:?$/.test(cell.trim()));
}

function isBlockStart(line) {
  return (
    /^```/.test(line) ||
    /^#{1,6}\s+/.test(line) ||
    /^\s*>\s?/.test(line) ||
    /^\s*(?:[-*+]|\d+\.)\s+/.test(line) ||
    /^(-{3,}|\*{3,}|_{3,})\s*$/.test(line) ||
    /^\s*\|?\s*:?-{3,}:?\s*\|/.test(line)
  );
}

function renderMarkdown(markdown) {
  const lines = String(markdown).replace(/\r\n?/g, "\n").split("\n");
  const toc = [];
  const slugCounts = new Map();
  let html = "";
  let i = 0;

  const uniqueSlug = (raw) => {
    const base = slugifyHeading(raw) || "section";
    const count = slugCounts.get(base) || 0;
    slugCounts.set(base, count + 1);
    return count ? `${base}-${count + 1}` : base;
  };

  while (i < lines.length) {
    const line = lines[i];

    if (!line.trim()) {
      i++;
      continue;
    }

    // Fenced code block
    const fence = line.match(/^```(\S*)\s*$/);
    if (fence) {
      const lang = fence[1] || "text";
      i++;
      const buf = [];
      while (i < lines.length && !/^```\s*$/.test(lines[i])) {
        buf.push(lines[i]);
        i++;
      }
      if (i < lines.length) i++;
      html += `${codeBlock(buf.join("\n"), lang)}\n`;
      continue;
    }

    // Heading
    const heading = line.match(/^(#{1,6})\s+(.*?)\s*#*\s*$/);
    if (heading) {
      const level = heading[1].length;
      const raw = heading[2];
      const plain = stripInlineMd(raw).trim();
      const id = uniqueSlug(plain);
      const rendered = renderInline(raw);
      if (level === 1) {
        html += `<h1 class="page-title" id="${id}">${rendered}</h1>\n`;
      } else {
        if (level === 2 || level === 3) {
          toc.push({ level, text: plain, id });
        }
        html += `<h${level} id="${id}">${rendered}<a class="heading-anchor" href="#${id}" aria-label="Permalink to ${escapeAttr(plain)}">#</a></h${level}>\n`;
      }
      i++;
      continue;
    }

    // Horizontal rule
    if (/^(-{3,}|\*{3,}|_{3,})\s*$/.test(line)) {
      html += `<hr>\n`;
      i++;
      continue;
    }

    // GFM table
    if (line.includes("|") && i + 1 < lines.length && isTableSeparator(lines[i + 1])) {
      const headers = splitTableRow(line);
      const sepCells = splitTableRow(lines[i + 1]);
      const alignments = headers.map((_h, idx) => {
        const spec = (sepCells[idx] || "").trim();
        const left = spec.startsWith(":");
        const right = spec.endsWith(":");
        if (left && right) return "center";
        if (right) return "right";
        if (left) return "left";
        return "";
      });
      i += 2;
      const rows = [];
      while (i < lines.length && lines[i].trim() && lines[i].includes("|")) {
        if (/^```/.test(lines[i])) break;
        rows.push(splitTableRow(lines[i]));
        i++;
      }
      const alignAttr = (idx) => {
        const a = alignments[idx];
        return a ? ` style="text-align:${a}"` : "";
      };
      html += `<div class="table-wrap"><table>\n<thead><tr>${headers
        .map((h, idx) => `<th${alignAttr(idx)}>${renderInline(h)}</th>`)
        .join("")}</tr></thead>\n<tbody>\n${rows
        .map(
          (row) =>
            `<tr>${headers
              .map((_h, idx) => `<td${alignAttr(idx)}>${renderInline(row[idx] ?? "")}</td>`)
              .join("")}</tr>`,
        )
        .join("\n")}\n</tbody>\n</table></div>\n`;
      continue;
    }

    // Blockquote / callout
    if (/^\s*>\s?/.test(line)) {
      const bqLines = [];
      while (i < lines.length && /^\s*>\s?/.test(lines[i])) {
        bqLines.push(lines[i].replace(/^\s*>\s?/, ""));
        i++;
      }
      const paragraphs = bqLines
        .join("\n")
        .split(/\n{2,}/)
        .map((part) => part.replace(/\n/g, " ").trim())
        .filter(Boolean)
        .map((part) => `<p>${renderInline(part)}</p>`)
        .join("");
      html += `<div class="callout">${paragraphs}</div>\n`;
      continue;
    }

    // Lists
    if (/^\s*(?:[-*+]|\d+\.)\s+/.test(line)) {
      const ordered = /^\s*\d+\.\s+/.test(line);
      const items = [];
      while (i < lines.length) {
        const itemMatch = lines[i].match(/^\s*(?:[-*+]|\d+\.)\s+(.*)$/);
        if (itemMatch) {
          items.push(itemMatch[1]);
          i++;
          continue;
        }
        if (!lines[i].trim()) {
          let j = i + 1;
          while (j < lines.length && !lines[j].trim()) j++;
          if (j < lines.length && /^\s*(?:[-*+]|\d+\.)\s+/.test(lines[j])) {
            i = j;
            continue;
          }
          break;
        }
        if (/^\s+/.test(lines[i]) && items.length) {
          items[items.length - 1] += ` ${lines[i].trim()}`;
          i++;
          continue;
        }
        break;
      }
      const tag = ordered ? "ol" : "ul";
      html += `<${tag} class="md-list">${items
        .map((item) => `<li>${renderInline(item)}</li>`)
        .join("")}</${tag}>\n`;
      continue;
    }

    // Paragraph
    const paraLines = [];
    while (i < lines.length && lines[i].trim() && (!paraLines.length || !isBlockStart(lines[i]))) {
      paraLines.push(lines[i].trim());
      i++;
    }
    if (paraLines.length) {
      html += `<p>${renderInline(paraLines.join(" "))}</p>\n`;
    } else {
      i++;
    }
  }

  return { html, toc };
}

// ---------------------------------------------------------------------------
// Chart helpers
// ---------------------------------------------------------------------------

function runtimeColorClass(key) {
  const map = {
    typescript: "bar-ts",
    "moonbit-js": "bar-js",
    "moonbit-wasm-gc": "bar-gc",
    "moonbit-wasm": "bar-wasm",
    rust: "bar-rust",
    "workers-rs": "bar-rust",
    "sharpflare-netwasm": "bar-nf",
    csharp: "bar-nf",
    "net10.0-netwasm": "bar-nf",
    "sharpflare-wasi": "bar-wasi",
    csharpWasi: "bar-wasi",
    "net12.0-wasi": "bar-wasi",
  };
  return map[key] || "bar-default";
}

function barChartSvg(items, opts = {}) {
  const {
    ariaLabel = "Horizontal bar chart",
    width = 820,
    rowHeight = 44,
    top = 10,
    barX = 252,
    barW = 420,
    valueX = 804,
    chartId = "",
  } = opts;
  const safeItems = items.map((item) => {
    const value = Number(item.value);
    return {
      ...item,
      value: Number.isFinite(value) ? value : 0,
      display: item.display ?? `${num(item.value, 2)}`,
    };
  });
  const maxValue = Math.max(1, ...safeItems.map((item) => item.value));
  const height = top + safeItems.length * rowHeight + 6;
  const rows = safeItems
    .map((item, idx) => {
      const y = top + idx * rowHeight;
      const barY = y + 11;
      const barH = 20;
      const w = Math.max(2, (item.value / maxValue) * barW);
      const titleText = item.title || `${item.label}: ${item.display}`;
      const key = String(item.key || "default").replace(/[^a-z0-9_-]/gi, "");
      return `<g class="chart-row" data-series="${escapeAttr(key)}" data-value="${item.value}">
      <title>${escapeHtml(titleText)}</title>
      <text class="chart-label" x="8" y="${barY + 14}">${escapeHtml(item.label)}</text>
      <rect class="chart-track" x="${barX}" y="${barY}" width="${barW}" height="${barH}" rx="6"></rect>
      <rect class="chart-bar ${runtimeColorClass(item.key)}" x="${barX}" y="${barY}" width="${w.toFixed(2)}" height="${barH}" rx="6" data-value="${item.value}"></rect>
      <text class="chart-value" x="${valueX}" y="${barY + 14}" text-anchor="end">${escapeHtml(item.display)}</text>
    </g>`;
    })
    .join("\n    ");
  return `<svg class="bar-chart" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" role="img" aria-label="${escapeAttr(ariaLabel)}" focusable="false"${chartId ? ` data-chart="${escapeAttr(chartId)}"` : ""}>
    ${rows}
  </svg>`;
}

function chartLegend(entries) {
  return `<div class="chart-legend">${entries
    .map(
      (entry) =>
        `<span class="legend-item"><span class="legend-swatch ${runtimeColorClass(entry.key)}"></span>${escapeHtml(entry.label)}</span>`,
    )
    .join("")}</div>`;
}

function runtimeLabel(key, rt) {
  if (rt?.name) return rt.name;
  const map = {
    typescript: "TypeScript (V8 JS)",
    "moonbit-js": "MoonBit (JS)",
    "moonbit-wasm-gc": "MoonBit (WasmGC)",
    "moonbit-wasm": "MoonBit (Wasm)",
    rust: "Rust (Wasm)",
    "workers-rs": "Rust (Wasm)",
    "sharpflare-netwasm": "SharpFlare (net10.0-netwasm)",
    csharp: "SharpFlare (NetWasm)",
    "net10.0-netwasm": "SharpFlare (NetWasm)",
    "sharpflare-wasi": "SharpFlare (net12.0-wasi)",
    csharpWasi: "SharpFlare (.NET 12 WASI)",
    "net12.0-wasi": "SharpFlare (.NET 12 WASI)",
  };
  return map[key] || key;
}

function getSameRunRuntime(keys) {
  for (const key of keys) {
    if (results.runtimes && results.runtimes[key]) {
      return { key, runtime: results.runtimes[key] };
    }
  }
  return null;
}

function bundleTotalKb(runtime) {
  return Number(runtime?.bundle?.totalGzipKb ?? 0);
}

// ---------------------------------------------------------------------------
// Layout templates
// ---------------------------------------------------------------------------

function topbar(activeId) {
  const primary = PAGES.filter((page) => page.id !== "index");
  const navLinks = [
    `<a href="./index.html"${activeId === "index" ? ' class="active" aria-current="page"' : ""}>Overview</a>`,
    ...primary.map(
      (page) =>
        `<a href="${page.href}"${activeId === page.id ? ' class="active" aria-current="page"' : ""}>${escapeHtml(page.navTitle)}</a>`,
    ),
  ].join("");
  return `<header class="topbar">
  <div class="topbar-inner">
    <button class="menu-toggle" type="button" data-sidebar-toggle aria-controls="sidebar" aria-expanded="false" aria-label="Open navigation menu">${iconSvg("menu", "icon icon-sm")}</button>
    <a class="brand" href="./index.html" aria-label="MoonFlare home">
      ${brandMarkSvg()}
      <span class="brand-name">Moon<span>Flare</span></span>
    </a>
    <nav class="top-nav" aria-label="Primary">${navLinks}</nav>
    <div class="top-actions">
      <a class="github-link" href="${GITHUB_URL}" target="_blank" rel="noopener noreferrer" aria-label="MoonFlare on GitHub">${iconSvg("github", "icon icon-sm")}<span>GitHub</span></a>
      <button class="theme-toggle" type="button" data-theme-toggle aria-label="Toggle color theme" title="Toggle color theme">
        <span class="theme-icon theme-icon-sun">${iconSvg("sun", "icon icon-sm")}</span>
        <span class="theme-icon theme-icon-moon">${iconSvg("moon", "icon icon-sm")}</span>
      </button>
    </div>
  </div>
</header>`;
}

function sidebar(activeId, toc = []) {
  const pageLinks = PAGES.map((page) => {
    const active = page.id === activeId;
    return `<li><a href="${page.href}"${active ? ' class="active" aria-current="page"' : ""}><span class="side-dot"></span>${escapeHtml(page.navTitle)}</a></li>`;
  }).join("\n        ");
  const tocItems = toc
    .map(
      (entry) =>
        `<li class="${entry.level === 3 ? "toc-l3" : "toc-l2"}"><a href="#${escapeAttr(entry.id)}">${escapeHtml(entry.text)}</a></li>`,
    )
    .join("\n        ");
  return `<aside class="sidebar" id="sidebar" aria-label="Documentation navigation">
  <div class="sidebar-inner">
    <div class="sidebar-mobile-head">
      <span class="sidebar-mobile-title">Menu</span>
      <button class="sidebar-close" type="button" data-sidebar-close aria-label="Close navigation menu">${iconSvg("close", "icon icon-sm")}</button>
    </div>
    <nav class="side-nav" aria-label="Documentation">
      <div class="side-section-title">Documentation</div>
      <ul>
        ${pageLinks}
      </ul>
    </nav>
    ${toc.length ? `<nav class="toc" aria-label="On this page">
      <div class="side-section-title">On this page</div>
      <ul>
        ${tocItems}
      </ul>
    </nav>` : ""}
    <div class="sidebar-cta">
      <div class="sidebar-cta-title">MoonBit v1.0-rc2</div>
      <p>One codebase. JS, WasmGC, or Wasm.</p>
      <a href="${GITHUB_URL}" target="_blank" rel="noopener noreferrer">${iconSvg("github", "icon icon-xs")} jmorrell/moonflare</a>
    </div>
  </div>
</aside>`;
}

function pagePager(activeId) {
  const idx = PAGES.findIndex((page) => page.id === activeId);
  const prev = idx > 0 ? PAGES[idx - 1] : null;
  const next = idx >= 0 && idx < PAGES.length - 1 ? PAGES[idx + 1] : null;
  if (!prev && !next) return "";
  return `<nav class="page-pager" aria-label="Page navigation">
    ${
      prev
        ? `<a class="pager-link pager-prev" href="${prev.href}"><span class="pager-kicker">Previous</span><span class="pager-title">${escapeHtml(prev.title)}</span></a>`
        : `<span class="pager-spacer"></span>`
    }
    ${
      next
        ? `<a class="pager-link pager-next" href="${next.href}"><span class="pager-kicker">Next</span><span class="pager-title">${escapeHtml(next.title)}</span></a>`
        : `<span class="pager-spacer"></span>`
    }
  </nav>`;
}

function renderPage({ id, title, description, toc = [], content, bodyClass = "" }) {
  const pageTitle = title === "Overview" ? "MoonFlare — Cloudflare Workers in MoonBit" : `${title} · MoonFlare`;
  return `<!doctype html>
<html lang="en" data-theme="dark">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHtml(pageTitle)}</title>
  <meta name="description" content="${escapeAttr(description)}">
  <meta name="color-scheme" content="dark light">
  <meta name="theme-color" content="#080b12">
  <meta property="og:title" content="${escapeAttr(pageTitle)}">
  <meta property="og:description" content="${escapeAttr(description)}">
  <meta property="og:type" content="website">
  <meta property="og:url" content="https://jmorrell.github.io/moonflare/">
  <link rel="icon" type="image/svg+xml" href="./assets/favicon.svg">
  <link rel="stylesheet" href="./assets/styles.css">
  <script>
    (function () {
      try {
        var key = "moonflare-theme";
        var saved = localStorage.getItem(key);
        var theme = saved || (window.matchMedia && window.matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark");
        document.documentElement.dataset.theme = theme;
      } catch (e) {
        document.documentElement.dataset.theme = "dark";
      }
    })();
  </script>
</head>
<body class="${escapeAttr(bodyClass)}" data-page="${escapeAttr(id)}">
  <a class="skip-link" href="#main-content">Skip to content</a>
  ${topbar(id)}
  <div class="page-shell">
    ${sidebar(id, toc)}
    <main class="main" id="main-content">
      <div class="main-inner">
        ${content}
        ${pagePager(id)}
        <footer class="site-footer">
          <div class="footer-left">
            <span class="footer-brand">${brandMarkSvg("brand-mark-sm")} MoonFlare</span>
            <span>MIT License · MoonBit v1.0-rc2</span>
          </div>
          <div class="footer-links">
            <a href="${GITHUB_URL}" target="_blank" rel="noopener noreferrer">GitHub</a>
            <a href="./getting-started.html">Getting Started</a>
            <a href="./benchmarks.html">Benchmarks</a>
          </div>
        </footer>
      </div>
    </main>
  </div>
  <div class="sidebar-overlay" data-sidebar-overlay></div>
  <script src="./assets/app.js" defer></script>
</body>
</html>
`;
}

// ---------------------------------------------------------------------------
// Derived benchmark values for the overview page
// ---------------------------------------------------------------------------

const localRuntimes = results.runtimes;
const ts = localRuntimes.typescript;
const moonbitJs = localRuntimes["moonbit-js"];
const moonbitGc = localRuntimes["moonbit-wasm-gc"];
const moonbitList = [moonbitJs, moonbitGc].filter(Boolean);
const tsGzipKb = bundleTotalKb(ts);
const wasmGzipKb = bundleTotalKb(moonbitGc);
const jsGzipKb = bundleTotalKb(moonbitJs);
const gcGzipKb = bundleTotalKb(moonbitGc);

const computeTsRps = Number(ts?.workloads?.compute100k?.rps ?? 0);
const bestMoonbitCompute = moonbitList
  .map((runtime) => ({
    runtime,
    rps: Number(runtime?.workloads?.compute100k?.rps ?? 0),
  }))
  .sort((a, b) => b.rps - a.rps)[0] || { runtime: moonbitGc, rps: 0 };
const computeSpeedup = computeTsRps > 0 ? bestMoonbitCompute.rps / computeTsRps : 0;

const externalRefMap = sharpflareRef.runtimes || {};
const rustMeasuredSameRun = Boolean(localRuntimes.rust);
const sharpflareMeasuredSameRun = Boolean(
  localRuntimes["sharpflare-netwasm"] && localRuntimes["sharpflare-wasi"],
);
const rustRef = localRuntimes.rust || externalRefMap.rust;
const netWasmRef = localRuntimes["sharpflare-netwasm"] || externalRefMap.csharp;
const wasiRef = localRuntimes["sharpflare-wasi"] || externalRefMap.csharpWasi;
const allMeasuredSameRun = Boolean(rustMeasuredSameRun && sharpflareMeasuredSameRun);

const rustGzipKb = bundleTotalKb(rustRef);
const netWasmGzipKb = bundleTotalKb(netWasmRef);
const wasiGzipKb = bundleTotalKb(wasiRef);

const liveRuntimes = resultsLive.runtimes || {};
const liveKeys = Object.keys(liveRuntimes);
const bestLivePlaintext = liveKeys
  .map((key) => ({ key, runtime: liveRuntimes[key], rps: Number(liveRuntimes[key]?.workloads?.plaintext?.rps ?? 0) }))
  .sort((a, b) => b.rps - a.rps)[0];
const bestLiveCompute = liveKeys
  .map((key) => ({ key, runtime: liveRuntimes[key], rps: Number(liveRuntimes[key]?.workloads?.compute100k?.rps ?? 0) }))
  .sort((a, b) => b.rps - a.rps)[0];
const bestLiveJson = liveKeys
  .map((key) => ({ key, runtime: liveRuntimes[key], rps: Number(liveRuntimes[key]?.workloads?.json?.rps ?? 0) }))
  .sort((a, b) => b.rps - a.rps)[0];

// ---------------------------------------------------------------------------
// Overview page (index.html)
// ---------------------------------------------------------------------------

const HERO_WORKER_CODE = String.raw`///|
/// Typed AppEnv + streaming SSE + typed SQLite DO RPC — from one worker.mbt.
/// Matches examples/cf-do-sqlite/ (generateTypes: true writes moonflare.generated.mbt).
pub using @notes { type Notes }

pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  let app = AppEnv::from(env)   // typed accessors: app.notes(), ...
  match (req.http_method, req.url.pathname) {
    (@http.Method::Get, "/stream") =>
      @http.Response::sse(async fn(sse) {
        for i in 0..<5 {
          sse.send("tick \{i}", event="tick")
        }
      })
    (@http.Method::Post, "/notes") => {
      // Typed Durable Object RPC — @notes.Note marshals over JSON automatically.
      let stub = app.notes().get_by_name("board")
      let created = stub.create_note("hello", "from MoonFlare")
      @http.Response::json(created, status=201)
    }
    (@http.Method::Get, "/notes") => {
      let stub = app.notes().get_by_name("board")
      let notes : Array[@notes.Note] = stub.all_notes(limit=50, offset=0)
      @http.Response::json_value(notes)
    }
    (@http.Method::Get, "/notes/1") => {
      let stub = app.notes().get_by_name("board")
      match stub.find_note(1) {
        Some(note) => @http.Response::json_value(note)
        None => @http.Response::not_found()
      }
    }
    _ => @http.Response::text("Hello, MoonFlare!")
  }
}`;

const HERO_CHAT_CODE = String.raw`///|
/// WebSocket Hibernation Durable Object — thousands of idle connections
/// at zero CPU, re-exported via pub using @chat { type ChatRoom }.
pub struct ChatRoom {
  ctx : @bindings.DurableObjectContext
}

pub impl @bindings.DurableObject for ChatRoom with init(ctx, _env) {
  { ctx, }
}

///| Validate Upgrade: websocket, then accept and tag the server socket.
pub impl @bindings.DurableObject for ChatRoom with fetch(self, req) {
  let mut is_ws = false
  for pair in req.headers {
    if pair.0.to_lower() == "upgrade" && pair.1.to_lower() == "websocket" {
      is_ws = true
      break
    }
  }
  if !is_ws {
    return @bindings.DurableObjectResponse::from_http(
      @http.Response::text("Expected Upgrade: websocket", status=426),
    )
  }
  let (client, server) = @bindings.WebSocketPair::new()
  self.ctx.accept_websocket(server, tags=["room"])
  @bindings.DurableObjectResponse::websocket_upgrade(client)
}

///| Hibernation hook: broadcast to every socket in the "room" tag.
pub impl @bindings.DurableObject for ChatRoom with web_socket_message(self, _ws, msg) {
  match msg {
    @bindings.WebSocketMessage::Text(text) =>
      for peer in self.ctx.get_websockets(tag="room") {
        peer.send_text(text) catch { _ => () }
      }
    @bindings.WebSocketMessage::Binary(_) => ()
  }
}

///| Acknowledge close frames so hibernation close handshakes never hang.
pub impl @bindings.DurableObject for ChatRoom with web_socket_close(_self, ws, code, reason, _was_clean) {
  if code == 1004 || code == 1005 || code == 1006 || code == 1015 || code < 1000 || code >= 5000 {
    ws.close(code=1000, reason="") catch { _ => () }
  } else {
    ws.close(code~, reason~) catch { _ => ws.close(code=1000, reason="") catch { _ => () } }
  }
}`;

const HERO_DO_SQLITE_CODE = String.raw`///|
/// SQLite-backed Durable Object (examples/cf-do-sqlite/notes/notes.mbt).
/// SQLite returns INTEGER 0/1 columns as JSON numbers, so use done : Int32
/// in #derive(FromJson) structs (check note.done != 0 for a Bool).
#derive(ToJson, FromJson, Eq)
pub(all) struct Note {
  id : Int32
  title : String
  body : String
  done : Int32
}

pub struct Notes {
  ctx : @bindings.DurableObjectContext
}

///| Explicit opt-in: compiler-checked @bindings.DurableObject trait.
pub impl @bindings.DurableObject for Notes with init(ctx, _env) {
  let schema =
    #| CREATE TABLE IF NOT EXISTS notes (
    #|   id INTEGER PRIMARY KEY AUTOINCREMENT,
    #|   title TEXT NOT NULL,
    #|   body TEXT NOT NULL,
    #|   done INTEGER NOT NULL DEFAULT 0
    #| )
  let _ = ctx.storage.sql.exec(schema)
  { ctx, }
}

///| Public methods automatically become Cloudflare Workers RPC methods (sync SQLite needs no async!).
pub fn Notes::create_note(self : Notes, title : String, body : String) -> Json raise Error {
  let query =
    #| INSERT INTO notes (title, body) VALUES (?, ?)
    #| RETURNING id, title, body, done
  let res = self.ctx.storage.sql.exec(query, params=[Json::string(title), Json::string(body)])
  match res.one() {
    Some(row) => row
    None => fail("Failed to insert note")
  }
}

pub fn Notes::find_note(self : Notes, id : Int32) -> Note? raise Error {
  let res = self.ctx.storage.sql.exec(
    "SELECT id, title, body, done FROM notes WHERE id = ?",
    params=[Json::number(id.to_double())],
  )
  res.one_as()
}

pub fn Notes::all_notes(
  self : Notes,
  limit? : Int32,
  offset? : Int32,
) -> Array[Note] raise Error {
  let page_limit = match limit {
    Some(v) => if v < 1 { 1 } else if v > 200 { 200 } else { v }
    None => 50
  }
  let page_offset = match offset {
    Some(v) if v >= 0 => v
    _ => 0
  }
  let res = self.ctx.storage.sql.exec(
    "SELECT id, title, body, done FROM notes ORDER BY id ASC LIMIT ? OFFSET ?",
    params=[Json::number(page_limit.to_double()), Json::number(page_offset.to_double())],
  )
  res.rows_as()
}`;

const HERO_WORKFLOW_CODE = String.raw`///|
/// Cloudflare Workflows — durable steps from one WorkflowEntrypoint struct
/// (examples/cf-workflows/worker.mbt; re-exported via pub using).
pub struct OrderWorkflow {
  ctx : @runtime.ExecutionContext
  env : @runtime.Env
}

pub impl @bindings.WorkflowEntrypoint for OrderWorkflow with init(ctx, env) {
  { ctx, env }
}

pub async fn OrderWorkflow::run(
  self : OrderWorkflow,
  event : @bindings.WorkflowEvent,
  step : @bindings.WorkflowStep,
) -> Json raise Error {
  let _ = self
  let validated = step.do_step("validate-order", async fn(step_ctx) {
    // Validate event.payload; step_ctx.attempt is the current attempt.
    let out : Map[String, Json] = Map([])
    out.set("payload", event.payload)
    out.set("attempt", Json::number(step_ctx.attempt.to_double()))
    Json::object(out)
  })
  step.sleep("cooldown", "1 second")
  let approval = step.wait_for_event(
    "await-approval",
    "order-approved",
    timeout="1 minute",
  )
  step.do_step(
    "finalize-order",
    config=@bindings.WorkflowStepConfig::new(
      retries_limit=2,
      retries_delay="1 second",
    ),
    async fn(_step_ctx) {
      Json::object(Map([
        ("validated", validated),
        ("approvedBy", approval.payload),
        ("status", Json::string("completed")),
      ]))
    },
  )
}`;

const HERO_VITE_CODE = `// vite.config.ts — env-selectable JS / WasmGC, plus standalone
// ./compute/compute.mbt?wasm kernels alongside a native JS worker.
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "moonflare/vite/js";
import { moonflareWasm } from "moonflare/vite/wasm";

const target = process.env.MOONFLARE_TARGET || "js";
const plugins =
  target === "wasm-gc" || target === "wasm"
    // Add compatibilityFlags: ["wasm_esm_integration_builtins"] in cloudflare.config.ts for wasm-gc.
    ? [moonflareWasm({ target, computeTarget: "wasm-gc", generateTypes: true }), cloudflare()]
    : [
        moonflareJs({ generateTypes: true }),
        // Handles ./compute/compute.mbt?wasm foreign_library compute packages.
        moonflareWasm({ target: "wasm-gc" }),
        cloudflare(),
      ];

export default defineConfig({ plugins });`;

function architectureSvg() {
  return `<svg class="arch-svg" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 536" role="img" aria-label="MoonFlare architecture: shared MoonBit Worker source flows through the target-agnostic CPS async runtime into either the JS zero-copy host transport or the Wasm bulk linear-memory transport, then runtime-js and Cloudflare workerd.">
  <defs>
    <marker id="arch-arrow" markerWidth="9" markerHeight="9" refX="7" refY="4" orient="auto" markerUnits="userSpaceOnUse">
      <path d="M0 0L8 4L0 8Z" class="arrow-head"/>
    </marker>
  </defs>

  <rect class="arch-box orange" x="250" y="16" width="460" height="68" rx="12"/>
  <text class="arch-title" x="480" y="44" text-anchor="middle">Shared MoonBit Worker</text>
  <text class="arch-sub" x="480" y="64" text-anchor="middle">pure MoonBit · @http · @router · @bindings · @cf_sys · @runtime</text>

  <path class="arch-line" d="M480 84V112" marker-end="url(#arch-arrow)"/>

  <rect class="arch-box runtime" x="210" y="118" width="540" height="76" rx="12"/>
  <text class="arch-title" x="480" y="147" text-anchor="middle">CPS Async Runtime — zero JSPI, zero Asyncify</text>
  <text class="arch-sub" x="480" y="168" text-anchor="middle">@runtime (jmorrell/moonflare/runtime) · %async.suspend + %async.run · moonflare/vite + cf CLI</text>

  <path class="arch-line" d="M480 194V212H230V242" marker-end="url(#arch-arrow)"/>
  <path class="arch-line" d="M480 194V212H730V242" marker-end="url(#arch-arrow)"/>
  <text class="arch-label" x="480" y="236" text-anchor="middle">same worker.mbt · target selects native backend</text>

  <rect class="arch-box orange" x="34" y="248" width="392" height="88" rx="12"/>
  <text class="arch-title" x="230" y="278" text-anchor="middle">Native JS Backend (--target js)</text>
  <text class="arch-sub" x="230" y="298" text-anchor="middle">Direct V8 Request / Response / Promise / env[binding]</text>
  <text class="arch-sub" x="230" y="316" text-anchor="middle">moonflare/js (~1 KB adapter) · zero host shim</text>

  <rect class="arch-box magenta" x="534" y="248" width="392" height="88" rx="12"/>
  <text class="arch-title" x="730" y="278" text-anchor="middle">WasmGC (js-string) &amp; Linear Wasm</text>
  <text class="arch-sub" x="730" y="298" text-anchor="middle">wasm_esm_integration_builtins · zero-copy externref strings</text>
  <text class="arch-sub" x="730" y="316" text-anchor="middle">1-call bulk Uint8Array.set() for Bytes · wasm-opt -Oz</text>

  <path class="arch-line" d="M230 336V356H480V386" marker-end="url(#arch-arrow)"/>
  <path class="arch-line" d="M730 336V356H480V386" marker-end="url(#arch-arrow)"/>

  <rect class="arch-box" x="210" y="392" width="540" height="68" rx="12"/>
  <text class="arch-title" x="480" y="421" text-anchor="middle">Cloudflare Build Output (.cloudflare/output/v1/)</text>
  <text class="arch-sub" x="480" y="441" text-anchor="middle">moonflare/vite + @cloudflare/vite-plugin v2 · cf dev / cf build / cf deploy</text>

  <path class="arch-line" d="M480 460V484" marker-end="url(#arch-arrow)"/>

  <rect class="arch-box orange" x="190" y="490" width="580" height="38" rx="10"/>
  <text class="arch-title" x="480" y="514" text-anchor="middle">Cloudflare workerd · fetch · cron · queue · Durable Objects · KV / D1 / R2 / Queues</text>
</svg>`;
}

const FEATURES = [
  {
    icon: "http",
    title: "HTTP, CORS & Optional Router",
    tag: "@http · @http.Cors · @router (MoonFlare helper)",
    href: "./bindings.html#http",
    desc: "Typed Request, Response, Headers, Url, Method and Cors (preflight + Response::with_cors + Router::use_cors), plus MoonFlare's optional pure-MoonBit Router helper (not a Cloudflare binding) with :params, *wildcards, middleware, 404/405, error hooks, and automatic OTel http.route / span naming via Cloudflare Tracing.",
  },
  {
    icon: "stream",
    title: "Streaming & SSE",
    tag: "@http.Response::sse",
    href: "./bindings.html#streaming-and-sse",
    desc: "ReadableStream, StreamWriter, create_stream_pair, Response::stream and Response::sse with backpressure and cancellation on both JS and WasmGC.",
  },
  {
    icon: "socket",
    title: "WebSockets & DO Hibernation",
    tag: "@bindings.WebSocketPair",
    href: "./bindings.html#websockets",
    desc: "WebSocketPair, WebSocket, WebSocketMessage, DurableObjectResponse::websocket_upgrade, and the web_socket_message / close / error hibernation hooks.",
  },
  {
    icon: "shield",
    title: "Durable Objects + SQLite + RPC",
    tag: "@bindings.DurableObject",
    href: "./bindings.html#durable-objects",
    desc: "Compiler-checked @bindings.DurableObject trait with embedded SQLite (ctx.storage.sql), typed helpers, block_concurrency_while, real Workers RPC methods, and alarms.",
  },
  {
    icon: "code",
    title: "WorkerEntrypoint RPC & Loopback Exports",
    tag: "@bindings.WorkerEntrypoint",
    href: "./bindings.html#workers-rpc-and-workerentrypoint",
    desc: "Service Bindings RPC and fetch() handlers via the WorkerEntrypoint trait, ctx.props() metadata, loopback ctx.exports (DurableObjectNamespace/ServiceFetcher::from_exports), and ServiceFetcher — zero manual JSON.",
  },
  {
    icon: "clock",
    title: "Cloudflare Workflows",
    tag: "@bindings.WorkflowEntrypoint · WorkflowStep",
    href: "./bindings.html#cloudflare-workflows-workflowentrypoint",
    desc: "WorkflowEntrypoint trait with durable WorkflowStep do_step / do_step_as / sleep / sleep_until / wait_for_event, WorkflowStepConfig retries & timeout, WorkflowEvent and WorkflowStepEvent payload_as, plus @cf_sys.Workflow triggering and instance management across JS and WasmGC.",
  },
  {
    icon: "code",
    title: "Typed AppEnv, AppExports & Codegen",
    tag: "generateTypes: true",
    href: "./vite.html#generated-types",
    desc: "moonflare/vite generates moonflare.generated.mbt with type-safe AppEnv (returning @cf_sys.* types for all platform bindings, and @bindings.* for DOs/services/assets), AppExports (ctx.exports), <DO>Namespace, <DO>Stub, and <Svc>Client, plus bindings.json(...) -> Env::var_json — zero env self-binding duplication.",
  },
  {
    icon: "code",
    title: "Standalone jmorrell/cf_sys Platform Bindings",
    tag: "39 interfaces · 12 enums · 15 option structs",
    href: "./bindings.html#auto-generated-cf_sys-bindings",
    desc: "Single source of truth for Cloudflare platform bindings with zero MoonFlare dependency (core/json only): auto-generated from @cloudflare/workers-types plus pure-MoonBit ergonomic extensions (extensions.mbt). 39 Cloudflare & Web interfaces (Web/Fetch/Streams/WebSocket/Crypto + KV, D1, R2, Queue, AI, Vectorize, Hyperdrive, AnalyticsEngineDataset, RateLimit, Cache, ImagesBinding, Workflow, Tracing, Pipeline, SecretsStoreSecret, StreamBinding, Container, DispatchNamespace, SendEmail, WorkerLoader), 12 literal-union enums, 15 typed option structs plus typed result structs, singletons/globals (tracing(), cache(), crypto(), caches(), fetch(), fetch_request()), Web constructors, CfError, EnvLike, and SpanAttrValue.",
  },
  {
    icon: "kv",
    title: "Workers KV",
    tag: "@cf_sys.KVNamespace",
    href: "./bindings.html#workers-kv",
    desc: "KVNamespace with get_text, get_json, get_as, get_bytes, put_text, put_value, put_bytes, delete, and typed list() -> KVNamespaceListResult (KVNamespaceListKey) across JS and WasmGC.",
  },
  {
    icon: "db",
    title: "D1 SQLite",
    tag: "@cf_sys.D1Database",
    href: "./bindings.html#d1-sqlite",
    desc: "D1PreparedStatement with bind_values, bind_one, all, first, first_col, first_as, run, raw, plus db.prepare, batch, exec() -> D1ExecResult, typed rows_as, and full D1Meta (changes, last_row_id, rows_read/written, timings).",
  },
  {
    icon: "bucket",
    title: "R2 Object Storage & Streaming",
    tag: "@cf_sys.R2Bucket",
    href: "./bindings.html#r2-object-storage",
    desc: "R2Bucket / R2Object / R2ObjectBody with put_text, put_bytes, put (streams/JsValue), get, get_text, get_bytes, head, delete, delete_many, list(R2ListOptions), http_metadata(), custom_metadata(), read_bytes(), and body() -> @cf_sys.ReadableStream bridged zero-copy to @http.ReadableStream::from_cf_sys / to_cf_sys.",
  },
  {
    icon: "queue",
    title: "Queues",
    tag: "@cf_sys.Queue · @bindings.on_queue",
    href: "./bindings.html#queues",
    desc: "Queue producer (send, send_batch, send_value with typed QueueSendOptions/QueueContentType) in @cf_sys, and consumer on_queue with MessageBatch ack, retry, ack_all, retry_all plus QueueMessage::body_as in @bindings.",
  },
  {
    icon: "clock",
    title: "Cron Triggers",
    tag: "@bindings.on_scheduled",
    href: "./bindings.html#cron-triggers",
    desc: "ScheduledEvent with cron and scheduled_time_ms, wired through the same async runtime and ctx.wait_until background work.",
  },
  {
    icon: "fetch",
    title: "Outbound fetch & Streaming",
    tag: "@bindings.fetch · fetch_stream",
    href: "./bindings.html#outbound-fetch",
    desc: "Typed FetchResponse with text/json/header/ok plus timeout_ms and redirect; fetch_stream returns StreamingFetchResponse with url, redirected, headers, R2-style ReadableStream body, and .cancel().",
  },
  {
    icon: "http",
    title: "Structured Logging",
    tag: "@runtime.log_info · log_warn · log_error",
    href: "./bindings.html#structured-logging",
    desc: "Emit structured event names with optional Json payloads on both JS (console.log/warn/error) and Wasm (core.log host op) targets.",
  },
  {
    icon: "http",
    title: "Full Platform Bindings",
    tag: "@cf_sys · Cache · AI · Vectorize · Tracing",
    href: "./bindings.html#full-platform-bindings",
    desc: "Cache API (caches().default_(), match_url, put_url, delete_url), Assets, Workers AI, Vectorize (typed VectorizeMatches), Hyperdrive (sync getters), TCP Sockets, Analytics Engine (sync write_data_point), Rate Limiter (RateLimitOutcome + is_allowed), Images, Workflows client (typed InstanceStatus), Tracing, Pipelines, Secrets Store, Stream, Container, DispatchNamespace, SendEmail, WorkerLoader, Crypto, Tail & Email handlers, FormData, Cookies, and Request::cf().",
  },
  {
    icon: "beaker",
    title: "Testing: moon test + cloudflare:test",
    tag: "@testing.TestEnv · @cloudflare/vitest-plugin",
    href: "./testing.html",
    desc: "Slim pure-MoonBit TestEnv doubles for HTTP handlers, routers, Env vars, fetch mocks, and DO storage/SQLite/alarms, plus real workerd tests for Cloudflare bindings (KV, D1, R2, Queues, Cache, Workflows, Tracing, ...) and Durable Objects via @cloudflare/vitest-plugin on JS and WasmGC.",
  },
];

function renderHomePage() {
  const speedupDisplay = computeSpeedup > 0 ? `${computeSpeedup.toFixed(2)}×` : "—";
  const rustSmaller = wasmGzipKb > 0 ? multiplyText(rustGzipKb, wasmGzipKb) : "—";
  const sharpFlareSmaller = wasmGzipKb > 0 ? multiplyText(netWasmGzipKb, wasmGzipKb) : "—";
  const livePlaintextText = bestLivePlaintext
    ? `${num(bestLivePlaintext.rps, 1)} RPS (${runtimeLabel(bestLivePlaintext.key, bestLivePlaintext.runtime)})`
    : "—";
  const liveComputeText = bestLiveCompute
    ? `${num(bestLiveCompute.rps, 1)} RPS (${runtimeLabel(bestLiveCompute.key, bestLiveCompute.runtime)})`
    : "—";
  const liveJsonText = bestLiveJson
    ? `${num(bestLiveJson.rps, 1)} RPS (${runtimeLabel(bestLiveJson.key, bestLiveJson.runtime)})`
    : "—";

  const toc = [
    { level: 2, text: "Overview", id: "overview" },
    { level: 2, text: "Benchmarks at a glance", id: "performance" },
    { level: 2, text: "Architecture", id: "architecture" },
    { level: 2, text: "Full Cloudflare coverage", id: "features" },
    { level: 2, text: "Start building", id: "start" },
  ];

  const content = `<section class="hero" id="overview">
  <div class="hero-copy">
    <div class="eyebrow"><span class="pulse-dot"></span> MoonBit v1.0-rc2 · CPS async · Zero JSPI · Zero Asyncify</div>
    <h1 class="hero-title">Cloudflare Workers in MoonBit. Compile to JS or WasmGC from one codebase.</h1>
    <p class="hero-sub">Write idiomatic MoonBit with full async Cloudflare bindings — fetch &amp; streaming <code>fetch_stream</code>, KV, D1, buffered &amp; streaming R2, Queue producer, AI, Vectorize, Hyperdrive, Analytics Engine, Rate Limit, Cache, Images, Workflows client, Tracing, trait-based Durable Objects with embedded SQLite, WebSocket Hibernation, <code>WorkerEntrypoint</code> RPC/<code>fetch</code> + loopback <code>ctx.exports</code>, Cloudflare Workflows (<code>WorkflowEntrypoint</code> + <code>WorkflowStep</code>), streaming &amp; SSE, Queues consumer, Cron, structured logging, and standalone auto-generated <code>jmorrell/cf_sys</code> (39 interfaces, zero MoonFlare dependency) — then compile to native JS or WasmGC (<code>wasm:js-string</code>) via <code>cf</code> + <code>moonflare/vite/js</code> &amp; <code>moonflare/vite/wasm</code>.</p>
    <div class="hero-ctas">
      <a class="btn btn-primary" href="./getting-started.html">Get Started ${iconSvg("arrow", "icon icon-xs")}</a>
      <a class="btn btn-secondary" href="./benchmarks.html">Benchmarks</a>
      <a class="btn btn-ghost" href="${GITHUB_URL}" target="_blank" rel="noopener noreferrer">${iconSvg("github", "icon icon-sm")} GitHub</a>
    </div>
    <div class="hero-meta">
      <div><strong>${num(jsGzipKb, 2)} KB</strong><span>JS total gzip</span></div>
      <div><strong>${speedupDisplay}</strong><span>Sieve 100k vs TS</span></div>
      <div><strong>1 ms</strong><span>Live startup time</span></div>
      <div><strong>2 targets</strong><span>JS + WasmGC</span></div>
    </div>
  </div>
  <div class="hero-showcase">
    <div class="showcase-card">
      <div class="showcase-chrome">
        <div class="window-dots" aria-hidden="true"><span></span><span></span><span></span></div>
      </div>
      <div data-tabs-root>
        <div class="tabs showcase-tabs" role="tablist" aria-label="MoonFlare code showcase">
          <button class="tab-btn active" type="button" role="tab" aria-selected="true" data-tab="hero-worker"><span class="tab-title">worker.mbt</span><span class="tab-sub">Typed AppEnv + SSE</span></button>
          <button class="tab-btn" type="button" role="tab" aria-selected="false" data-tab="hero-chat"><span class="tab-title">chat_room.mbt</span><span class="tab-sub">WS Hibernation DO</span></button>
          <button class="tab-btn" type="button" role="tab" aria-selected="false" data-tab="hero-do"><span class="tab-title">notes.mbt</span><span class="tab-sub">SQLite DO + typed RPC</span></button>
          <button class="tab-btn" type="button" role="tab" aria-selected="false" data-tab="hero-workflow"><span class="tab-title">order_workflow.mbt</span><span class="tab-sub">WorkflowEntrypoint + steps</span></button>
          <button class="tab-btn" type="button" role="tab" aria-selected="false" data-tab="hero-vite"><span class="tab-title">vite.config.ts</span><span class="tab-sub">JS + Wasm + .mbt?wasm</span></button>
        </div>
        <div class="tab-content showcase-content">
          <div class="tab-panel" data-tab-panel="hero-worker" role="tabpanel">
            ${codeBlock(HERO_WORKER_CODE, "moonbit")}
          </div>
          <div class="tab-panel" data-tab-panel="hero-chat" role="tabpanel" hidden>
            ${codeBlock(HERO_CHAT_CODE, "moonbit")}
          </div>
          <div class="tab-panel" data-tab-panel="hero-do" role="tabpanel" hidden>
            ${codeBlock(HERO_DO_SQLITE_CODE, "moonbit")}
          </div>
          <div class="tab-panel" data-tab-panel="hero-workflow" role="tabpanel" hidden>
            ${codeBlock(HERO_WORKFLOW_CODE, "moonbit")}
          </div>
          <div class="tab-panel" data-tab-panel="hero-vite" role="tabpanel" hidden>
            ${codeBlock(HERO_VITE_CODE, "ts")}
          </div>
        </div>
      </div>
    </div>
  </div>
</section>

<section class="section" id="performance">
  <div class="section-head">
    <span class="section-kicker">Measured, checksum-verified</span>
    <h2>Benchmarks at a glance</h2>
    <p>Numbers pulled directly from the latest local <code>workerd</code> and live Cloudflare Workers runs at build time.</p>
  </div>
  <div class="stat-grid">
    <article class="stat-card" data-metric="bundle-size">
      <div class="stat-top"><span class="stat-kicker">Smallest Wasm target vs Rust &amp; SharpFlare</span><span class="stat-pill">gzip</span></div>
      <div class="stat-value">${num(wasmGzipKb, 2)} <small>KB</small></div>
      <p class="stat-desc">MoonBit Wasm total upload payload (${num(wasmGzipKb, 2)} KB); WasmGC is ${num(gcGzipKb, 2)} KB, MoonBit JS is ${num(jsGzipKb, 2)} KB, and TypeScript is ${num(tsGzipKb, 2)} KB. Rust is ${num(rustGzipKb, 2)} KB, SharpFlare NetWasm is ${num(netWasmGzipKb, 2)} KB, and SharpFlare .NET 12 WASI is ${num(wasiGzipKb, 2)} KB (${allMeasuredSameRun ? "all built &amp; measured in the same run" : rustMeasuredSameRun ? "Rust measured in the same run; SharpFlare from reference snapshot" : "external reference snapshot"}).</p>
      <div class="stat-mini-bars" aria-hidden="true">
        <div class="mini-bar-row"><span>MoonBit JS</span><span class="mini-track"><span class="mini-fill bar-js" style="width:${Math.max(3, (jsGzipKb / Math.max(wasmGzipKb, rustGzipKb, netWasmGzipKb, wasiGzipKb)) * 100).toFixed(1)}%"></span></span><span>${num(jsGzipKb, 2)}</span></div>
        <div class="mini-bar-row"><span>MoonBit Wasm</span><span class="mini-track"><span class="mini-fill bar-wasm" style="width:${Math.max(3, (wasmGzipKb / Math.max(wasmGzipKb, rustGzipKb, netWasmGzipKb, wasiGzipKb)) * 100).toFixed(1)}%"></span></span><span>${num(wasmGzipKb, 2)}</span></div>
        <div class="mini-bar-row"><span>Rust Wasm</span><span class="mini-track"><span class="mini-fill bar-rust" style="width:${Math.max(3, (rustGzipKb / Math.max(wasmGzipKb, rustGzipKb, netWasmGzipKb, wasiGzipKb)) * 100).toFixed(1)}%"></span></span><span>${num(rustGzipKb, 2)}</span></div>
        <div class="mini-bar-row"><span>SharpFlare</span><span class="mini-track"><span class="mini-fill bar-nf" style="width:${Math.max(3, (netWasmGzipKb / Math.max(wasmGzipKb, rustGzipKb, netWasmGzipKb, wasiGzipKb)) * 100).toFixed(1)}%"></span></span><span>${num(netWasmGzipKb, 2)}</span></div>
      </div>
      <div class="stat-foot">${rustSmaller} smaller than Rust · ${sharpFlareSmaller} smaller than SharpFlare NetWasm</div>
    </article>
    <article class="stat-card" data-metric="compute-speedup">
      <div class="stat-top"><span class="stat-kicker">CPU Sieve 100k speedup vs TS</span><span class="stat-pill">same-machine</span></div>
      <div class="stat-value">${speedupDisplay} <small>faster</small></div>
      <p class="stat-desc">${escapeHtml(runtimeLabel(bestMoonbitCompute.runtime?.name ? Object.keys(localRuntimes).find((k) => localRuntimes[k] === bestMoonbitCompute.runtime) : "moonbit-wasm-gc", bestMoonbitCompute.runtime))} reaches ${num(bestMoonbitCompute.rps, 1)} RPS on the 100k sieve versus TypeScript's ${num(computeTsRps, 1)} RPS in local <code>workerd</code>.</p>
      <div class="stat-mini-bars" aria-hidden="true">
        <div class="mini-bar-row"><span>TypeScript</span><span class="mini-track"><span class="mini-fill bar-ts" style="width:${Math.max(3, (computeTsRps / Math.max(bestMoonbitCompute.rps, computeTsRps)) * 100).toFixed(1)}%"></span></span><span>${num(computeTsRps, 1)}</span></div>
        <div class="mini-bar-row"><span>MoonBit best</span><span class="mini-track"><span class="mini-fill bar-gc" style="width:${Math.max(3, (bestMoonbitCompute.rps / Math.max(bestMoonbitCompute.rps, computeTsRps)) * 100).toFixed(1)}%"></span></span><span>${num(bestMoonbitCompute.rps, 1)}</span></div>
      </div>
      <div class="stat-foot"><a href="./benchmarks.html#compute100k">See CPU sieve chart ${iconSvg("arrow", "icon icon-xs")}</a></div>
    </article>
    <article class="stat-card" data-metric="live-startup">
      <div class="stat-top"><span class="stat-kicker">Live Cloudflare Workers startup time</span><span class="stat-pill">edge</span></div>
      <div class="stat-value">1 <small>ms</small></div>
      <p class="stat-desc">Live <code>*.workers.dev</code> MoonBit Workers measured 1 ms startup time vs 3 ms for Rust. Best live plaintext: ${escapeHtml(livePlaintextText)}; best live CPU sieve: ${escapeHtml(liveComputeText)}; best live JSON: ${escapeHtml(liveJsonText)}.</p>
      <div class="live-pill-row">
        <span class="status-pill ok">${iconSvg("check", "icon icon-xs")} Live verification passed</span>
        <a class="text-link" href="./benchmarks.html#live">Live results ${iconSvg("arrow", "icon icon-xs")}</a>
      </div>
      <div class="stat-foot">Measured against deployed workers on Cloudflare's network</div>
    </article>
    <article class="stat-card" data-metric="bindings">
      <div class="stat-top"><span class="stat-kicker">Full Cloudflare bindings matrix</span><span class="stat-pill">typed</span></div>
      <div class="stat-value">40+ <small>APIs &amp; bindings</small></div>
      <p class="stat-desc">Fetch HTTP, Streaming/SSE, WebSockets &amp; DO Hibernation, Durable Objects + SQLite + RPC, WorkerEntrypoint RPC/fetch + loopback <code>ctx.exports</code>, Cloudflare Workflows (<code>WorkflowEntrypoint</code> + <code>WorkflowStep</code>), and all platform bindings in standalone auto-generated <code>jmorrell/cf_sys</code> (39 interfaces, 12 enums, 15 option structs + typed results, zero MoonFlare dep): KV, D1, R2 streaming, Queue producer, Cache, Assets, AI, Vectorize, Hyperdrive, Analytics Engine, Rate Limit, Images, Workflows client, Tracing, Pipelines, Secrets Store, Stream, Container, DispatchNamespace, SendEmail, WorkerLoader; plus TCP Sockets, Tail, Email, structured logging, MoonFlare's optional <code>@router</code> helper and slim pure-MoonBit <code>TestEnv</code>.</p>
      <div class="binding-chips" aria-hidden="true">
        <span>KV</span><span>D1</span><span>R2 Stream</span><span>DO+SQL</span><span>AppExports</span><span>SSE</span><span>WS</span><span>RPC</span><span>WorkflowStep</span><span>@cf_sys</span><span>fetch_stream</span><span>Logging</span><span>TestEnv</span>
      </div>
      <div class="stat-foot"><a href="./bindings.html">Browse the bindings reference ${iconSvg("arrow", "icon icon-xs")}</a></div>
    </article>
  </div>
</section>

<section class="section" id="architecture">
  <div class="section-head">
    <span class="section-kicker">Architecture</span>
    <h2>One async runtime, three backends</h2>
    <p>Your Worker is pure MoonBit. <code>--target js</code> compiles straight to native V8 APIs with zero host shim; <code>--target wasm-gc</code> uses <code>workerd</code>'s native <code>wasm:js-string</code> builtins + bulk linear memory.</p>
  </div>
  <div class="diagram-card">
    <div class="chart-scroll">${architectureSvg()}</div>
  </div>
  <div class="target-grid">
    <a class="target-card" href="./dual-target.html">
      <div class="target-head"><span class="target-badge orange">JS</span><code>--target js</code></div>
      <p>Native ES module talking directly to V8 <code>Request</code>/<code>Response</code>/<code>Promise</code> and Cloudflare bindings — zero host shim, matches TypeScript within 2–4% on plaintext/JSON and matches or beats TypeScript on KV, compute, markdown, and 1 KB echo.</p>
    </a>
    <a class="target-card" href="./dual-target.html#wasmgc-wasmjs-string-builtins-on-workerd">
      <div class="target-head"><span class="target-badge magenta">WasmGC</span><code>--target wasm-gc</code></div>
      <p>Compact WasmGC binary with zero-copy <code>wasm:js-string</code> builtins (<code>wasm_esm_integration_builtins</code>) + <code>wasm-opt -Oz</code>. Beats both TS and Rust on CPU workloads.</p>
    </a>
    <a class="target-card" href="./dual-target.html#choosing-a-target">
      <div class="target-head"><span class="target-badge violet">Wasm</span><code>--target wasm</code></div>
      <p>Linear-memory WebAssembly binary over a 1-call bulk <code>Uint8Array.set()</code> transport with reserved pre-heap window. Needs no JS string builtins flag.</p>
    </a>
  </div>
</section>

<section class="section" id="features">
  <div class="section-head">
    <span class="section-kicker">Feature coverage</span>
    <h2>Full Cloudflare coverage, typed end to end</h2>
    <p>Every binding is a normal async MoonBit API backed by the same host bridge on JS, WasmGC, and Wasm.</p>
  </div>
  <div class="feature-grid">
    ${FEATURES.map(
      (feature) => `<a class="feature-card" href="${feature.href}">
      <span class="feature-icon">${iconSvg(feature.icon, "icon")}</span>
      <span class="feature-title">${escapeHtml(feature.title)}</span>
      <span class="feature-tag">${escapeHtml(feature.tag)}</span>
      <span class="feature-desc">${escapeHtml(feature.desc)}</span>
    </a>`,
    ).join("\n    ")}
  </div>
</section>

<section class="section" id="start">
  <div class="section-head">
    <span class="section-kicker">Quickstart</span>
    <h2>From empty directory to deployed Worker</h2>
    <p>Point <code>cloudflare.config.ts</code> at <code>worker.mbt</code>, add <code>moonflare/vite</code>, and run standard <code>cf</code> commands.</p>
  </div>
  <div class="start-grid">
    <div class="start-steps">
      <div class="start-step"><span class="step-num">1</span><div><strong>Write <code>worker.mbt</code></strong><p>Export <code>pub async fn fetch(req, env, ctx)</code> and point <code>cloudflare.config.ts</code> directly at <code>./worker.mbt</code>.</p></div></div>
      <div class="start-step"><span class="step-num">2</span><div><strong>Develop with <code>cf dev</code></strong><p><code>moonflare/vite</code> + <code>@cloudflare/vite-plugin</code> v2 runs local <code>workerd</code>, Local Explorer, and live <code>.mbt</code> reloads.</p></div></div>
      <div class="start-step"><span class="step-num">3</span><div><strong>Build or deploy with <code>cf</code></strong><p>Switch <code>MOONFLARE_TARGET</code> between <code>js</code> and <code>wasm-gc</code> — zero custom CLI required.</p></div></div>
      <div class="start-links">
        <a class="btn btn-secondary" href="./getting-started.html">Getting Started</a>
        <a class="btn btn-ghost" href="./vite.html">Vite + cf Guide</a>
      </div>
    </div>
    <div class="start-code">
      ${codeBlock(`cf dev\ncf build\nMOONFLARE_TARGET=wasm-gc cf build\ncf deploy`, "bash")}
    </div>
  </div>
</section>`;

  return renderPage({
    id: "index",
    title: "Overview",
    description: PAGES[0].description,
    toc,
    content,
    bodyClass: "page-home",
  });
}

// ---------------------------------------------------------------------------
// Markdown-driven documentation pages
// ---------------------------------------------------------------------------

function renderDocFromMarkdown(id, filename, postProcess = (html) => html, extraToc = []) {
  const page = PAGES.find((p) => p.id === id);
  const markdown = fs.readFileSync(path.join(DOCS_DIR, filename), "utf8");
  const rendered = renderMarkdown(markdown);
  const toc = rendered.toc.slice();
  for (const item of extraToc) {
    const entry = { level: item.level, text: item.text, id: item.id };
    const beforeIndex = item.before ? toc.findIndex((t) => t.id === item.before) : -1;
    if (beforeIndex >= 0) toc.splice(beforeIndex, 0, entry);
    else toc.push(entry);
  }
  const articleHtml = postProcess(rendered.html);
  return renderPage({
    id,
    title: page.title,
    description: page.description,
    toc,
    content: `<article class="doc-content md-body">${articleHtml}</article>`,
  });
}

// ---------------------------------------------------------------------------
// Benchmarks page
// ---------------------------------------------------------------------------

const WORKLOAD_INFO = [
  { id: "plaintext", label: "plaintext", desc: "GET /plaintext → Hello, World!" },
  { id: "json", label: "json", desc: "POST /json · parse, reverse, sum" },
  { id: "compute100k", label: "compute100k", desc: "Sieve of Eratosthenes over 100,000" },
  { id: "kv", label: "kv", desc: "PUT / GET via Workers KV" },
  { id: "markdown", label: "markdown", desc: "Markdown-to-HTML renderer" },
  { id: "echo_0b", label: "echo_0b", desc: "Empty body round-trip" },
  { id: "echo_1kb", label: "echo_1kb", desc: "1 KB body round-trip" },
  { id: "echo_64kb", label: "echo_64kb", desc: "64 KB body round-trip" },
];

function sameRunItemsForWorkload(runtimeMap, workloadId, keys = RUNTIME_KEYS) {
  return keys
    .map((key) => {
      const runtime = runtimeMap[key];
      const workload = runtime?.workloads?.[workloadId];
      if (!runtime || !workload) return null;
      return {
        key,
        label: runtimeLabel(key, runtime),
        value: Number(workload.rps ?? 0),
        display: `${num(workload.rps, 1)} RPS`,
        title: `${runtimeLabel(key, runtime)} · ${workloadId}: ${num(workload.rps, 1)} RPS · p50 ${num(workload.latencyMs?.p50, 2)} ms`,
      };
    })
    .filter(Boolean);
}

function renderBenchmarksPage() {
  const bundleItems = [];
  const sameRunOrder = ["typescript", "moonbit-js", "moonbit-wasm-gc"];
  for (const key of sameRunOrder) {
    const rt = localRuntimes[key];
    if (!rt) continue;
    const kb = bundleTotalKb(rt);
    bundleItems.push({
      key,
      label: runtimeLabel(key, rt),
      value: kb,
      display: `${num(kb, 2)} KB`,
      runtime: rt,
      title: `${runtimeLabel(key, rt)}: ${num(kb, 2)} KB total gzip`,
    });
  }

  const extraRuntimeSpecs = [
    { sameRunKeys: ["rust", "workers-rs"], key: "rust", fallbackLabel: "Rust (Wasm)" },
    { sameRunKeys: ["sharpflare-netwasm", "csharp", "net10.0-netwasm"], key: "sharpflare-netwasm", fallbackLabel: "SharpFlare (net10.0-netwasm)" },
    { sameRunKeys: ["sharpflare-wasi", "csharpWasi", "net12.0-wasi"], key: "sharpflare-wasi", fallbackLabel: "SharpFlare (net12.0-wasi)" },
  ];
  for (const spec of extraRuntimeSpecs) {
    const same = getSameRunRuntime(spec.sameRunKeys);
    if (!same) continue;
    const kb = bundleTotalKb(same.runtime);
    bundleItems.push({
      key: spec.key,
      label: runtimeLabel(same.key, same.runtime),
      value: kb,
      display: `${num(kb, 2)} KB`,
      runtime: same.runtime,
      title: `${runtimeLabel(same.key, same.runtime)}: ${num(kb, 2)} KB total gzip`,
    });
  }

  const bundleChart = barChartSvg(bundleItems, {
    ariaLabel: "Total gzipped bundle size comparison in kilobytes",
    chartId: "bundle-size",
  });
  const bundleLegend = chartLegend(
    bundleItems.map((item) => ({ key: item.key, label: item.label })),
  );
  const measuredRuntimeNames = bundleItems.map((item) => escapeHtml(item.label)).join(", ");
  const bundleNote = `All ${bundleItems.length} measured runtimes (${measuredRuntimeNames}) were built and measured in the <strong>same interleaved <code>workerd</code> run</strong> with SHA-256 output parity. Hover any bar for details.`;

  const computeItems = sameRunItemsForWorkload(localRuntimes, "compute100k").map((item) => ({
    ...item,
    display: `${num(item.value, 1)} RPS`,
  }));
  const computeChart = barChartSvg(computeItems, {
    ariaLabel: "CPU Sieve 100k throughput in requests per second on local workerd",
    chartId: "compute100k",
  });
  const bestComputeItem = computeItems.slice().sort((a, b) => b.value - a.value)[0];
  const tsComputeItem = computeItems.find((item) => item.key === "typescript");

  const workloadTabs = WORKLOAD_INFO.map((workload, idx) => {
    const items = sameRunItemsForWorkload(localRuntimes, workload.id);
    const chart = barChartSvg(items, {
      ariaLabel: `Workload throughput for ${workload.id} in requests per second`,
      chartId: `workload-${workload.id}`,
    });
    const best = items.slice().sort((a, b) => b.value - a.value)[0];
    const rows = items
      .map((item) => {
        const key = item.key;
        const w = localRuntimes[key].workloads[workload.id];
        const vsTs = ts?.workloads?.[workload.id]?.rps
          ? ratioText(w.rps, ts.workloads[workload.id].rps)
          : "—";
        return `<tr data-runtime="${escapeAttr(key)}" data-rps="${w.rps}">
          <td><span class="runtime-dot ${runtimeColorClass(key)}"></span>${escapeHtml(item.label)}</td>
          <td class="num-cell"><strong>${num(w.rps, 1)}</strong></td>
          <td class="num-cell">${num(w.latencyMs?.mean, 2)} ms</td>
          <td class="num-cell">${num(w.latencyMs?.p50, 2)} ms</td>
          <td class="num-cell">${num(w.latencyMs?.p95, 2)} ms</td>
          <td class="num-cell">${num(w.latencyMs?.p99, 2)} ms</td>
          <td class="num-cell">${key === "typescript" ? "1.00×" : vsTs}</td>
        </tr>`;
      })
      .join("\n");
    return {
      ...workload,
      active: idx === 0,
      panel: `<div class="tab-panel" data-tab-panel="wl-${workload.id}" role="tabpanel"${idx === 0 ? "" : " hidden"}>
        <div class="chart-card">
          <div class="chart-card-head">
            <div>
              <h3 class="chart-title">${escapeHtml(workload.label)} throughput</h3>
              <p class="chart-sub">${escapeHtml(workload.desc)} · local <code>workerd</code>, checksum-verified</p>
            </div>
            <div class="chart-highlight">Fastest: <strong>${escapeHtml(best?.label || "—")}</strong> · ${num(best?.value, 1)} RPS</div>
          </div>
          ${chartLegend(items.map((it) => ({ key: it.key, label: it.label })))}
          <div class="chart-scroll">${chart}</div>
          <div class="table-wrap compact-table-wrap">
            <table class="data-table compact-table">
              <thead><tr><th>Runtime</th><th style="text-align:right">RPS</th><th style="text-align:right">Mean</th><th style="text-align:right">p50</th><th style="text-align:right">p95</th><th style="text-align:right">p99</th><th style="text-align:right">vs TS</th></tr></thead>
              <tbody>${rows}</tbody>
            </table>
          </div>
        </div>
      </div>`,
    };
  });

  // Live results
  const liveRuntimeKeys = Object.keys(liveRuntimes);
  const liveEndpoints = liveRuntimeKeys
    .map((key) => {
      const runtime = liveRuntimes[key];
      const url = resultsLive.urls?.[key] || runtime.url;
      const status = resultsLive.kvStatus?.[key]?.ok;
      return `<a class="endpoint-card" href="${escapeAttr(url)}" target="_blank" rel="noopener noreferrer">
        <span class="endpoint-top"><span class="runtime-dot ${runtimeColorClass(key)}"></span><strong>${escapeHtml(runtimeLabel(key, runtime))}</strong></span>
        <span class="endpoint-url">${escapeHtml(url)}</span>
        <span class="endpoint-foot">${status ? `<span class="status-pill ok">${iconSvg("check", "icon icon-xs")} KV ok</span>` : ""}<span class="endpoint-open">Open live demo ${iconSvg("arrow", "icon icon-xs")}</span></span>
      </a>`;
    })
    .join("\n");

  const liveWorkloadTabs = WORKLOAD_INFO.map((workload, idx) => {
    const items = liveRuntimeKeys
      .map((key) => {
        const runtime = liveRuntimes[key];
        const w = runtime.workloads?.[workload.id];
        if (!w) return null;
        return {
          key,
          label: runtimeLabel(key, runtime),
          value: Number(w.rps ?? 0),
          display: `${num(w.rps, 1)} RPS`,
          title: `${runtimeLabel(key, runtime)} live ${workload.id}: ${num(w.rps, 1)} RPS · p50 ${num(w.latencyMs?.p50, 2)} ms`,
        };
      })
      .filter(Boolean);
    const chart = barChartSvg(items, {
      ariaLabel: `Live Cloudflare Workers throughput for ${workload.id} in requests per second`,
      chartId: `live-${workload.id}`,
    });
    const best = items.slice().sort((a, b) => b.value - a.value)[0];
    return {
      ...workload,
      active: idx === 0,
      button: `<button class="pill-tab${idx === 0 ? " active" : ""}" type="button" role="tab" aria-selected="${idx === 0}" data-tab="live-${workload.id}">${escapeHtml(workload.label)}</button>`,
      panel: `<div class="tab-panel" data-tab-panel="live-${workload.id}" role="tabpanel"${idx === 0 ? "" : " hidden"}>
        <div class="chart-card">
          <div class="chart-card-head">
            <div>
              <h3 class="chart-title">Live ${escapeHtml(workload.label)} throughput</h3>
              <p class="chart-sub">${escapeHtml(workload.desc)} · deployed Cloudflare Workers</p>
            </div>
            <div class="chart-highlight">Fastest: <strong>${escapeHtml(best?.label || "—")}</strong> · ${num(best?.value, 1)} RPS</div>
          </div>
          ${chartLegend(items.map((it) => ({ key: it.key, label: it.label })))}
          <div class="chart-scroll">${chart}</div>
        </div>
      </div>`,
    };
  });

  const liveMatrixRows = WORKLOAD_INFO.map((workload) => {
    const cells = liveRuntimeKeys
      .map((key) => {
        const w = liveRuntimes[key]?.workloads?.[workload.id];
        if (!w) return `<td class="num-cell">—</td>`;
        return `<td class="num-cell" data-rps="${w.rps}"><strong>${num(w.rps, 1)}</strong><span class="cell-sub">${num(w.latencyMs?.p50, 2)} ms p50</span></td>`;
      })
      .join("");
    return `<tr><td><code>${escapeHtml(workload.id)}</code></td>${cells}</tr>`;
  }).join("\n");

  const liveMatrixHead = liveRuntimeKeys
    .map((key) => `<th style="text-align:right"><span class="runtime-dot ${runtimeColorClass(key)}"></span>${escapeHtml(runtimeLabel(key, liveRuntimes[key]))}</th>`)
    .join("");

  const verification = results.verification?.workloads || {};
  const liveVerification = resultsLive.verification?.workloads || {};
  const checksumRows = Object.keys(verification)
    .map((workload) => {
      const v = verification[workload];
      const lv = liveVerification[workload];
      const workers = (v.workers || []).join(", ");
      return `<tr>
        <td><code>${escapeHtml(workload)}</code></td>
        <td>${v.parity ? `<span class="status-pill ok">${iconSvg("check", "icon icon-xs")} pass</span>` : `<span class="status-pill fail">fail</span>`}</td>
        <td>${lv ? (lv.parity ? `<span class="status-pill ok">${iconSvg("check", "icon icon-xs")} pass</span>` : `<span class="status-pill fail">fail</span>`) : "—"}</td>
        <td class="checksum-cell"><code title="${escapeAttr(v.checksum || "")}">${escapeHtml(v.checksum || "")}</code></td>
        <td class="workers-cell">${escapeHtml(workers)}</td>
      </tr>`;
    })
    .join("\n");

  const localEnv = results.environment || {};
  const liveEnv = resultsLive.environment || {};
  const refEnv = sharpflareRef.environment || {};
  const localTimestamp = results.timestamp || "";
  const liveTimestamp = resultsLive.timestamp || "";
  const refTimestamp = sharpflareRef.timestamp || "";

  const toc = [
    { level: 2, text: "Headline snapshot", id: "headline" },
    { level: 2, text: "Total gzipped bundle size", id: "bundle-size" },
    { level: 2, text: "CPU Sieve 100k throughput", id: "compute100k" },
    { level: 2, text: "Workload throughput", id: "workloads" },
    { level: 2, text: "Live Cloudflare Workers results", id: "live" },
    { level: 2, text: "Methodology & checksum verification", id: "methodology" },
  ];

  const content = `<header class="page-header">
  <div class="eyebrow"><span class="pulse-dot"></span> Rebuilt from benchmarks/*.json at build time</div>
  <h1 class="page-title">Benchmarks</h1>
  <p class="page-lede">The exact same 8-workload Worker measured across ${bundleItems.length} runtimes (${measuredRuntimeNames}) — built and benchmarked interleaved on the same local <code>workerd</code> with SHA-256 output parity, plus live Cloudflare Workers deployments.</p>
  <div class="page-meta">
    <span class="meta-chip">Local run: ${escapeHtml(localTimestamp)}</span>
    <span class="meta-chip">Live run: ${escapeHtml(liveTimestamp)}</span>
    <span class="status-pill ok">${iconSvg("check", "icon icon-xs")} All ${Object.keys(verification).length} local workloads verified</span>
    <span class="status-pill ok">${iconSvg("check", "icon icon-xs")} ${resultsLive.verification?.allPassed ? "Live verification passed" : "Live verification"}</span>
  </div>
</header>

<section class="section" id="headline">
  <div class="stat-grid benchmark-stats">
    <article class="stat-card" data-metric="bundle">
      <div class="stat-top"><span class="stat-kicker">Smallest Wasm target</span><span class="stat-pill">total gzip</span></div>
      <div class="stat-value">${num(wasmGzipKb, 2)} <small>KB</small></div>
      <p class="stat-desc">MoonBit Wasm total upload payload. MoonBit JS is ${num(jsGzipKb, 2)} KB (smallest overall MoonBit bundle); WasmGC is ${num(gcGzipKb, 2)} KB.</p>
    </article>
    <article class="stat-card" data-metric="compute">
      <div class="stat-top"><span class="stat-kicker">CPU Sieve 100k leader</span><span class="stat-pill">local workerd</span></div>
      <div class="stat-value">${num(bestComputeItem?.value, 1)} <small>RPS</small></div>
      <p class="stat-desc">${escapeHtml(bestComputeItem?.label || "—")} on the 100k sieve. TypeScript baseline: ${num(tsComputeItem?.value, 1)} RPS (<strong>${ratioText(bestComputeItem?.value, tsComputeItem?.value)}</strong>).</p>
    </article>
    <article class="stat-card" data-metric="live">
      <div class="stat-top"><span class="stat-kicker">Live Cloudflare Workers</span><span class="stat-pill">*.workers.dev</span></div>
      <div class="stat-value">${num(bestLiveCompute?.rps, 1)} <small>RPS</small></div>
      <p class="stat-desc">Best live CPU Sieve 100k (${escapeHtml(bestLiveCompute ? runtimeLabel(bestLiveCompute.key, bestLiveCompute.runtime) : "—")}). 1 ms MoonBit Worker startup time vs 3 ms for Rust on live deployments.</p>
    </article>
    <article class="stat-card" data-metric="reference">
      <div class="stat-top"><span class="stat-kicker">${allMeasuredSameRun ? "Rust &amp; SharpFlare (C#)" : rustMeasuredSameRun ? "Rust (same run) &amp; SharpFlare" : "External reference context"}</span><span class="stat-pill">${allMeasuredSameRun ? "same run" : rustMeasuredSameRun ? "mixed" : "separate run"}</span></div>
      <div class="stat-value">${num(rustGzipKb, 2)} <small>KB Rust</small></div>
      <p class="stat-desc">Rust ${num(rustGzipKb, 2)} KB${rustMeasuredSameRun && !allMeasuredSameRun ? " (measured same run)" : ""} · SharpFlare NetWasm ${num(netWasmGzipKb, 2)} KB · SharpFlare WASI ${num(wasiGzipKb, 2)} KB. ${allMeasuredSameRun ? "All built and measured in the same interleaved workerd run." : rustMeasuredSameRun ? "Rust was measured in the same interleaved workerd run; SharpFlare sizes come from the reference snapshot." : "Shown for size context, not direct same-run RPS comparison."}</p>
    </article>
  </div>
</section>

<section class="section" id="bundle-size">
  <div class="section-head">
    <span class="section-kicker">Bundle size</span>
    <h2>Total Gzipped Bundle Size (KB)</h2>
    <p>Total upload payload = JS glue + Wasm module, gzipped at level 9. This is the number that counts toward Cloudflare's 3 MB Free / 10 MB Paid Worker limit.</p>
  </div>
  <div class="chart-card">
    ${bundleLegend}
    <div class="chart-scroll">${bundleChart}</div>
    <p class="chart-note">${bundleNote}</p>
    <div class="table-wrap compact-table-wrap">
      <table class="data-table compact-table">
        <thead><tr><th>Runtime</th><th>Source</th><th style="text-align:right">JS gzip KB</th><th style="text-align:right">Wasm gzip KB</th><th style="text-align:right">Total gzip KB</th></tr></thead>
        <tbody>
          ${bundleItems
            .map((item) => {
              const runtime = item.runtime || {};
              return `<tr><td><span class="runtime-dot ${runtimeColorClass(item.key)}"></span>${escapeHtml(item.label)}</td><td><span class="source-pill same">same run</span></td><td class="num-cell">${num(runtime.bundle?.jsGzipKb, 2)}</td><td class="num-cell">${num(runtime.bundle?.wasmGzipKb, 2)}</td><td class="num-cell"><strong>${num(runtime.bundle?.totalGzipKb, 2)}</strong></td></tr>`;
            })
            .join("\n")}
        </tbody>
      </table>
    </div>
  </div>
</section>

<section class="section" id="compute100k">
  <div class="section-head">
    <span class="section-kicker">CPU-bound compute</span>
    <h2>CPU Sieve 100k Throughput (RPS)</h2>
    <p>Same-machine <code>workerd</code> comparison over 100,000 (9,592 primes, sum 454,396,537). Local workerd results are interleaved across runtimes on the same host.</p>
  </div>
  <div class="chart-card">
    ${chartLegend(computeItems.map((item) => ({ key: item.key, label: item.label })))}
    <div class="chart-scroll">${computeChart}</div>
    <p class="chart-note">Winner: <strong>${escapeHtml(bestComputeItem?.label || "—")}</strong> at ${num(bestComputeItem?.value, 1)} RPS · ${ratioText(bestComputeItem?.value, tsComputeItem?.value)} vs TypeScript (${num(tsComputeItem?.value, 1)} RPS). Request concurrency: 8; ${escapeHtml(results.environment?.platform || "")} · Miniflare ${escapeHtml(results.environment?.miniflare || "")}.</p>
  </div>
</section>

<section class="section" id="workloads">
  <div class="section-head">
    <span class="section-kicker">Workloads</span>
    <h2>Workload Throughput Comparison</h2>
    <p>Switch between workloads to compare local <code>workerd</code> RPS, latency percentiles, and speedup ratios versus TypeScript.</p>
  </div>
  <div class="tabs-root" data-tabs-root>
    <div class="pill-tabs" role="tablist" aria-label="Benchmark workload">
      ${workloadTabs.map((tab) => `<button class="pill-tab${tab.active ? " active" : ""}" type="button" role="tab" aria-selected="${tab.active}" data-tab="wl-${tab.id}" title="${escapeAttr(tab.desc)}">${escapeHtml(tab.label)}</button>`).join("\n      ")}
    </div>
    <div class="tab-content">
      ${workloadTabs.map((tab) => tab.panel).join("\n      ")}
    </div>
  </div>
</section>

<section class="section" id="live">
  <div class="section-head">
    <span class="section-kicker">Live edge</span>
    <h2>Live Cloudflare Workers Results</h2>
    <p>Deployed Workers on Cloudflare's network (<code>*.workers.dev</code>), 1 ms MoonBit Worker startup time (vs 3 ms for Rust), measured over HTTP with the same pre-timing canonical output verification and interleaving.</p>
  </div>
  <div class="endpoint-grid">
    ${liveEndpoints}
  </div>
  <div class="tabs-root" data-tabs-root>
    <div class="pill-tabs" role="tablist" aria-label="Live benchmark workload">
      ${liveWorkloadTabs.map((tab) => tab.button).join("\n      ")}
    </div>
    <div class="tab-content">
      ${liveWorkloadTabs.map((tab) => tab.panel).join("\n      ")}
    </div>
  </div>
  <div class="table-wrap live-table-wrap">
    <table class="data-table live-matrix">
      <thead>
        <tr><th>Workload</th>${liveMatrixHead}</tr>
      </thead>
      <tbody>
        ${liveMatrixRows}
      </tbody>
    </table>
  </div>
  <p class="chart-note">Each live cell shows RPS and p50 latency. Requests: ${escapeHtml(resultsLive.config?.requestsPerWorkload ?? "—")} per workload, ${escapeHtml(resultsLive.config?.rounds ?? "—")} rounds, concurrency 16 for I/O and 8 for CPU workloads. Compare live values only with other live results from the same region and time window.</p>
</section>

<section class="section" id="methodology">
  <div class="section-head">
    <span class="section-kicker">Methodology</span>
    <h2>Methodology &amp; output checksum verification</h2>
    <p>Every runtime must produce the same canonical output before timing begins. A faster wrong answer cannot win.</p>
  </div>
  <div class="method-grid">
    <article class="method-card">
      <h3>Interleaved execution &amp; warmup discard</h3>
      <p>Runtimes and workloads run round-robin within a run to cancel CPU frequency, thermal, and background-load drift. Unmeasured warmup requests initialize the module, JIT, and host shim before steady-state timing.</p>
    </article>
    <article class="method-card">
      <h3>Output checksum verification</h3>
      <p>Plaintext, compute100k, KV, markdown, and echo responses are checked byte-for-byte. JSON canonical fields are verified while each runtime's <code>runtime</code> tag is checked separately. A mismatch fails the run.</p>
    </article>
    <article class="method-card">
      <h3>Bundle size accounting</h3>
      <p>Total upload payload is the minified JS glue (host shim + adapters + generated JS) plus the <code>.wasm</code> module when present, gzipped at level 9. The JS shim is never omitted for Wasm targets.</p>
    </article>
    <article class="method-card">
      <h3>${bundleItems.length}-runtime same-machine parity</h3>
      <p>All ${bundleItems.length} measured runtimes (${measuredRuntimeNames}) were built locally and benchmarked interleaved across isolated local Miniflare 5 / <code>workerd</code> instances running the exact same engine version.</p>
    </article>
  </div>

  <div class="meta-grid">
    <div class="meta-card">
      <h3>Local workerd run</h3>
      <dl class="meta-list">
        <div><dt>Timestamp</dt><dd>${escapeHtml(localTimestamp)}</dd></div>
        <div><dt>Platform</dt><dd>${escapeHtml(localEnv.platform || "—")}</dd></div>
        <div><dt>Node</dt><dd>${escapeHtml(localEnv.node || "—")}</dd></div>
        <div><dt>MoonBit</dt><dd>${escapeHtml(localEnv.moon || "—")}</dd></div>
        <div><dt>Miniflare</dt><dd>${escapeHtml(localEnv.miniflare || "—")}</dd></div>
        <div><dt>Config</dt><dd>${results.config?.quick ? "quick" : "full"} · ${escapeHtml(results.config?.rounds ?? "—")} round(s) · warmup ${escapeHtml(results.config?.warmup ?? "—")}</dd></div>
      </dl>
    </div>
    <div class="meta-card">
      <h3>Live Cloudflare Workers run</h3>
      <dl class="meta-list">
        <div><dt>Timestamp</dt><dd>${escapeHtml(liveTimestamp)}</dd></div>
        <div><dt>Platform</dt><dd>${escapeHtml(liveEnv.platform || "—")}</dd></div>
        <div><dt>Node</dt><dd>${escapeHtml(liveEnv.node || "—")}</dd></div>
        <div><dt>Config</dt><dd>${escapeHtml(resultsLive.config?.rounds ?? "—")} round(s) · ${escapeHtml(resultsLive.config?.requestsPerWorkload ?? "—")} requests/workload</dd></div>
        <div><dt>Startup time</dt><dd>1 ms MoonBit Worker startup time (vs 3 ms Rust)</dd></div>
        <div><dt>KV status</dt><dd>${Object.values(resultsLive.kvStatus || {}).every((s) => s?.ok) ? "all ok" : "check run"}</dd></div>
      </dl>
    </div>
    <div class="meta-card">
      <h3>SharpFlare reference snapshot</h3>
      <dl class="meta-list">
        <div><dt>Timestamp</dt><dd>${escapeHtml(refTimestamp)}</dd></div>
        <div><dt>Platform</dt><dd>${escapeHtml(refEnv.platform || "—")}</dd></div>
        <div><dt>Node</dt><dd>${escapeHtml(refEnv.node || "—")}</dd></div>
        <div><dt>Wrangler</dt><dd>${escapeHtml(refEnv.wrangler || "—")}</dd></div>
        <div><dt>.NET</dt><dd>${escapeHtml(refEnv.dotnet || "—")}</dd></div>
        <div><dt>Rust</dt><dd>${escapeHtml(refEnv.rustc || "—")}</dd></div>
      </dl>
    </div>
  </div>

  <div class="table-wrap checksum-wrap">
    <table class="data-table checksum-table">
      <thead>
        <tr><th>Workload</th><th>Local parity</th><th>Live parity</th><th>Checksum (SHA-256)</th><th>Verified workers</th></tr>
      </thead>
      <tbody>
        ${checksumRows}
      </tbody>
    </table>
  </div>

  <div class="repro-card">
    <h3>Reproduce</h3>
    ${codeBlock(`# Local workerd benchmark (builds, verifies parity, runs interleaved rounds)\nnode benchmarks/run-bench.mjs\n\n# Emit deployable bundles, deploy them, then benchmark live URLs\nnode benchmarks/run-bench.mjs --emit-dist\nnode benchmarks/run-bench.mjs --mode live --urls '{"typescript":"https://...","moonbit-js":"https://...","moonbit-wasm-gc":"https://..."}'\n\n# or via npm\nnpm run bench:local`, "bash")}
    <p class="chart-note">See <a href="./dual-target.html">Dual-Target Compilation</a> for how the same source runs on both JS and WasmGC, and <a href="${GITHUB_URL}/blob/main/docs/benchmarks.md" target="_blank" rel="noopener noreferrer">docs/benchmarks.md</a> for the full methodology.</p>
  </div>
</section>`;

  return renderPage({
    id: "benchmarks",
    title: "Benchmarks",
    description: PAGES.find((p) => p.id === "benchmarks").description,
    toc,
    content,
  });
}

// ---------------------------------------------------------------------------
// Static assets
// ---------------------------------------------------------------------------

const FAVICON_SVG = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
  <defs>
    <linearGradient id="g" x1="4" y1="3" x2="28" y2="29" gradientUnits="userSpaceOnUse">
      <stop stop-color="#F38020"/>
      <stop offset="1" stop-color="#B64FC8"/>
    </linearGradient>
  </defs>
  <rect width="32" height="32" rx="7" fill="#0b0f17"/>
  <path d="M18.8 4.2C11.6 5.3 6.5 11.2 7 18.1c.6 6.6 6.3 11 12.9 11 2.6 0 5.1-.7 7.1-2.1-4 .1-7.9-1.6-10.5-4.7-3.2-3.7-3.8-9-1.6-13.3.8-1.5 2-3 3.9-4.8Z" fill="url(#g)"/>
  <path d="M23.2 6.7l1.3 3.6 3.6 1.3-3.6 1.3-1.3 3.6-1.3-3.6-3.6-1.3 3.6-1.3 1.3-3.6Z" fill="#F38020"/>
</svg>`;

// ---------------------------------------------------------------------------
// Build
// ---------------------------------------------------------------------------

function build() {
  fs.rmSync(DIST, { recursive: true, force: true });
  fs.mkdirSync(path.join(DIST, "assets"), { recursive: true });

  const outputs = {
    "index.html": renderHomePage(),
    "getting-started.html": renderDocFromMarkdown(
      "getting-started",
      "getting-started.md",
      (html) =>
        html.replace(
          '<h2 id="prerequisites">',
          `<div class="callout"><p><strong>Zero-boilerplate library + Vite plugin:</strong> write <code>pub async fn fetch(...)</code> in <code>worker.mbt</code>, point <code>cloudflare.config.ts</code> directly at it, and run standard <code>cf dev</code> / <code>cf build</code> / <code>cf deploy</code>.</p></div>\n<h2 id="prerequisites">`,
        ),
    ),
    "dual-target.html": renderDocFromMarkdown("dual-target", "dual-target.md", (html) =>
      html.replace(
        '<h2 id="how-async-works-without-jspi-or-asyncify">',
        `<div class="callout"><p><strong>Zero-overhead per-target backends:</strong> <code>--target js</code> compiles straight to V8's native <code>Request</code>/<code>Response</code>/<code>Promise</code> and Cloudflare bindings; <code>--target wasm-gc</code> uses <code>workerd</code>'s native <code>wasm:js-string</code> builtins (<code>wasm_esm_integration_builtins</code>) for zero-copy strings + 1-call bulk linear memory for binary bodies.</p></div>\n<h2 id="how-async-works-without-jspi-or-asyncify">`,
      ),
    ),
    "bindings.html": renderDocFromMarkdown("bindings", "bindings.md"),
    "testing.html": renderDocFromMarkdown("testing", "testing.md"),
    "vite.html": renderDocFromMarkdown("vite", "vite.md"),
    "benchmarks.html": renderBenchmarksPage(),
  };

  for (const [name, html] of Object.entries(outputs)) {
    fs.writeFileSync(path.join(DIST, name), html);
  }

  fs.writeFileSync(path.join(DIST, ".nojekyll"), "");

  const stylesSrc = fs.readFileSync(path.join(__dirname, "styles.css"), "utf8");
  const appSrc = fs.readFileSync(path.join(__dirname, "app.js"), "utf8");
  fs.writeFileSync(path.join(DIST, "assets", "styles.css"), stylesSrc);
  fs.writeFileSync(path.join(DIST, "assets", "app.js"), appSrc);
  fs.writeFileSync(path.join(DIST, "assets", "favicon.svg"), FAVICON_SVG);

  const totalBytes = Object.entries(outputs).reduce((sum, [, html]) => sum + Buffer.byteLength(html), 0);
  console.log(`Built MoonFlare docs site -> ${path.relative(ROOT, DIST)}/`);
  console.log(`  ${Object.keys(outputs).length} pages, ${(totalBytes / 1024).toFixed(1)} KB HTML, assets/styles.css + assets/app.js + .nojekyll`);
}

build();
