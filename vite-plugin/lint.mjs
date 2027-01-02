/**
 * Build-time static lint checks for Moonflare Workers (`moonflare/vite`).
 *
 * Seventeen high-signal rules over non-test, non-generated `.mbt` source files:
 *  1. `sql-quote-interpolation`             (error) — `\{...}` inside SQL single quotes in `<+`, or warn on raw interpolation in `query_sql`/`prepare`/`exec`
 *  2. `no-unwrap-panic`                     (warn)  — `.unwrap()` and `panic()` calls
 *  3. `unknown-binding`                     (error) — string-literal binding/var lookups absent from config
 *  4. `router-in-fetch`                     (warn)  — `@router.Router::new()` / `@router.new()` inside `fetch`
 *  5. `unsafe-html-href`                    (warn)  — `href`/`src`/`action` interpolation without `safe_url(...)`
 *  6. `no-alarm-in-init`                    (error) — `.set_alarm()` / `.delete_alarm()` inside DO `::init()`
 *  7. `no-wait-until-in-do`                 (warn)  — `.wait_until()` / `wait_until_promise()` / `spawn_background()` in DO methods or `DurableObjectContext` helpers
 *  8. `no-delete-all-in-tx`                 (error) — `.delete_all()` inside `.transaction_sync(...)`
 *  9. `no-side-effects-outside-workflow-step` (warn) — side effects / non-determinism outside `step.do_step*(...)` / `step.do*(...)` in Workflow `run()`
 * 10. `no-ws-accept-in-do`                  (error) — `ws.accept()` inside a DO method (use `ctx.accept_websocket(...)`)
 * 11. `no-set-ws-auto-response-in-fetch`    (warn)  — `set_websocket_auto_response(...)` inside DO `fetch()` instead of `init()`
 * 12. `do-ws-close-missing-reply`           (warn)  — DO `web_socket_close` that never calls `.close(` or `.acknowledge_close(`
 * 13. `do-block-concurrency-in-hot-path`    (warn)  — `block_concurrency_while(` in DO `fetch`/`web_socket_message`/RPC or wrapping external I/O
 * 14. `do-global-singleton`                 (warn)  — `.get_by_name("global" | "default" | "singleton" | "main")`
 * 15. `do-alarm-ack-before-work`            (warn)  — `.delete_alarm(` in `alarm()` before subsequent external await / side effect
 * 16. `router-mount-param-prefix`           (error) — `:` or `*` in `Router::mount(prefix, ...)` prefix literal
 * 17. `missing-config-trigger`              (warn)  — exported `queue`/`scheduled`/`email` missing matching `worker.triggers` entry
 *
 * Supports inline suppression comments on the same line or preceding line:
 *   `// moonflare-lint-ignore`
 *   `// moonflare-lint-ignore <rule-id>[, <rule-id>...]`
 */

import fs from "node:fs";
import path from "node:path";
import {
  extractBalancedBlock,
  listMoonbitSources,
  maskMoonbitLiteralsAndComments,
  scanBalancedParens,
} from "./shared.mjs";

export const VALID_LINT_MODES = new Set(["default", "warn", "error", "off"]);

export const RULE_DEFAULT_SEVERITY = {
  "sql-quote-interpolation": "error",
  "no-unwrap-panic": "warn",
  "unknown-binding": "error",
  "router-in-fetch": "warn",
  "unsafe-html-href": "warn",
  "no-alarm-in-init": "error",
  "no-wait-until-in-do": "warn",
  "no-delete-all-in-tx": "error",
  "no-side-effects-outside-workflow-step": "warn",
  "no-ws-accept-in-do": "error",
  "no-set-ws-auto-response-in-fetch": "warn",
  "do-ws-close-missing-reply": "warn",
  "do-block-concurrency-in-hot-path": "warn",
  "do-global-singleton": "warn",
  "do-alarm-ack-before-work": "warn",
  "router-mount-param-prefix": "error",
  "missing-config-trigger": "warn",
};

const KNOWN_RULES = new Set(Object.keys(RULE_DEFAULT_SEVERITY));

export const AGENT_GUIDE_POINTER =
  "Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md";

const SQL_KEYWORD_RE =
  /\b(?:SELECT|INSERT|UPDATE|DELETE|WHERE|AND|OR|SET|VALUES|HAVING|ORDER\s+BY|GROUP\s+BY)\b/i;

const HTML_TAG_RE = /<!doctype\b|<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s|>|\/|$)/i;

const UNSAFE_ATTR_PREFIX_RE = /\b(href|src|action)\s*=\s*["']\s*$/i;

/**
 * Normalize and validate the `lint` plugin option.
 * @param {unknown} mode
 * @returns {"default" | "warn" | "error" | "off"}
 */
export function normalizeLintMode(mode) {
  if (mode === undefined || mode === null) return "default";
  const value = String(mode);
  if (!VALID_LINT_MODES.has(value)) {
    throw new Error(
      `[moonflare/vite] Invalid lint option "${value}". Expected "default", "warn", "error", or "off".`,
    );
  }
  return value;
}

/**
 * Build a 0-based array of line start offsets for fast 1-indexed line lookup.
 */
function buildLineStarts(source) {
  const starts = [0];
  for (let i = 0; i < source.length; i++) {
    if (source.charCodeAt(i) === 10) starts.push(i + 1);
  }
  return starts;
}

function offsetToLine(lineStarts, offset) {
  let lo = 0;
  let hi = lineStarts.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (lineStarts[mid] <= offset) lo = mid + 1;
    else hi = mid - 1;
  }
  return hi + 1;
}

/**
 * Parse `// moonflare-lint-ignore ...` directives from raw source.
 * Returns a function `(rule, line, extraLines?) => boolean`.
 *
 * - A trailing comment on a code line (`foo() // moonflare-lint-ignore ...`)
 *   suppresses ONLY that line.
 * - A standalone comment line (`// moonflare-lint-ignore ...`) suppresses
 *   the immediately following line (and its own line).
 */
function buildIgnoreChecker(source) {
  const lineRules = new Map(); // line -> Set<rule | "*">
  const lines = source.split(/\r?\n/);

  const add = (lineNum, rules) => {
    let set = lineRules.get(lineNum);
    if (!set) {
      set = new Set();
      lineRules.set(lineNum, set);
    }
    for (const r of rules) set.add(r);
  };

  for (let i = 0; i < lines.length; i++) {
    const lineNum = i + 1;
    const raw = lines[i];
    const m = raw.match(/\/\/\s*moonflare-lint-ignore\b([^\n\r]*)/);
    if (!m) continue;

    // Strip trailing explanation after `--`, `:`, `(`, or em-dash.
    let spec = (m[1] || "").trim();
    const reasonIdx = spec.search(/(?:--|—|:|\()/);
    if (reasonIdx >= 0) spec = spec.slice(0, reasonIdx).trim();

    const tokens = spec ? spec.match(/[a-z][a-z0-9-]*/g) || [] : [];
    const rules = tokens.length > 0 ? tokens : ["*"];

    add(lineNum, rules);

    const beforeComment = raw.slice(0, m.index).trim();
    if (beforeComment === "") {
      // Standalone comment line applies to the next line as well.
      add(lineNum + 1, rules);
    }
  }

  return (rule, line, extraLine = null) => {
    const check = (ln) => {
      const set = lineRules.get(ln);
      if (!set) return false;
      return set.has("*") || set.has(rule);
    };
    if (check(line)) return true;
    if (extraLine !== null && extraLine !== line && check(extraLine)) return true;
    return false;
  };
}

/**
 * Scan a MoonBit `\{ ... }` interpolation body starting right after `\{`,
 * returning `{ expr, endIndex }` where `endIndex` is just past the closing `}`.
 */
function scanInterpExpr(source, start) {
  const n = source.length;
  let i = start;
  let depth = 1;
  while (i < n && depth > 0) {
    const c = source[i];
    if (c === "/" && source[i + 1] === "/") {
      while (i < n && source[i] !== "\n") i++;
      continue;
    }
    if (c === '"') {
      i++;
      while (i < n) {
        const sc = source[i];
        if (sc === "\\" && i + 1 < n) {
          if (source[i + 1] === "{") {
            const inner = scanInterpExpr(source, i + 2);
            i = inner.endIndex;
            continue;
          }
          i += 2;
          continue;
        }
        i++;
        if (sc === '"') break;
      }
      continue;
    }
    if (c === "'") {
      i++;
      while (i < n) {
        const cc = source[i];
        if (cc === "\\" && i + 1 < n) {
          i += 2;
          continue;
        }
        i++;
        if (cc === "'") break;
      }
      continue;
    }
    if (c === "{") {
      depth++;
      i++;
      continue;
    }
    if (c === "}") {
      depth--;
      if (depth === 0) {
        return { expr: source.slice(start, i), endIndex: i + 1 };
      }
      i++;
      continue;
    }
    i++;
  }
  return { expr: source.slice(start, n), endIndex: n };
}

/**
 * Unescape a basic MoonBit escape inside a string literal text segment.
 */
function decodeSimpleEscape(ch) {
  switch (ch) {
    case "n":
      return "\n";
    case "r":
      return "\r";
    case "t":
      return "\t";
    case '"':
      return '"';
    case "'":
      return "'";
    case "\\":
      return "\\";
    default:
      return ch;
  }
}

/**
 * Parse a MoonBit double-quoted string literal starting at `source[start] === '"'`
 * into `{ segments, endIndex }`.
 */
function parseDoubleQuotedSegments(source, start) {
  const n = source.length;
  const segments = [];
  let text = "";
  let textOffset = start + 1;
  let i = start + 1;

  const flush = () => {
    if (text.length > 0) {
      segments.push({ kind: "text", text, startOffset: textOffset });
      text = "";
    }
  };

  while (i < n) {
    const c = source[i];
    if (c === "\\" && i + 1 < n) {
      if (source[i + 1] === "{") {
        flush();
        const interpStart = i;
        const { expr, endIndex } = scanInterpExpr(source, i + 2);
        segments.push({
          kind: "interp",
          expr,
          startOffset: interpStart,
          endOffset: endIndex,
        });
        i = endIndex;
        textOffset = i;
        continue;
      }
      text += decodeSimpleEscape(source[i + 1]);
      i += 2;
      continue;
    }
    if (c === '"') {
      flush();
      return { segments, endIndex: i + 1 };
    }
    text += c;
    i++;
  }
  flush();
  return { segments, endIndex: n };
}

/**
 * Parse a MoonBit `$|...` multiline interpolated string starting at `source[start] === '$'`.
 * Preserves `\n` between lines and exact source offsets for every interpolation.
 */
function parseDollarBlockSegments(source, start) {
  const n = source.length;
  const segments = [];
  let i = start;
  let first = true;

  while (i < n) {
    if (source[i] !== "$" || source[i + 1] !== "|") break;
    i += 2;

    if (!first) {
      segments.push({ kind: "text", text: "\n", startOffset: i - 2 });
    }
    first = false;

    let text = "";
    let textOffset = i;
    const flush = () => {
      if (text.length > 0) {
        segments.push({ kind: "text", text, startOffset: textOffset });
        text = "";
      }
    };

    while (i < n && source[i] !== "\n") {
      const c = source[i];
      if (c === "\\" && i + 1 < n) {
        if (source[i + 1] === "{") {
          flush();
          const interpStart = i;
          const { expr, endIndex } = scanInterpExpr(source, i + 2);
          segments.push({
            kind: "interp",
            expr,
            startOffset: interpStart,
            endOffset: endIndex,
          });
          i = endIndex;
          textOffset = i;
          continue;
        }
        text += decodeSimpleEscape(source[i + 1]);
        i += 2;
        continue;
      }
      if (c !== "\r") text += c;
      i++;
    }
    flush();

    // Look ahead for a continuation `$|` line.
    let j = i;
    while (j < n && (source[j] === "\n" || source[j] === "\r")) j++;
    let k = j;
    while (k < n && (source[k] === " " || source[k] === "\t")) k++;
    if (source[k] === "$" && source[k + 1] === "|") {
      i = k;
    } else {
      break;
    }
  }

  return { segments, endIndex: i };
}

/**
 * Find the receiver identifier immediately preceding `<+` at `opIndex` in `masked`.
 */
function findReceiverBefore(masked, opIndex) {
  let j = opIndex - 1;
  while (j >= 0 && /\s/.test(masked[j])) j--;
  if (j < 0) return "";
  let end = j + 1;
  while (j >= 0 && /[A-Za-z0-9_.]/.test(masked[j])) j--;
  return masked.slice(j + 1, end);
}

/**
 * Advance past ASCII whitespace and `//` line comments in `source`.
 */
function skipWsAndComments(source, i) {
  const n = source.length;
  while (i < n) {
    if (/\s/.test(source[i])) {
      i++;
      continue;
    }
    if (source[i] === "/" && source[i + 1] === "/") {
      while (i < n && source[i] !== "\n" && source[i] !== "\r") i++;
      continue;
    }
    break;
  }
  return i;
}

/**
 * Collect all `<+` template literals (`"..."` or `$|...`) in `source`.
 */
function findAppendTemplates(source, masked, lineStarts) {
  const templates = [];
  const re = /<\+/g;
  let m;
  while ((m = re.exec(masked)) !== null) {
    const opIndex = m.index;
    const stmtLine = offsetToLine(lineStarts, opIndex);
    const receiver = findReceiverBefore(masked, opIndex);

    // Advance past whitespace/comments in `source` so we don't walk over
    // `$|` markers that `maskMoonbitLiteralsAndComments` blanks to spaces.
    const i = skipWsAndComments(source, opIndex + 2);

    let parsed = null;
    if (source[i] === '"') {
      parsed = parseDoubleQuotedSegments(source, i);
    } else if (source[i] === "$" && source[i + 1] === "|") {
      parsed = parseDollarBlockSegments(source, i);
    }
    if (!parsed) continue;

    const staticText = parsed.segments
      .filter((s) => s.kind === "text")
      .map((s) => s.text)
      .join("");

    templates.push({
      opIndex,
      stmtLine,
      receiver,
      segments: parsed.segments,
      staticText,
    });
  }
  return templates;
}

/**
 * Find top-level and local variables explicitly created from `SqlQuery::new()`
 * or `Html::new()` (or annotated with those types).
 */
function findBuilderVars(masked) {
  const sqlVars = new Set();
  const htmlVars = new Set();

  const letRe =
    /\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*([^=\n]+?))?\s*=\s*([^\n]+)/g;
  let m;
  while ((m = letRe.exec(masked)) !== null) {
    const name = m[1];
    const typeAnn = (m[2] || "").trim();
    const rhs = (m[3] || "").trim();

    if (
      /\bSqlQuery\b/.test(typeAnn) ||
      /(?:@[A-Za-z_][A-Za-z0-9_]*\.)?SqlQuery::new\s*\(/.test(rhs)
    ) {
      sqlVars.add(name);
    }
    if (
      /\bHtml\b/.test(typeAnn) ||
      /(?:@[A-Za-z_][A-Za-z0-9_]*\.)?Html::new\s*\(/.test(rhs)
    ) {
      htmlVars.add(name);
    }
  }
  return { sqlVars, htmlVars };
}

/**
 * Locate the balanced `{ ... }` function body starting after `closeParen`
 * (skipping return/raise annotations). Returns `{ bodyStart, bodyEnd, body }`
 * or `null` if no body is found.
 */
function findBodyAfterParen(masked, closeParen) {
  let i = closeParen + 1;
  let openBrace = -1;
  let parenDepth = 0;
  let bracketDepth = 0;
  while (i < masked.length) {
    const ch = masked[i];
    if (ch === "(") parenDepth++;
    else if (ch === ")" && parenDepth > 0) parenDepth--;
    else if (ch === "[") bracketDepth++;
    else if (ch === "]" && bracketDepth > 0) bracketDepth--;
    else if (ch === "{" && parenDepth === 0 && bracketDepth === 0) {
      openBrace = i;
      break;
    } else if (
      ch === "\n" &&
      parenDepth === 0 &&
      bracketDepth === 0 &&
      masked
        .slice(i + 1)
        .match(/^(?:\/\/\/\||(?:pub|priv|fn|let|struct|enum|impl|trait)\b)/)
    ) {
      break;
    }
    i++;
  }
  if (openBrace < 0) return null;

  const body = extractBalancedBlock(masked, openBrace, "{", "}");
  if (body === null) return null;
  const bodyStart = openBrace + 1;
  return { bodyStart, bodyEnd: bodyStart + body.length, body };
}

/**
 * Extract the range `[bodyStart, bodyEnd]` for top-level function definitions
 * in `masked`. Returns an array of `{ name, isPub, bodyStart, bodyEnd, body }`.
 */
function findTopLevelFunctions(masked, source = masked) {
  const fns = [];
  const fnRe =
    /^(?:(pub(?:\([^)]*\))?)\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/gm;
  let m;
  while ((m = fnRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;

    const found = findBodyAfterParen(masked, closeParen);
    if (!found) continue;

    fns.push({
      name: m[2],
      isPub: Boolean(m[1]),
      rawParams: source.slice(openParen + 1, closeParen),
      ...found,
    });
  }
  return fns;
}

/**
 * Discover Durable Object and WorkflowEntrypoint class names declared via
 * `impl [@pkg.]DurableObject for <Cls>` / `impl [@pkg.]WorkflowEntrypoint for <Cls>`.
 */
function discoverEntrypointClasses(masked) {
  const durableObjectNames = new Set();
  const workflowNames = new Set();
  const implRe =
    /\bimpl\s+(?:@[A-Za-z_][A-Za-z0-9_]*\.)?(DurableObject|WorkflowEntrypoint)\s+for\s+([A-Za-z_][A-Za-z0-9_]*)\b/g;
  let m;
  while ((m = implRe.exec(masked)) !== null) {
    if (m[1] === "DurableObject") durableObjectNames.add(m[2]);
    else workflowNames.add(m[2]);
  }
  return { durableObjectNames, workflowNames };
}

/**
 * Extract inherent methods (`fn Cls::method(...) { ... }`) and trait impl
 * methods (`impl [@pkg.]DurableObject|WorkflowEntrypoint for Cls with [fn] method(...) { ... }`).
 */
function findClassMethods(masked, source) {
  const methods = [];

  // 1. Inherent methods: `[pub] [async] fn [T] Cls::method(...) { ... }`
  const inherentRe =
    /^(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?fn(?:\[[^\]]*\])?\s+([A-Za-z_][A-Za-z0-9_]*)::([A-Za-z_][A-Za-z0-9_]*)\s*\(/gm;
  let m;
  while ((m = inherentRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const found = findBodyAfterParen(masked, closeParen);
    if (!found) continue;
    methods.push({
      kind: "inherent",
      traitName: null,
      className: m[1],
      methodName: m[2],
      rawParams: source.slice(openParen + 1, closeParen),
      ...found,
    });
  }

  // 2. Trait impl methods: `[pub] impl [@pkg.](DurableObject|WorkflowEntrypoint) for Cls with [async] [fn] method(...) { ... }`
  const traitMethodRe =
    /^(?:pub(?:\([^)]*\))?\s+)?impl\s+(?:@[A-Za-z_][A-Za-z0-9_]*\.)?(DurableObject|WorkflowEntrypoint)\s+for\s+([A-Za-z_][A-Za-z0-9_]*)\s+with\s+(?:async\s+)?(?:fn\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(/gm;
  while ((m = traitMethodRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const found = findBodyAfterParen(masked, closeParen);
    if (!found) continue;
    methods.push({
      kind: "trait",
      traitName: m[1],
      className: m[2],
      methodName: m[3],
      rawParams: source.slice(openParen + 1, closeParen),
      ...found,
    });
  }

  return methods;
}

/**
 * Rule 1: `sql-quote-interpolation` (default: error)
 * Detect `\{...}` inside SQL single quotes inside `<+` templates.
 */
function checkSqlQuoteInterpolation({
  relFile,
  source,
  masked,
  templates,
  sqlVars,
  htmlVars,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];

  for (const tpl of templates) {
    const baseName = tpl.receiver.includes(".")
      ? tpl.receiver.split(".").pop()
      : tpl.receiver;
    const isSqlVar = sqlVars.has(tpl.receiver) || sqlVars.has(baseName);
    const isHtmlVar = htmlVars.has(tpl.receiver) || htmlVars.has(baseName);

    if (isHtmlVar) continue;
    if (!isSqlVar) {
      if (!SQL_KEYWORD_RE.test(tpl.staticText)) continue;
      if (HTML_TAG_RE.test(tpl.staticText)) continue;
    }

    // Mini SQL lexer tracking single quotes, escaped `''`, double quotes,
    // `--` line comments, and `/* ... */` block comments across segments.
    let mode = "code"; // "code" | "single" | "double" | "line_comment" | "block_comment"

    for (const seg of tpl.segments) {
      if (seg.kind === "interp") {
        if (mode === "single") {
          const line = offsetToLine(lineStarts, seg.startOffset);
          if (!isIgnored("sql-quote-interpolation", line, tpl.stmtLine)) {
            diagnostics.push({
              rule: "sql-quote-interpolation",
              severity: RULE_DEFAULT_SEVERITY["sql-quote-interpolation"],
              file: relFile,
              line,
              message:
                `${relFile}:${line}: SQL interpolation inside single quotes breaks SqlQuery parameterization ` +
                `(emits a literal SQL string instead of a bound parameter). ` +
                `Fix: move the wildcards/quotes into the interpolated value, e.g. \`let pattern = "%\\{term}%"\` and \`LIKE \\{pattern}\`.`,
            });
          }
        }
        continue;
      }

      const txt = seg.text;
      for (let i = 0; i < txt.length; i++) {
        const c = txt[i];
        const next = txt[i + 1];

        if (mode === "code") {
          if (c === "-" && next === "-") {
            mode = "line_comment";
            i++;
          } else if (c === "/" && next === "*") {
            mode = "block_comment";
            i++;
          } else if (c === "'") {
            mode = "single";
          } else if (c === '"') {
            mode = "double";
          }
        } else if (mode === "line_comment") {
          if (c === "\n") mode = "code";
        } else if (mode === "block_comment") {
          if (c === "*" && next === "/") {
            mode = "code";
            i++;
          }
        } else if (mode === "single") {
          if (c === "'") {
            if (next === "'") {
              // Escaped literal single quote `''`.
              i++;
            } else {
              mode = "code";
            }
          }
        } else if (mode === "double") {
          if (c === '"') {
            if (next === '"') {
              i++;
            } else {
              mode = "code";
            }
          }
        }
      }
    }
  }

  // Also warn on raw `\{...}` string interpolation passed directly into
  // AnalyticsSQLBinding::query_sql(...) and D1Database::{prepare, exec}(...).
  const rawSqlCallRe = /\.(query_sql|prepare|exec)\s*\(/g;
  let cm;
  while ((cm = rawSqlCallRe.exec(masked)) !== null) {
    const methodName = cm[1];
    const openParen = cm.index + cm[0].length - 1;
    const callLine = offsetToLine(lineStarts, cm.index);
    const argStart = skipWsAndComments(source, openParen + 1);
    let parsed = null;
    if (source[argStart] === '"') {
      parsed = parseDoubleQuotedSegments(source, argStart);
    } else if (source[argStart] === "$" && source[argStart + 1] === "|") {
      parsed = parseDollarBlockSegments(source, argStart);
    }
    if (!parsed) continue;
    for (const seg of parsed.segments) {
      if (seg.kind !== "interp") continue;
      const line = offsetToLine(lineStarts, seg.startOffset);
      if (isIgnored("sql-quote-interpolation", line, callLine)) continue;
      diagnostics.push({
        rule: "sql-quote-interpolation",
        severity: "warn",
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Raw string interpolation inside \`.${methodName}(...)\` risks SQL injection and breaks parameterized query caching. ` +
          `Fix: use bound parameters (\`?\` with \`.bind(...)\`) or \`@cf.SqlQuery\`.`,
      });
    }
  }

  return diagnostics;
}

/**
 * Rule 2: `no-unwrap-panic` (default: warn)
 * Detect `.unwrap()` and `panic()` calls (ignoring comments & string literals).
 */
function checkNoUnwrapPanic({ relFile, masked, lineStarts, isIgnored }) {
  const diagnostics = [];
  const hits = [];

  const unwrapRe = /\.\s*unwrap\s*\(\s*\)/g;
  let m;
  while ((m = unwrapRe.exec(masked)) !== null) {
    hits.push({ offset: m.index, call: ".unwrap()" });
  }

  const panicRe = /(?<![A-Za-z0-9_.])panic\s*\(/g;
  while ((m = panicRe.exec(masked)) !== null) {
    hits.push({ offset: m.index, call: "panic()" });
  }

  hits.sort((a, b) => a.offset - b.offset);

  for (const hit of hits) {
    const line = offsetToLine(lineStarts, hit.offset);
    if (isIgnored("no-unwrap-panic", line)) continue;
    diagnostics.push({
      rule: "no-unwrap-panic",
      severity: RULE_DEFAULT_SEVERITY["no-unwrap-panic"],
      file: relFile,
      line,
      message:
        `${relFile}:${line}: \`${hit.call}\` aborts past MoonBit \`catch\` and \`@router.on_error\` ` +
        `into an unhandled 500 response. ` +
        `Fix: handle the Option/Result explicitly (e.g. \`.unwrap_or(...)\`, \`match\`, or \`raise\`).`,
    });
  }

  return diagnostics;
}

/**
 * Collect all declared binding and var names from a loaded `workerConfig`.
 * Returns `null` when no config was loaded (so `unknown-binding` is skipped).
 */
export function collectDeclaredBindings(workerConfig) {
  if (!workerConfig || typeof workerConfig !== "object") return null;

  const names = new Set();
  const envArr = workerConfig.worker?.env;
  if (Array.isArray(envArr)) {
    for (const entry of envArr) {
      if (entry && typeof entry.key === "string") names.add(entry.key);
    }
    return names;
  }

  const rawEnv = workerConfig.env;
  if (rawEnv && typeof rawEnv === "object" && !Array.isArray(rawEnv)) {
    for (const key of Object.keys(rawEnv)) names.add(key);
    return names;
  }

  return names;
}

/**
 * Parse a plain double-quoted string literal (no `\{...}` interpolation).
 * Returns the unescaped string value, or `null` if not a plain string literal.
 */
function parsePlainStringLiteral(expr) {
  const s = expr.trim();
  if (s.length < 2 || s[0] !== '"' || s[s.length - 1] !== '"') return null;
  let out = "";
  for (let i = 1; i < s.length - 1; i++) {
    const c = s[i];
    if (c === "\\") {
      if (i + 1 >= s.length - 1) return null;
      const next = s[i + 1];
      if (next === "{") return null; // interpolated string
      out += decodeSimpleEscape(next);
      i++;
      continue;
    }
    if (c === '"') return null; // embedded unescaped quote
    out += c;
  }
  return out;
}

/**
 * Split a call argument list on top-level commas, respecting quotes and nested delimiters.
 */
function splitCallArgs(rawArgs) {
  const parts = [];
  let start = 0;
  let paren = 0;
  let bracket = 0;
  let brace = 0;
  let i = 0;
  const n = rawArgs.length;

  while (i < n) {
    const c = rawArgs[i];
    if (c === "/" && rawArgs[i + 1] === "/") {
      while (i < n && rawArgs[i] !== "\n") i++;
      continue;
    }
    if (c === '"') {
      const { endIndex } = parseDoubleQuotedSegments(rawArgs, i);
      i = endIndex;
      continue;
    }
    if (c === "'") {
      i++;
      while (i < n) {
        if (rawArgs[i] === "\\" && i + 1 < n) {
          i += 2;
          continue;
        }
        i++;
        if (rawArgs[i - 1] === "'") break;
      }
      continue;
    }
    if (c === "(") paren++;
    else if (c === ")" && paren > 0) paren--;
    else if (c === "[") bracket++;
    else if (c === "]" && bracket > 0) bracket--;
    else if (c === "{") brace++;
    else if (c === "}" && brace > 0) brace--;
    else if (c === "," && paren === 0 && bracket === 0 && brace === 0) {
      const seg = rawArgs.slice(start, i).trim();
      if (seg) parts.push(seg);
      start = i + 1;
    }
    i++;
  }
  const tail = rawArgs.slice(start).trim();
  if (tail) parts.push(tail);
  return parts;
}

/**
 * Find the word immediately preceding `offset` in `masked` (skipping whitespace).
 */
function prevWordBefore(masked, offset) {
  let j = offset - 1;
  while (j >= 0 && /\s/.test(masked[j])) j--;
  const end = j + 1;
  while (j >= 0 && /[A-Za-z0-9_]/.test(masked[j])) j--;
  return masked.slice(j + 1, end);
}

/**
 * Rule 3: `unknown-binding` (default: error when workerConfig is loaded)
 * Detect string-literal binding/var lookups not declared in `workerConfig`.
 */
function checkUnknownBinding({
  relFile,
  source,
  masked,
  lineStarts,
  declaredBindings,
  isIgnored,
}) {
  if (!declaredBindings) return [];
  const diagnostics = [];
  const hits = [];

  const checkName = (offset, name, kind) => {
    if (!name || declaredBindings.has(name)) return;
    hits.push({ offset, name, kind });
  };

  // 1. `::from_env(env, "NAME")`
  let m;
  const fromEnvRe = /::from_env\s*\(/g;
  while ((m = fromEnvRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    if (args.length < 2) continue;
    const binding = parsePlainStringLiteral(args[1]);
    if (binding !== null) checkName(m.index, binding, "binding");
  }

  // 2. `durable_object(env, "NAME")` / `service(env, "NAME")`
  const helperRe = /(?<![A-Za-z0-9_])(durable_object|service)\s*\(/g;
  while ((m = helperRe.exec(masked)) !== null) {
    const prev = prevWordBefore(masked, m.index);
    if (prev === "fn" || prev === "pub") continue;
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    if (args.length < 2) continue;
    const binding = parsePlainStringLiteral(args[1]);
    if (binding !== null) checkName(m.index, binding, "binding");
  }

  // 3. `assets(env, binding="NAME")` or bare `assets(env)` (defaults to "ASSETS")
  const assetsRe = /(?<![A-Za-z0-9_])assets\s*\(/g;
  while ((m = assetsRe.exec(masked)) !== null) {
    const prev = prevWordBefore(masked, m.index);
    if (prev === "fn" || prev === "pub") continue;
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    let foundNamed = false;
    for (const arg of args) {
      const bm = arg.match(/^binding\s*=\s*([\s\S]+)$/);
      if (!bm) continue;
      foundNamed = true;
      const binding = parsePlainStringLiteral(bm[1]);
      if (binding !== null) checkName(m.index, binding, "binding");
    }
    if (!foundNamed && args.length === 1) {
      checkName(m.index, "ASSETS", "binding");
    }
  }

  // 4. `.var_required("NAME")` / `.var_opt("NAME")` / `.var_json("NAME")` / `.js_binding("NAME")`
  const varRe = /\.(var_required|var_opt|var_json|js_binding)\s*\(/g;
  while ((m = varRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    if (args.length < 1) continue;
    const varName = parsePlainStringLiteral(args[0]);
    if (varName !== null) checkName(m.index, varName, m[1] === "js_binding" ? "binding" : "var");
  }

  hits.sort((a, b) => a.offset - b.offset);

  for (const hit of hits) {
    const line = offsetToLine(lineStarts, hit.offset);
    if (isIgnored("unknown-binding", line)) continue;
    diagnostics.push({
      rule: "unknown-binding",
      severity: RULE_DEFAULT_SEVERITY["unknown-binding"],
      file: relFile,
      line,
      message:
        `${relFile}:${line}: Undeclared ${hit.kind} "${hit.name}" is not defined in \`cloudflare.config.ts\`. ` +
        `Fix: add it to \`worker.env\` in \`cloudflare.config.ts\` and use the generated \`AppEnv\` accessor, ` +
        `or suppress intentionally dynamic/test-injected lookups with \`// moonflare-lint-ignore unknown-binding\`.`,
    });
  }

  return diagnostics;
}

/**
 * Rule 4: `router-in-fetch` (default: warn)
 * Detect `@router.Router::new()` or `@router.new()` inside `pub [async] fn fetch(...)`.
 */
function checkRouterInFetch({ relFile, fns, lineStarts, isIgnored }) {
  const diagnostics = [];
  const routerNewRe =
    /(?:@[A-Za-z_][A-Za-z0-9_]*\.)?Router::new\s*\(|@router\.new\s*\(/g;

  for (const fn of fns) {
    if (!fn.isPub || fn.name !== "fetch") continue;
    let m;
    routerNewRe.lastIndex = 0;
    while ((m = routerNewRe.exec(fn.body)) !== null) {
      const absOffset = fn.bodyStart + m.index;
      const line = offsetToLine(lineStarts, absOffset);
      if (isIgnored("router-in-fetch", line)) continue;
      diagnostics.push({
        rule: "router-in-fetch",
        severity: RULE_DEFAULT_SEVERITY["router-in-fetch"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Constructing a router inside \`fetch()\` re-parses every route pattern on every request. ` +
          `Fix: hoist it to module scope (\`let app = @router.Router::new()...\`).`,
      });
    }
  }

  return diagnostics;
}

function isSafeUrlCall(expr) {
  const trimmed = expr.trim();
  const m = trimmed.match(
    /^(?:@[A-Za-z_][A-Za-z0-9_]*\.)?(?:[A-Za-z_][A-Za-z0-9_]*::)?safe_url\s*\(/,
  );
  if (!m) return false;
  const openParen = m[0].length - 1;
  const closeParen = scanBalancedParens(trimmed, openParen);
  return closeParen === trimmed.length - 1;
}

/**
 * Collect local variable names initialized directly from a `safe_url(...)` call
 * within a function body slice.
 */
function findSafeUrlVars(body) {
  const vars = new Set();
  const letRe =
    /\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[^=\n]+)?\s*=\s*/g;
  let m;
  while ((m = letRe.exec(body)) !== null) {
    const name = m[1];
    const rhsStart = m.index + m[0].length;
    const rhsSlice = body.slice(rhsStart);
    const callMatch = rhsSlice.match(
      /^(?:@[A-Za-z_][A-Za-z0-9_]*\.)?(?:[A-Za-z_][A-Za-z0-9_]*::)?safe_url\s*\(/,
    );
    if (!callMatch) continue;
    const openParen = callMatch[0].length - 1;
    const closeParen = scanBalancedParens(rhsSlice, openParen);
    if (closeParen < 0) continue;
    // Ensure nothing follows the closing `)` on the same line (no `+ untrusted`).
    const after = rhsSlice.slice(closeParen + 1);
    const lineEnd = after.indexOf("\n");
    const trailing = (lineEnd >= 0 ? after.slice(0, lineEnd) : after).trim();
    if (trailing === "" || trailing === ";") {
      vars.add(name);
    }
  }
  return vars;
}

function isSafeUrlExpr(expr, safeUrlVars) {
  const trimmed = expr.trim();
  if (isSafeUrlCall(trimmed)) return true;
  if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(trimmed) && safeUrlVars.has(trimmed)) {
    return true;
  }
  return false;
}

/**
 * Rule 5: `unsafe-html-href` (default: warn)
 * Detect `href="\{expr}"` / `src="\{expr}"` inside `<+` HTML templates
 * unless `expr` is a direct `safe_url(...)` call or local var initialized from `safe_url(...)`.
 */
function checkUnsafeHtmlHref({
  relFile,
  templates,
  sqlVars,
  htmlVars,
  fns,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  const fnSafeVars = fns.map((fn) => ({
    bodyStart: fn.bodyStart,
    bodyEnd: fn.bodyEnd,
    safeVars: findSafeUrlVars(fn.body),
  }));

  const getSafeVarsFor = (offset) => {
    for (const entry of fnSafeVars) {
      if (offset >= entry.bodyStart && offset <= entry.bodyEnd) {
        return entry.safeVars;
      }
    }
    return new Set();
  };

  for (const tpl of templates) {
    const baseName = tpl.receiver.includes(".")
      ? tpl.receiver.split(".").pop()
      : tpl.receiver;
    const isSqlVar = sqlVars.has(tpl.receiver) || sqlVars.has(baseName);
    const isHtmlVar = htmlVars.has(tpl.receiver) || htmlVars.has(baseName);

    if (isSqlVar) continue;
    if (
      !isHtmlVar &&
      !HTML_TAG_RE.test(tpl.staticText) &&
      !/\b(?:href|src|action)\s*=/i.test(tpl.staticText)
    ) {
      continue;
    }

    const safeVars = getSafeVarsFor(tpl.opIndex);
    let recentText = "";

    for (const seg of tpl.segments) {
      if (seg.kind === "text") {
        recentText = (recentText + seg.text).slice(-128);
        continue;
      }
      const attrMatch = recentText.match(UNSAFE_ATTR_PREFIX_RE);
      if (attrMatch && !isSafeUrlExpr(seg.expr, safeVars)) {
        const attr = attrMatch[1].toLowerCase();
        const line = offsetToLine(lineStarts, seg.startOffset);
        if (!isIgnored("unsafe-html-href", line, tpl.stmtLine)) {
          diagnostics.push({
            rule: "unsafe-html-href",
            severity: RULE_DEFAULT_SEVERITY["unsafe-html-href"],
            file: relFile,
            line,
            message:
              `${relFile}:${line}: Unsanitized interpolation in HTML \`${attr}\` attribute. ` +
              `HTML escaping does not block \`javascript:\` or \`data:\` URLs. ` +
              `Fix: wrap the URL with \`@http.Html::safe_url(...)\`.`,
          });
        }
      }
      recentText = "";
    }
  }

  return diagnostics;
}

/**
 * Rule 6: `no-alarm-in-init` (default: error)
 * Detect `.set_alarm(` or `.delete_alarm(` inside a Durable Object's `::init()` body.
 */
function checkNoAlarmInInit({
  relFile,
  classMethods,
  doNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  if (doNames.size === 0) return diagnostics;
  const alarmRe = /\.(set_alarm|delete_alarm)\s*\(/g;

  for (const method of classMethods) {
    if (method.kind !== "inherent" || method.methodName !== "init") continue;
    if (!doNames.has(method.className)) continue;

    alarmRe.lastIndex = 0;
    let m;
    while ((m = alarmRe.exec(method.body)) !== null) {
      const line = offsetToLine(lineStarts, method.bodyStart + m.index);
      if (isIgnored("no-alarm-in-init", line)) continue;
      diagnostics.push({
        rule: "no-alarm-in-init",
        severity: RULE_DEFAULT_SEVERITY["no-alarm-in-init"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`.${m[1]}()\` inside \`${method.className}::init()\` runs on every cold wake and eviction, ` +
          `silently resetting or canceling the alarm so it may never fire. ` +
          `Fix: schedule alarms from an RPC or \`fetch\` handler instead, ` +
          `or suppress with \`// moonflare-lint-ignore no-alarm-in-init\` if guarded intentionally.`,
      });
    }
  }

  return diagnostics;
}

/**
 * Return true if a function/method parameter list takes `DurableObjectContext`.
 */
function hasDurableObjectContextParam(rawParams) {
  return /(?:@[A-Za-z_][A-Za-z0-9_]*\.)?DurableObjectContext\b/.test(
    rawParams || "",
  );
}

/**
 * Rule 7: `no-wait-until-in-do` (default: warn)
 * Detect `.wait_until(`, `wait_until_promise(`, and `spawn_background(` inside
 * any method/impl belonging to a discovered Durable Object class or helper
 * function taking `DurableObjectContext`.
 */
function checkNoWaitUntilInDo({
  relFile,
  classMethods,
  fns,
  doNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  const waitUntilRe =
    /\.(wait_until|wait_until_promise|spawn_background)\s*\(|(?<![A-Za-z0-9_.])(wait_until_promise|spawn_background)\s*\(/g;

  const scanBody = (label, body, bodyStart) => {
    waitUntilRe.lastIndex = 0;
    let m;
    while ((m = waitUntilRe.exec(body)) !== null) {
      const callName = m[1] || m[2];
      const line = offsetToLine(lineStarts, bodyStart + m.index);
      if (isIgnored("no-wait-until-in-do", line)) continue;
      diagnostics.push({
        rule: "no-wait-until-in-do",
        severity: RULE_DEFAULT_SEVERITY["no-wait-until-in-do"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`${callName}()\` inside Durable Object \`${label}\` does not make background work durable across eviction or isolate reset. ` +
          `Fix: persist work in SQLite/KV and drive it via \`ctx.storage.set_alarm(...)\`, ` +
          `or suppress with \`// moonflare-lint-ignore no-wait-until-in-do\` for best-effort telemetry.`,
      });
    }
  };

  for (const method of classMethods) {
    if (
      !doNames.has(method.className) &&
      !hasDurableObjectContextParam(method.rawParams)
    ) {
      continue;
    }
    scanBody(method.className, method.body, method.bodyStart);
  }
  for (const fn of fns) {
    if (!hasDurableObjectContextParam(fn.rawParams)) continue;
    scanBody(fn.name, fn.body, fn.bodyStart);
  }

  return diagnostics;
}

/**
 * Rule 8: `no-delete-all-in-tx` (default: error)
 * Detect `.delete_all(` inside a `.transaction_sync(...)` callback body.
 */
function checkNoDeleteAllInTx({ relFile, masked, lineStarts, isIgnored }) {
  const diagnostics = [];
  const seenOffsets = new Set();
  const txRe = /\.transaction_sync\s*\(/g;
  const deleteAllRe = /\.delete_all\s*\(/g;
  let m;

  while ((m = txRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;

    const txStart = openParen + 1;
    const txSlice = masked.slice(txStart, closeParen);
    deleteAllRe.lastIndex = 0;
    let dm;
    while ((dm = deleteAllRe.exec(txSlice)) !== null) {
      const absOffset = txStart + dm.index;
      if (seenOffsets.has(absOffset)) continue;
      seenOffsets.add(absOffset);
      const line = offsetToLine(lineStarts, absOffset);
      if (isIgnored("no-delete-all-in-tx", line)) continue;
      diagnostics.push({
        rule: "no-delete-all-in-tx",
        severity: RULE_DEFAULT_SEVERITY["no-delete-all-in-tx"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`.delete_all()\` inside \`transaction_sync(...)\` is forbidden by Cloudflare Durable Object storage and throws at runtime. ` +
          `Fix: call \`ctx.storage.delete_all()\` outside \`transaction_sync(...)\`.`,
      });
    }
  }

  return diagnostics;
}

function escapeRegExp(str) {
  return str.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function findWorkflowStepParam(rawParams) {
  const parts = splitCallArgs(rawParams);
  for (const part of parts) {
    const m = part.match(
      /^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:@[A-Za-z_][A-Za-z0-9_]*\.)?WorkflowStep\b/,
    );
    if (m) return m[1];
  }
  if (parts.length >= 3) {
    const m = parts[2].match(/^([A-Za-z_][A-Za-z0-9_]*)/);
    if (m) return m[1];
  }
  return "step";
}

function maskRangePreservingNewlines(text, start, end) {
  let blank = "";
  for (let i = start; i < end; i++) {
    blank += text[i] === "\n" ? "\n" : " ";
  }
  return text.slice(0, start) + blank + text.slice(end);
}

/**
 * Replace the argument spans of `<stepParam>.do_step*(...)` and `<stepParam>.do*(...)`
 * calls with spaces/newlines so calls inside step closures are ignored while
 * preserving exact source offsets.
 */
function maskWorkflowStepCalls(body, stepParam) {
  const stepCallRe = new RegExp(
    `(?<![A-Za-z0-9_.])${escapeRegExp(stepParam)}\\.(?:do_step_structured|do_step_js|do_step_as|do_step|do_value|do_json|do)\\s*\\(`,
    "g",
  );
  let out = body;
  let m;
  while ((m = stepCallRe.exec(out)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(out, openParen);
    if (closeParen < 0) continue;
    out = maskRangePreservingNewlines(out, openParen + 1, closeParen);
    stepCallRe.lastIndex = closeParen + 1;
  }
  return out;
}

/**
 * Rule 9: `no-side-effects-outside-workflow-step` (default: warn)
 * Detect non-deterministic or side-effecting calls outside `step.do*(` / `step.do_step*(`
 * inside a WorkflowEntrypoint's `run()` method.
 */
function checkNoSideEffectsOutsideWorkflowStep({
  relFile,
  classMethods,
  workflowNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  if (workflowNames.size === 0) return diagnostics;

  for (const method of classMethods) {
    if (method.methodName !== "run") continue;
    if (!workflowNames.has(method.className)) continue;

    const stepParam = findWorkflowStepParam(method.rawParams);
    const outsideBody = maskWorkflowStepCalls(method.body, stepParam);

    const hits = [];
    let m;

    const printlnRe = /(?<![A-Za-z0-9_.])println\s*\(/g;
    while ((m = printlnRe.exec(outsideBody)) !== null) {
      hits.push({ offset: m.index, call: "println()" });
    }

    const fetchRe = /@(http|cf)\.fetch\s*\(/g;
    while ((m = fetchRe.exec(outsideBody)) !== null) {
      hits.push({ offset: m.index, call: `@${m[1]}.fetch()` });
    }

    const aiRunRe = /(?:@[A-Za-z_][A-Za-z0-9_]*\.)?Ai::(run_[A-Za-z0-9_]*)\s*\(/g;
    while ((m = aiRunRe.exec(outsideBody)) !== null) {
      hits.push({ offset: m.index, call: `Ai::${m[1]}()` });
    }

    const nowMsRe = /@workers\.now_ms\s*\(/g;
    while ((m = nowMsRe.exec(outsideBody)) !== null) {
      hits.push({ offset: m.index, call: "@workers.now_ms()" });
    }

    const uuidRe = /@(?:cf|cf_sys)\.crypto\s*\(\s*\)\s*\.random_uuid\s*\(/g;
    while ((m = uuidRe.exec(outsideBody)) !== null) {
      hits.push({ offset: m.index, call: "crypto().random_uuid()" });
    }

    const methodRe =
      /\.(put|put_text|put_bytes|put_json|put_value|put_stream|delete|delete_key|delete_keys|send|send_value|send_batch|send_batch_values|send_email|run_query|batch|exec)\s*\(/g;
    while ((m = methodRe.exec(outsideBody)) !== null) {
      hits.push({ offset: m.index, call: `.${m[1]}()` });
    }

    hits.sort((a, b) => a.offset - b.offset);

    for (const hit of hits) {
      const line = offsetToLine(lineStarts, method.bodyStart + hit.offset);
      if (isIgnored("no-side-effects-outside-workflow-step", line)) continue;
      diagnostics.push({
        rule: "no-side-effects-outside-workflow-step",
        severity: RULE_DEFAULT_SEVERITY["no-side-effects-outside-workflow-step"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Side-effecting or non-deterministic call \`${hit.call}\` outside a \`${stepParam}.do_step(...)\` callback in Workflow \`${method.className}::run()\`. ` +
          `Cloudflare Workflows replay \`run()\` from the top on every resume, so side effects outside a step will execute repeatedly. ` +
          `Fix: wrap the operation in \`${stepParam}.do_step("step-name", async fn(_ctx) { ... })\` (or suppress with \`// moonflare-lint-ignore no-side-effects-outside-workflow-step\`).`,
      });
    }
  }

  return diagnostics;
}

/**
 * Collect declared trigger types (`"scheduled"`, `"queue"`, `"email"`, `"fetch"`, `"connect"`)
 * from `workerConfig`. Returns `null` when no triggers metadata is present.
 */
export function collectDeclaredTriggers(workerConfig) {
  if (!workerConfig || typeof workerConfig !== "object") return null;
  const list = Array.isArray(workerConfig.worker?.triggers)
    ? workerConfig.worker.triggers
    : Array.isArray(workerConfig.triggers)
      ? workerConfig.triggers
      : null;
  if (!list) return null;
  const set = new Set();
  for (const t of list) {
    if (t && typeof t.type === "string") set.add(t.type);
  }
  return set;
}

/**
 * Rule 10: `no-ws-accept-in-do` (default: error)
 * Detect `ws.accept()` inside a Durable Object method or `DurableObjectContext` helper.
 */
function checkNoWsAcceptInDo({
  relFile,
  classMethods,
  fns,
  doNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  const acceptRe = /\.accept\s*\(\s*\)/g;

  const scanBody = (label, body, bodyStart) => {
    acceptRe.lastIndex = 0;
    let m;
    while ((m = acceptRe.exec(body)) !== null) {
      const line = offsetToLine(lineStarts, bodyStart + m.index);
      if (isIgnored("no-ws-accept-in-do", line)) continue;
      diagnostics.push({
        rule: "no-ws-accept-in-do",
        severity: RULE_DEFAULT_SEVERITY["no-ws-accept-in-do"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`.accept()\` inside Durable Object \`${label}\` bypasses the WebSocket Hibernation API and prevents the DO from hibernating. ` +
          `Fix: use \`ctx.accept_websocket(ws, ...)\` instead.`,
      });
    }
  };

  for (const method of classMethods) {
    if (
      !doNames.has(method.className) &&
      !hasDurableObjectContextParam(method.rawParams)
    ) {
      continue;
    }
    scanBody(method.className, method.body, method.bodyStart);
  }
  for (const fn of fns) {
    if (!hasDurableObjectContextParam(fn.rawParams)) continue;
    scanBody(fn.name, fn.body, fn.bodyStart);
  }

  return diagnostics;
}

/**
 * Rule 11: `no-set-ws-auto-response-in-fetch` (default: warn)
 * Detect `.set_websocket_auto_response(` inside DO `fetch()` instead of `init()`.
 */
function checkNoSetWsAutoResponseInFetch({
  relFile,
  classMethods,
  doNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  if (doNames.size === 0) return diagnostics;
  const autoRe = /\.set_websocket_auto_response\s*\(/g;

  for (const method of classMethods) {
    if (method.methodName !== "fetch") continue;
    if (!doNames.has(method.className)) continue;

    autoRe.lastIndex = 0;
    let m;
    while ((m = autoRe.exec(method.body)) !== null) {
      const line = offsetToLine(lineStarts, method.bodyStart + m.index);
      if (isIgnored("no-set-ws-auto-response-in-fetch", line)) continue;
      diagnostics.push({
        rule: "no-set-ws-auto-response-in-fetch",
        severity: RULE_DEFAULT_SEVERITY["no-set-ws-auto-response-in-fetch"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`.set_websocket_auto_response()\` inside \`${method.className}::fetch()\` reconfigures the global DO auto-response on every upgrade. ` +
          `Fix: call \`ctx.set_websocket_auto_response(...)\` once in \`${method.className}::init()\`.`,
      });
    }
  }

  return diagnostics;
}

/**
 * Rule 12: `do-ws-close-missing-reply` (default: warn)
 * Detect `impl DurableObject for <Cls> with web_socket_close` that never calls
 * `.close(` or `.acknowledge_close(`.
 */
function checkDoWsCloseMissingReply({
  relFile,
  classMethods,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  for (const method of classMethods) {
    if (
      method.kind !== "trait" ||
      method.traitName !== "DurableObject" ||
      method.methodName !== "web_socket_close"
    ) {
      continue;
    }
    if (/\.(close|acknowledge_close)\s*\(/.test(method.body)) continue;
    const line = offsetToLine(lineStarts, method.bodyStart);
    if (isIgnored("do-ws-close-missing-reply", line)) continue;
    diagnostics.push({
      rule: "do-ws-close-missing-reply",
      severity: RULE_DEFAULT_SEVERITY["do-ws-close-missing-reply"],
      file: relFile,
      line,
      message:
        `${relFile}:${line}: \`${method.className}::web_socket_close\` does not call \`.close(...)\` or \`.acknowledge_close(...)\`, which can leave the WebSocket close handshake hanging. ` +
        `Fix: reply with \`ws.close(code~, reason~)\` (or \`ws.acknowledge_close(...)\`).`,
    });
  }
  return diagnostics;
}

const DO_BLOCK_EXT_IO_RE =
  /@(?:http|cf)\.fetch\s*\(|\.(?:put_text|put_bytes|put_json|put_value|put_stream|delete_key|delete_keys|run_query|prepare)\s*\(/;

/**
 * Rule 13: `do-block-concurrency-in-hot-path` (default: warn)
 * Detect `.block_concurrency_while(` inside DO `fetch` / `web_socket_message` / RPC
 * or wrapping external fetch / R2 / D1 awaits.
 */
function checkDoBlockConcurrencyInHotPath({
  relFile,
  classMethods,
  doNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  if (doNames.size === 0) return diagnostics;
  const blockRe = /\.block_concurrency_while\s*\(/g;

  for (const method of classMethods) {
    if (!doNames.has(method.className)) continue;
    const isInit =
      method.kind === "inherent" &&
      (method.methodName === "init" || method.methodName === "new");
    const isHotPath =
      !isInit &&
      (method.methodName === "fetch" ||
        method.methodName === "web_socket_message" ||
        method.kind === "inherent");

    blockRe.lastIndex = 0;
    let m;
    while ((m = blockRe.exec(method.body)) !== null) {
      const openParen = m.index + m[0].length - 1;
      const closeParen = scanBalancedParens(method.body, openParen);
      const callbackBody =
        closeParen >= 0 ? method.body.slice(openParen + 1, closeParen) : "";
      const wrapsExternalIo = DO_BLOCK_EXT_IO_RE.test(callbackBody);
      if (!isHotPath && !wrapsExternalIo) continue;

      const line = offsetToLine(lineStarts, method.bodyStart + m.index);
      if (isIgnored("do-block-concurrency-in-hot-path", line)) continue;
      const reason = wrapsExternalIo
        ? "wraps external fetch/R2/D1 I/O, stalling every concurrent request to this DO"
        : `runs inside hot-path method \`${method.className}::${method.methodName}\`, serializing all concurrent requests`;
      diagnostics.push({
        rule: "do-block-concurrency-in-hot-path",
        severity: RULE_DEFAULT_SEVERITY["do-block-concurrency-in-hot-path"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`.block_concurrency_while()\` ${reason}. ` +
          `Fix: move one-time schema/state initialization into \`${method.className}::init()\` and keep external I/O outside \`block_concurrency_while(...)\`.`,
      });
    }
  }

  return diagnostics;
}

const SINGLETON_DO_NAMES = new Set(["global", "default", "singleton", "main"]);

/**
 * Rule 14: `do-global-singleton` (default: warn)
 * Detect `.get_by_name("global" | "default" | "singleton" | "main")`.
 */
function checkDoGlobalSingleton({
  relFile,
  source,
  masked,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  const getByNameRe = /\.get_by_name\s*\(/g;
  let m;
  while ((m = getByNameRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    if (args.length === 0) continue;
    const literal = parsePlainStringLiteral(args[0]);
    if (literal === null) continue;
    if (!SINGLETON_DO_NAMES.has(literal.toLowerCase())) continue;

    const line = offsetToLine(lineStarts, m.index);
    if (isIgnored("do-global-singleton", line)) continue;
    diagnostics.push({
      rule: "do-global-singleton",
      severity: RULE_DEFAULT_SEVERITY["do-global-singleton"],
      file: relFile,
      line,
      message:
        `${relFile}:${line}: \`.get_by_name("${literal}")\` routes traffic to a single global Durable Object instance, creating a throughput bottleneck. ` +
        `Fix: shard by tenant, user, room, or resource ID (or suppress with \`// moonflare-lint-ignore do-global-singleton\` if intentionally single-instance).`,
    });
  }
  return diagnostics;
}

const ALARM_SIDE_EFFECT_RE =
  /@(?:http|cf)\.fetch\s*\(|\.(?:send|send_value|send_batch|send_batch_values|send_email|put|put_text|put_bytes|put_json|put_value|put_stream|delete|delete_key|delete_keys|run_query|batch|exec|exec_query|exec_query_raw|exec_raw|rpc)\s*\(/;

/**
 * Rule 15: `do-alarm-ack-before-work` (default: warn)
 * Detect `.delete_alarm(` inside DO `alarm()` followed by external work / side
 * effects (ignoring early-exit guards like `delete_alarm(); return`).
 */
function checkDoAlarmAckBeforeWork({
  relFile,
  classMethods,
  doNames,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  if (doNames.size === 0) return diagnostics;
  const delAlarmRe = /\.delete_alarm\s*\(/g;

  for (const method of classMethods) {
    if (method.methodName !== "alarm") continue;
    if (!doNames.has(method.className)) continue;

    delAlarmRe.lastIndex = 0;
    let m;
    while ((m = delAlarmRe.exec(method.body)) !== null) {
      const openParen = m.index + m[0].length - 1;
      const closeParen = scanBalancedParens(method.body, openParen);
      if (closeParen < 0) continue;

      const rest = method.body.slice(closeParen + 1);
      // Skip whitespace and semicolons to inspect the immediate next statement.
      let k = 0;
      while (k < rest.length && /[\s;]/.test(rest[k])) k++;
      if (/^return\b/.test(rest.slice(k))) continue;

      // Scan forward until the end of the enclosing block (depth < 0) or method end.
      let depth = 0;
      let endIdx = rest.length;
      for (let i = 0; i < rest.length; i++) {
        if (rest[i] === "{") depth++;
        else if (rest[i] === "}") {
          if (depth === 0) {
            endIdx = i;
            break;
          }
          depth--;
        }
      }
      const afterInBlock = rest.slice(0, endIdx);
      if (!ALARM_SIDE_EFFECT_RE.test(afterInBlock)) continue;

      const line = offsetToLine(lineStarts, method.bodyStart + m.index);
      if (isIgnored("do-alarm-ack-before-work", line)) continue;
      diagnostics.push({
        rule: "do-alarm-ack-before-work",
        severity: RULE_DEFAULT_SEVERITY["do-alarm-ack-before-work"],
        file: relFile,
        line,
        message:
          `${relFile}:${line}: Calling \`.delete_alarm()\` in \`${method.className}::alarm()\` before subsequent async work/side effects risks dropping the job if the work throws or the isolate restarts. ` +
          `Fix: perform the work first, then call \`.delete_alarm()\` at the end (or only inside an early \`return\` guard).`,
      });
    }
  }

  return diagnostics;
}

/**
 * Rule 16: `router-mount-param-prefix` (default: error)
 * Detect `:` or `*` in `Router::mount(prefix, ...)` prefix literal.
 */
function checkRouterMountParamPrefix({
  relFile,
  source,
  masked,
  lineStarts,
  isIgnored,
}) {
  const diagnostics = [];
  const mountRe = /\.mount\s*\(/g;
  let m;
  while ((m = mountRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    if (args.length < 1) continue;
    const prefix = parsePlainStringLiteral(args[0]);
    if (prefix === null || !/[:*]/.test(prefix)) continue;

    const line = offsetToLine(lineStarts, m.index);
    if (isIgnored("router-mount-param-prefix", line)) continue;
    diagnostics.push({
      rule: "router-mount-param-prefix",
      severity: RULE_DEFAULT_SEVERITY["router-mount-param-prefix"],
      file: relFile,
      line,
      message:
        `${relFile}:${line}: \`Router::mount("${prefix}", ...)\` prefix must be a static path segment without \`:\` params or \`*\` wildcards. ` +
        `Fix: mount on a static prefix (e.g. \`"/api/v1"\`) and declare dynamic params inside the sub-router.`,
    });
  }
  return diagnostics;
}

const TRIGGER_HANDLERS = new Set(["queue", "scheduled", "email"]);

/**
 * Rule 17: `missing-config-trigger` (default: warn)
 * When `worker.triggers` is parsed from `cloudflare.config.ts`, warn if
 * `pub [async] fn queue`/`scheduled`/`email` is exported without a matching trigger.
 */
function checkMissingConfigTrigger({
  relFile,
  fns,
  declaredTriggers,
  lineStarts,
  isIgnored,
}) {
  if (!declaredTriggers) return [];
  const diagnostics = [];
  for (const fn of fns) {
    if (!fn.isPub || !TRIGGER_HANDLERS.has(fn.name)) continue;
    if (declaredTriggers.has(fn.name)) continue;
    const line = offsetToLine(lineStarts, fn.bodyStart);
    if (isIgnored("missing-config-trigger", line)) continue;
    diagnostics.push({
      rule: "missing-config-trigger",
      severity: RULE_DEFAULT_SEVERITY["missing-config-trigger"],
      file: relFile,
      line,
      message:
        `${relFile}:${line}: Exported handler \`${fn.name}()\` has no matching \`triggers.${fn.name}(...)\` entry in \`cloudflare.config.ts\`. ` +
        `Fix: add \`triggers.${fn.name}(...)\` to \`worker.triggers\` in \`cloudflare.config.ts\`, ` +
        `or suppress with \`// moonflare-lint-ignore missing-config-trigger\`.`,
    });
  }
  return diagnostics;
}

/**
 * Lint a single MoonBit source string.
 *
 * @param {object} params
 * @param {string} params.source
 * @param {string} params.file
 * @param {Set<string> | null} [params.declaredBindings]
 * @param {Set<string> | null} [params.declaredTriggers]
 * @param {Iterable<string> | null} [params.durableObjectNames]
 * @param {Iterable<string> | null} [params.workflowNames]
 * @returns {Array<{ rule: string, severity: "error" | "warn", file: string, line: number, message: string }>}
 */
export function lintMoonbitSource({
  source,
  file,
  declaredBindings = null,
  declaredTriggers = null,
  durableObjectNames = null,
  workflowNames = null,
}) {
  const relFile = file;
  const masked = maskMoonbitLiteralsAndComments(source, { preserveOffsets: true });
  const lineStarts = buildLineStarts(source);
  const isIgnored = buildIgnoreChecker(source);
  const templates = findAppendTemplates(source, masked, lineStarts);
  const { sqlVars, htmlVars } = findBuilderVars(masked);
  const fns = findTopLevelFunctions(masked, source);
  const classMethods = findClassMethods(masked, source);
  const discovered = discoverEntrypointClasses(masked);

  const doNames = new Set(discovered.durableObjectNames);
  if (durableObjectNames) {
    for (const name of durableObjectNames) doNames.add(name);
  }
  const wfNames = new Set(discovered.workflowNames);
  if (workflowNames) {
    for (const name of workflowNames) wfNames.add(name);
  }

  const diagnostics = [
    ...checkSqlQuoteInterpolation({
      relFile,
      source,
      masked,
      templates,
      sqlVars,
      htmlVars,
      lineStarts,
      isIgnored,
    }),
    ...checkNoUnwrapPanic({ relFile, masked, lineStarts, isIgnored }),
    ...checkUnknownBinding({
      relFile,
      source,
      masked,
      lineStarts,
      declaredBindings,
      isIgnored,
    }),
    ...checkRouterInFetch({ relFile, fns, lineStarts, isIgnored }),
    ...checkUnsafeHtmlHref({
      relFile,
      templates,
      sqlVars,
      htmlVars,
      fns,
      lineStarts,
      isIgnored,
    }),
    ...checkNoAlarmInInit({
      relFile,
      classMethods,
      doNames,
      lineStarts,
      isIgnored,
    }),
    ...checkNoWaitUntilInDo({
      relFile,
      classMethods,
      fns,
      doNames,
      lineStarts,
      isIgnored,
    }),
    ...checkNoDeleteAllInTx({
      relFile,
      masked,
      lineStarts,
      isIgnored,
    }),
    ...checkNoSideEffectsOutsideWorkflowStep({
      relFile,
      classMethods,
      workflowNames: wfNames,
      lineStarts,
      isIgnored,
    }),
    ...checkNoWsAcceptInDo({
      relFile,
      classMethods,
      fns,
      doNames,
      lineStarts,
      isIgnored,
    }),
    ...checkNoSetWsAutoResponseInFetch({
      relFile,
      classMethods,
      doNames,
      lineStarts,
      isIgnored,
    }),
    ...checkDoWsCloseMissingReply({
      relFile,
      classMethods,
      lineStarts,
      isIgnored,
    }),
    ...checkDoBlockConcurrencyInHotPath({
      relFile,
      classMethods,
      doNames,
      lineStarts,
      isIgnored,
    }),
    ...checkDoGlobalSingleton({
      relFile,
      source,
      masked,
      lineStarts,
      isIgnored,
    }),
    ...checkDoAlarmAckBeforeWork({
      relFile,
      classMethods,
      doNames,
      lineStarts,
      isIgnored,
    }),
    ...checkRouterMountParamPrefix({
      relFile,
      source,
      masked,
      lineStarts,
      isIgnored,
    }),
    ...checkMissingConfigTrigger({
      relFile,
      fns,
      declaredTriggers,
      lineStarts,
      isIgnored,
    }),
  ];

  diagnostics.sort((a, b) => a.line - b.line || a.rule.localeCompare(b.rule));
  return diagnostics;
}

/**
 * Collect non-test, non-generated `.mbt` source files belonging to the Worker's
 * package(s) inside `moduleRoot`.
 */
export function collectWorkerSourceFiles({
  pkgDir,
  moduleRoot = null,
  watchFiles = [],
}) {
  const resolvedRoot = moduleRoot ? path.resolve(moduleRoot) : null;
  const seen = new Set();
  const files = [];

  const isEligible = (filePath) => {
    const abs = path.resolve(filePath);
    if (seen.has(abs)) return false;
    const base = path.basename(abs);
    if (!base.endsWith(".mbt")) return false;
    if (base.endsWith("_test.mbt")) return false;
    if (base.endsWith("_wbtest.mbt")) return false;
    if (base.endsWith(".generated.mbt")) return false;
    const norm = abs.replace(/\\/g, "/");
    if (norm.includes("/_build/") || norm.includes("/.mooncakes/")) return false;
    if (resolvedRoot) {
      const rel = path.relative(resolvedRoot, abs);
      if (rel.startsWith("..") || path.isAbsolute(rel)) return false;
    }
    if (!fs.existsSync(abs)) return false;
    seen.add(abs);
    return true;
  };

  for (const f of listMoonbitSources(pkgDir)) {
    if (isEligible(f)) files.push(path.resolve(f));
  }
  for (const f of watchFiles) {
    if (isEligible(f)) files.push(path.resolve(f));
  }

  files.sort();
  return files;
}

/**
 * Run all 9 lint rules across a Worker's source package(s), applying the
 * configured `mode` (`"default" | "warn" | "error" | "off"`).
 *
 * @param {object} params
 * @param {string} params.pkgDir
 * @param {string | null} [params.moduleRoot]
 * @param {string[]} [params.watchFiles]
 * @param {object | null} [params.workerConfig]
 * @param {Iterable<string> | null} [params.durableObjectNames]
 * @param {Iterable<string> | null} [params.workflowNames]
 * @param {"default" | "warn" | "error" | "off"} [params.mode]
 * @param {(msg: string) => void} [params.warn]
 * @returns {{
 *   diagnostics: Array<{ rule: string, severity: "error" | "warn", file: string, line: number, message: string }>,
 *   errors: Array<{ rule: string, severity: "error" | "warn", file: string, line: number, message: string }>,
 *   warnings: Array<{ rule: string, severity: "error" | "warn", file: string, line: number, message: string }>,
 * }}
 */
export function runBuildLints({
  pkgDir,
  moduleRoot = null,
  watchFiles = [],
  workerConfig = null,
  durableObjectNames = null,
  workflowNames = null,
  mode = "default",
  warn = null,
}) {
  const resolvedMode = normalizeLintMode(mode);
  if (resolvedMode === "off") {
    return { diagnostics: [], errors: [], warnings: [] };
  }

  const declaredBindings = collectDeclaredBindings(workerConfig);
  const declaredTriggers = collectDeclaredTriggers(workerConfig);
  const files = collectWorkerSourceFiles({ pkgDir, moduleRoot, watchFiles });
  const displayBase = moduleRoot ? path.resolve(moduleRoot) : path.resolve(pkgDir);

  const loaded = files.map((absFile) => {
    const source = fs.readFileSync(absFile, "utf8");
    const rel = path.relative(displayBase, absFile).split(path.sep).join("/");
    const masked = maskMoonbitLiteralsAndComments(source, { preserveOffsets: true });
    return { absFile, rel: rel || path.basename(absFile), source, masked };
  });

  const doNames = new Set(durableObjectNames || []);
  const wfNames = new Set(workflowNames || []);
  for (const entry of loaded) {
    const found = discoverEntrypointClasses(entry.masked);
    for (const name of found.durableObjectNames) doNames.add(name);
    for (const name of found.workflowNames) wfNames.add(name);
  }

  const diagnostics = [];
  for (const entry of loaded) {
    const fileDiags = lintMoonbitSource({
      source: entry.source,
      file: entry.rel,
      declaredBindings,
      declaredTriggers,
      durableObjectNames: doNames,
      workflowNames: wfNames,
    });
    for (const d of fileDiags) {
      const effectiveSeverity =
        resolvedMode === "warn"
          ? "warn"
          : resolvedMode === "error"
            ? "error"
            : d.severity;
      diagnostics.push({ ...d, severity: effectiveSeverity });
    }
  }

  const errors = diagnostics.filter((d) => d.severity === "error");
  const warnings = diagnostics.filter((d) => d.severity === "warn");

  if (typeof warn === "function") {
    for (const w of warnings) {
      warn(`[moonflare/lint] (${w.rule}) ${w.message} ${AGENT_GUIDE_POINTER}`);
    }
  }

  if (errors.length > 0) {
    const formatted = errors
      .map((e) => `  - [${e.rule}] ${e.message}`)
      .join("\n");
    throw new Error(
      `[moonflare/vite] Build lint failed with ${errors.length} error(s):\n${formatted}\n${AGENT_GUIDE_POINTER}`,
    );
  }

  return { diagnostics, errors, warnings };
}

export { KNOWN_RULES };
