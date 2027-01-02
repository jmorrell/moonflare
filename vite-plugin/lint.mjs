/**
 * Build-time static lint checks for Moonflare Workers (`moonflare/vite`).
 *
 * Five high-signal rules over non-test, non-generated `.mbt` source files:
 *  1. `sql-quote-interpolation` (error) — `\{...}` inside SQL single quotes in `<+`
 *  2. `no-unwrap-panic`          (warn)  — `.unwrap()` and `panic()` calls
 *  3. `unknown-binding`          (error) — string-literal binding/var lookups absent from config
 *  4. `router-in-fetch`          (warn)  — `@router.Router::new()` / `@router.new()` inside `fetch`
 *  5. `unsafe-html-href`         (warn)  — `href="\{...}"` / `src="\{...}"` without `safe_url(...)`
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
};

const KNOWN_RULES = new Set(Object.keys(RULE_DEFAULT_SEVERITY));

export const AGENT_GUIDE_POINTER =
  "Agent guide: node_modules/moonflare/skills/moonflare/SKILL.md";

const SQL_KEYWORD_RE =
  /\b(?:SELECT|INSERT|UPDATE|DELETE|WHERE|AND|OR|SET|VALUES|HAVING|ORDER\s+BY|GROUP\s+BY)\b/i;

const HTML_TAG_RE = /<!doctype\b|<\/?[a-zA-Z][a-zA-Z0-9-]*(?:\s|>|\/|$)/i;

const UNSAFE_ATTR_PREFIX_RE = /\b(href|src)\s*=\s*["']\s*$/i;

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
 * Extract the range `[bodyStart, bodyEnd]` for top-level function definitions
 * in `masked`. Returns an array of `{ name, isPub, bodyStart, bodyEnd, body }`.
 */
function findTopLevelFunctions(masked) {
  const fns = [];
  const fnRe =
    /^(?:(pub(?:\([^)]*\))?)\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/gm;
  let m;
  while ((m = fnRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;

    // Locate the opening `{` of the function body (skip return/raise annotations).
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
        masked.slice(i + 1).match(/^(?:\/\/\/\||(?:pub|priv|fn|let|struct|enum|impl|trait)\b)/)
      ) {
        break;
      }
      i++;
    }
    if (openBrace < 0) continue;

    const body = extractBalancedBlock(masked, openBrace, "{", "}");
    if (body === null) continue;
    const bodyStart = openBrace + 1;
    const bodyEnd = bodyStart + body.length;

    fns.push({
      name: m[2],
      isPub: Boolean(m[1]),
      bodyStart,
      bodyEnd,
      body,
    });
  }
  return fns;
}

/**
 * Rule 1: `sql-quote-interpolation` (default: error)
 * Detect `\{...}` inside SQL single quotes inside `<+` templates.
 */
function checkSqlQuoteInterpolation({
  relFile,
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

  // 3. `assets(env, binding="NAME")`
  const assetsRe = /(?<![A-Za-z0-9_])assets\s*\(/g;
  while ((m = assetsRe.exec(masked)) !== null) {
    const prev = prevWordBefore(masked, m.index);
    if (prev === "fn" || prev === "pub") continue;
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    for (const arg of args) {
      const bm = arg.match(/^binding\s*=\s*([\s\S]+)$/);
      if (!bm) continue;
      const binding = parsePlainStringLiteral(bm[1]);
      if (binding !== null) checkName(m.index, binding, "binding");
    }
  }

  // 4. `.var_required("NAME")` / `.var_opt("NAME")` / `.var_json("NAME")`
  const varRe = /\.(var_required|var_opt|var_json)\s*\(/g;
  while ((m = varRe.exec(masked)) !== null) {
    const openParen = m.index + m[0].length - 1;
    const closeParen = scanBalancedParens(masked, openParen);
    if (closeParen < 0) continue;
    const args = splitCallArgs(source.slice(openParen + 1, closeParen));
    if (args.length < 1) continue;
    const varName = parsePlainStringLiteral(args[0]);
    if (varName !== null) checkName(m.index, varName, "var");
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
      !/\b(?:href|src)\s*=/i.test(tpl.staticText)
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
 * Lint a single MoonBit source string.
 *
 * @param {object} params
 * @param {string} params.source
 * @param {string} params.file
 * @param {Set<string> | null} [params.declaredBindings]
 * @returns {Array<{ rule: string, severity: "error" | "warn", file: string, line: number, message: string }>}
 */
export function lintMoonbitSource({ source, file, declaredBindings = null }) {
  const relFile = file;
  const masked = maskMoonbitLiteralsAndComments(source, { preserveOffsets: true });
  const lineStarts = buildLineStarts(source);
  const isIgnored = buildIgnoreChecker(source);
  const templates = findAppendTemplates(source, masked, lineStarts);
  const { sqlVars, htmlVars } = findBuilderVars(masked);
  const fns = findTopLevelFunctions(masked);

  const diagnostics = [
    ...checkSqlQuoteInterpolation({
      relFile,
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
 * Run all 5 lint rules across a Worker's source package(s), applying the
 * configured `mode` (`"default" | "warn" | "error" | "off"`).
 *
 * @param {object} params
 * @param {string} params.pkgDir
 * @param {string | null} [params.moduleRoot]
 * @param {string[]} [params.watchFiles]
 * @param {object | null} [params.workerConfig]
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
  mode = "default",
  warn = null,
}) {
  const resolvedMode = normalizeLintMode(mode);
  if (resolvedMode === "off") {
    return { diagnostics: [], errors: [], warnings: [] };
  }

  const declaredBindings = collectDeclaredBindings(workerConfig);
  const files = collectWorkerSourceFiles({ pkgDir, moduleRoot, watchFiles });
  const displayBase = moduleRoot ? path.resolve(moduleRoot) : path.resolve(pkgDir);

  const diagnostics = [];
  for (const absFile of files) {
    const source = fs.readFileSync(absFile, "utf8");
    const rel = path.relative(displayBase, absFile).split(path.sep).join("/");
    const fileDiags = lintMoonbitSource({
      source,
      file: rel || path.basename(absFile),
      declaredBindings,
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
