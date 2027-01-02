/**
 * `.mbti` (MoonBit compiler interface) discovery for Moonflare Vite plugins.
 *
 * Parses `pkg.generated.mbti` files (MoonBit v1.0-rc2 syntax) to discover:
 *  - top-level handlers: `fetch` (incl. `AppEnv` vs `@workers.Env`), `scheduled`,
 *    `queue`, `tail`, `email`, `register`
 *  - struct-based `DurableObject`s (local and re-exported via `pub using @pkg { type Name }`)
 *    plus their RPC methods and trait lifecycle hooks (`fetch`/`alarm`/`web_socket_*`)
 *  - struct-based `WorkerEntrypoint`s plus their RPC methods
 *  - struct-based `WorkflowEntrypoint`s plus validation of their `run` method
 *
 * Falls back to `.mbt` source parsing when `pkg.generated.mbti` is not present
 * yet. **The `.mbt` source is authoritative**: a stale `.mbti` never resurrects
 * deleted methods or overrides parameter/return types; it only enriches the
 * resolution of type names (e.g. bare `Json` → `@json.Json`) for methods that
 * are still present in source.
 */

import fs from "node:fs";
import path from "node:path";
import {
  extractBalancedBlock,
  findCloudflareConfig,
  maskInactiveTargetItems,
  maskMoonbitLiteralsAndComments,
  scanBalancedParens,
  skipJsString,
  splitTopLevelCommas,
  stripMoonbitComments,
} from "./shared.mjs";

/**
 * Token-aware search for `key: { ... }` at top level of a comment-stripped
 * `moon.pkg`, skipping string literals. Returns the block body or `null`.
 */
function findBlockAfterKey(text, key) {
  let i = 0;
  const n = text.length;
  const isIdentChar = (ch) => /[A-Za-z0-9_$]/.test(ch || "");
  while (i < n) {
    const ch = text[i];
    if (ch === '"' || ch === "'" || ch === "`") {
      const quote = ch;
      i++;
      while (i < n) {
        if (text[i] === "\\") {
          i += 2;
          continue;
        }
        if (text[i] === quote) {
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    if (text.startsWith(key, i) && !isIdentChar(text[i - 1])) {
      let j = i + key.length;
      while (j < n && /\s/.test(text[j])) j++;
      if (text[j] === ":") {
        j++;
        while (j < n && /\s/.test(text[j])) j++;
        if (text[j] === "{") return extractBalancedBlock(text, j);
      }
    }
    i++;
  }
  return null;
}

/**
 * Evaluate a parsed `moon.pkg` `targets` entry expression against `target`.
 * Supports positive arrays (`["js"]`), negative arrays
 * (`["not", "native"]`), and nested boolean expressions
 * (`["and", ...]`, `["or", ...]`).
 */
function evalMoonPkgTargetExpr(expr, target) {
  if (typeof expr === "string") return expr === target;
  if (!Array.isArray(expr) || expr.length === 0) return false;
  if (expr[0] === "not") {
    return !expr.slice(1).some((sub) => evalMoonPkgTargetExpr(sub, target));
  }
  if (expr[0] === "and") {
    return expr.slice(1).every((sub) => evalMoonPkgTargetExpr(sub, target));
  }
  if (expr[0] === "or") {
    return expr.slice(1).some((sub) => evalMoonPkgTargetExpr(sub, target));
  }
  return expr.some((sub) => evalMoonPkgTargetExpr(sub, target));
}

function listMbtFiles(dir, target) {
  const targetMap = target ? parseMoonPkgTargets(dir) : null;
  try {
    return fs
      .readdirSync(dir, { withFileTypes: true })
      .filter(
        (e) =>
          e.isFile() &&
          e.name.endsWith(".mbt") &&
          !e.name.endsWith("_test.mbt") &&
          !e.name.endsWith("_wbtest.mbt"),
      )
      .filter((e) => {
        if (!targetMap) return true;
        const expr = targetMap.get(e.name);
        // A file listed in `options(targets: { ... })` is only included when its
        // target expression matches the current target; unlisted files apply to
        // every target.
        return !expr || evalMoonPkgTargetExpr(expr, target);
      })
      .map((e) => path.join(dir, e.name));
  } catch {
    return [];
  }
}

/**
 * Parse `options(targets: { "file.mbt": ["js"], ... })` (single-line or
 * multi-line, positive or `["not", ...]` negative arrays) from `moon.pkg` into
 * a `Map<fileName, TargetExpr>`.
 */
function parseMoonPkgTargets(pkgDir) {
  const map = new Map();
  const pkgFile = path.join(pkgDir, "moon.pkg");
  if (!fs.existsSync(pkgFile)) return map;
  const clean = stripMoonbitComments(fs.readFileSync(pkgFile, "utf8"));
  const body = findBlockAfterKey(clean, "targets");
  if (body === null) return map;

  const entryRe = /"([^"]+\.mbt)"\s*:\s*\[/g;
  let e;
  while ((e = entryRe.exec(body)) !== null) {
    const openBracket = e.index + e[0].length - 1;
    const inner = extractBalancedBlock(body, openBracket, "[", "]");
    if (inner === null) break;
    const jsonLike = `[${inner}]`.replace(/,\s*([\]}])/g, "$1");
    let parsed = null;
    try {
      parsed = JSON.parse(jsonLike);
    } catch {
      parsed = [...inner.matchAll(/"([^"]+)"/g)].map((x) => x[1]);
    }
    if (Array.isArray(parsed)) {
      map.set(e[1], parsed);
    }
    entryRe.lastIndex = openBracket + inner.length + 2;
  }
  return map;
}

/** Mask literals/comments, then blank out `#cfg`-gated items for other targets. */
function prepareSourceForDiscovery(source, target) {
  const masked = maskMoonbitLiteralsAndComments(source);
  return target ? maskInactiveTargetItems(masked, target) : masked;
}

function cleanReturnType(raw) {
  if (!raw) return "Unit";
  return raw
    .trim()
    .replace(/\s+(?:raise|noraise)\b.*$/, "")
    .trim();
}

function countChar(text, ch) {
  let n = 0;
  for (let i = 0; i < text.length; i++) if (text[i] === ch) n++;
  return n;
}

/**
 * Parse a single `.mbti` `pub [async] fn ...` declaration line (which is always
 * single-line) into structured fields, using a balanced-paren scanner so tuple
 * (`(String, Int32)`) and function (`async () -> T`) parameter types parse
 * cleanly.
 */
function parseFnDecl(line) {
  const m = line.match(
    /^pub\s+(async\s+)?fn(?:\[([^\]]*)\])?\s+([A-Za-z_][A-Za-z0-9_]*)(?:::([A-Za-z_][A-Za-z0-9_]*))?\s*\(/,
  );
  if (!m) return null;
  const async = Boolean(m[1]);
  const generic = Boolean(m[2]);
  const typeName = m[3];
  const methodName = m[4] || null;
  const openIdx = m.index + m[0].length - 1;
  const closeIdx = scanBalancedParens(line, openIdx);
  if (closeIdx < 0) return null;
  const paramsRaw = line.slice(openIdx + 1, closeIdx);
  const params = splitTopLevelCommas(paramsRaw)
    .map((p) => p.trim())
    .filter(Boolean);
  const tail = line.slice(closeIdx + 1).trim();
  let returnType = "Unit";
  const arrowIdx = tail.indexOf("->");
  if (arrowIdx >= 0) returnType = tail.slice(arrowIdx + 2);
  returnType = cleanReturnType(returnType);
  return { async, generic, struct: typeName, name: methodName, params, returnType };
}

/**
 * Parse a `pkg.generated.mbti` file into a structured object.
 */
export function parseMbti(text) {
  const result = {
    package: null,
    values: [], // { name, async, generic, params: [typeStr], returnType }
    methods: [], // { struct, name, async, generic, params: [typeStr], returnType }
    impls: [], // { trait, struct }
    structs: [], // [name]
    enums: [], // [name]
    using: [], // { alias, types: [name] }
  };

  const lines = text.split(/\r?\n/);
  let inBody = false; // inside a struct/trait/enum body
  let braceDepth = 0;

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || line.startsWith("//")) continue;

    if (inBody) {
      braceDepth += countChar(line, "{") - countChar(line, "}");
      if (braceDepth <= 0) {
        inBody = false;
        braceDepth = 0;
      }
      continue;
    }

    const pkgMatch = line.match(/^package\s+"([^"]+)"/);
    if (pkgMatch) {
      result.package = pkgMatch[1];
      continue;
    }

    const structMatch = line.match(
      /^pub(?:\([^)]*\))?\s+struct\s+([A-Z][A-Za-z0-9_]*)\b/,
    );
    if (structMatch) {
      result.structs.push(structMatch[1]);
      braceDepth = countChar(line, "{") - countChar(line, "}");
      if (braceDepth > 0) inBody = true;
      continue;
    }

    const enumMatch = line.match(
      /^pub(?:\([^)]*\))?\s+enum\s+([A-Z][A-Za-z0-9_]*)\b/,
    );
    if (enumMatch) {
      result.enums.push(enumMatch[1]);
      braceDepth = countChar(line, "{") - countChar(line, "}");
      if (braceDepth > 0) inBody = true;
      continue;
    }

    const traitMatch = line.match(
      /^pub(?:\([^)]*\))?\s+trait\s+([A-Z][A-Za-z0-9_]*)\b/,
    );
    if (traitMatch) {
      braceDepth = countChar(line, "{") - countChar(line, "}");
      if (braceDepth > 0) inBody = true;
      continue;
    }

    const implMatch = line.match(
      /^pub\s+impl\s+(?:@[\w./]*\.)?([A-Za-z_][A-Za-z0-9_]*)\s+for\s+([A-Z][A-Za-z0-9_]*)\b/,
    );
    if (implMatch) {
      result.impls.push({ trait: implMatch[1], struct: implMatch[2] });
      continue;
    }

    const usingMatch = line.match(
      /^pub\s+using\s+@([A-Za-z_][A-Za-z0-9_]*)\s*\{([^}]*)\}/,
    );
    if (usingMatch) {
      const types = [
        ...usingMatch[2].matchAll(/\btype\s+([A-Z][A-Za-z0-9_]*)\b/g),
      ].map((m) => m[1]);
      result.using.push({ alias: usingMatch[1], types });
      continue;
    }

    const fn = parseFnDecl(line);
    if (fn) {
      if (fn.name) {
        result.methods.push({
          struct: fn.struct,
          name: fn.name,
          async: fn.async,
          generic: fn.generic,
          params: fn.params,
          returnType: fn.returnType,
        });
      } else {
        result.values.push({
          name: fn.struct,
          async: fn.async,
          generic: fn.generic,
          params: fn.params,
          returnType: fn.returnType,
        });
      }
    }
  }

  return result;
}

/**
 * Parse all production `import { ... }` blocks of a `moon.pkg` into a
 * `Map<alias, path>`, ignoring test-only (`for "test"` / `for "wbtest"`)
 * blocks so a test import block preceding production imports never hides
 * production aliases.
 * Each entry is `"pkg/path"` or `"pkg/path" @alias`; the alias defaults to the
 * last path segment.
 */
export function parseMoonPkgImports(pkgDir) {
  const pkgFile = path.join(pkgDir, "moon.pkg");
  const imports = new Map();
  if (!fs.existsSync(pkgFile)) return imports;

  const text = stripMoonbitComments(fs.readFileSync(pkgFile, "utf8"));
  const blockRe = /\bimport\s*\{([\s\S]*?)\}(?:\s*for\s*"([^"]*)")?/g;
  const entryRe = /"([^"]+)"(?:\s+@([A-Za-z_][A-Za-z0-9_]*))?/g;
  let blockMatch;
  while ((blockMatch = blockRe.exec(text)) !== null) {
    // Skip test-only import blocks (`import { ... } for "test"` / `"wbtest"`).
    if (blockMatch[2]) continue;
    const body = blockMatch[1];
    entryRe.lastIndex = 0;
    let m;
    while ((m = entryRe.exec(body)) !== null) {
      const importPath = m[1];
      const alias = m[2] || importPath.split("/").filter(Boolean).pop();
      imports.set(alias, importPath);
    }
  }
  return imports;
}

function resolveSubpackageDir({ moduleRoot, moduleName, importPath }) {
  if (importPath === moduleName) return moduleRoot;
  if (importPath.startsWith(`${moduleName}/`)) {
    const rel = importPath.slice(moduleName.length + 1);
    const dir = path.join(moduleRoot, rel);
    if (fs.existsSync(dir)) return dir;
  }
  return null;
}

/** Structured parameter metadata from a `.mbt` source parameter. */
function parseParam(raw) {
  const s = String(raw || "").trim();
  if (!s) return { name: "", label: false, optional: false, hasDefault: false, type: "" };
  let body = s;
  let hasDefault = false;
  const eqIdx = body.indexOf("=");
  if (eqIdx >= 0) {
    hasDefault = true;
    body = body.slice(0, eqIdx).trim();
  }
  const colonIdx = body.indexOf(":");
  if (colonIdx < 0) {
    return {
      name: body.replace(/[?~]$/, ""),
      label: /[?~]$/.test(body),
      optional: body.endsWith("?"),
      hasDefault,
      type: "",
    };
  }
  const rawName = body.slice(0, colonIdx).trim();
  const type = body.slice(colonIdx + 1).trim();
  return {
    name: rawName.replace(/[?~]$/, ""),
    label: /[?~]$/.test(rawName),
    optional: rawName.endsWith("?"),
    hasDefault,
    type,
  };
}

/** Extract the type portion of a raw `.mbti` parameter string (`limit? : Int32` → `Int32`). */
function mbtiParamType(paramStr) {
  const s = String(paramStr || "").trim();
  const colon = s.indexOf(":");
  return colon < 0 ? s : s.slice(colon + 1).trim();
}

/**
 * Structural type comparison ignoring `@pkg.` qualification. Two type strings
 * match only when their optionality (`?` suffix), tuple arity, generic head and
 * (recursive) type arguments are identical — `Array[Int]` ≠ `Array[String]`,
 * `Int?` ≠ `Int`, `@json.Json` ≡ `Json`.
 */
function canonicalTypeString(t) {
  return String(t || "")
    .replace(/\s+/g, "")
    .replace(/@[A-Za-z_][A-Za-z0-9_/-]*\./g, "");
}

function sameTypeStructure(a, b) {
  const sa = canonicalTypeString(a);
  const sb = canonicalTypeString(b);
  return Boolean(sa) && Boolean(sb) && sa === sb;
}

function unwrapOuterTuple(t) {
  if (!t.startsWith("(") || !t.endsWith(")")) return null;
  if (scanBalancedParens(t, 0) !== t.length - 1) return null;
  return t.slice(1, -1).trim();
}

function splitGenericType(t) {
  const openIdx = t.indexOf("[");
  if (openIdx <= 0 || !t.endsWith("]")) return null;
  let depth = 1;
  let closeIdx = -1;
  for (let i = openIdx + 1; i < t.length; i++) {
    if (t[i] === "[") depth++;
    else if (t[i] === "]") {
      depth--;
      if (depth === 0) {
        closeIdx = i;
        break;
      }
    }
  }
  if (closeIdx !== t.length - 1) return null;
  const head = t.slice(0, openIdx).trim();
  if (!/^(?:@[A-Za-z_][A-Za-z0-9_/-]*\.)?[A-Za-z_][A-Za-z0-9_]*$/.test(head)) {
    return null;
  }
  const args = splitTopLevelCommas(t.slice(openIdx + 1, closeIdx));
  return { head, args };
}

function enrichTypeAtom(srcAtom, mbtiAtom) {
  const s = String(srcAtom || "").trim();
  const m = String(mbtiAtom || "").trim();
  if (!s) return m;
  if (!m) return s;
  // NEVER replace any node in `srcType` that already has `@alias.`.
  if (s.startsWith("@")) return s;
  if (m.startsWith("@")) {
    const lastDot = m.lastIndexOf(".");
    if (lastDot >= 0 && m.slice(lastDot + 1) === s) return m;
  }
  return s;
}

function enrichTypeRecursive(s, m) {
  // Optional suffix `T?`
  const sOpt = s.endsWith("?");
  const mOpt = m.endsWith("?");
  if (sOpt || mOpt) {
    if (sOpt && mOpt) {
      return `${enrichTypeRecursive(s.slice(0, -1).trim(), m.slice(0, -1).trim())}?`;
    }
    return s;
  }

  // Function types (`(T) -> R`, `async () -> R`) stay verbatim from source.
  if (/^(?:async\s+)?\(/.test(s) && /->/.test(s)) return s;

  // Tuple `(A, B, ...)`
  const sTuple = unwrapOuterTuple(s);
  const mTuple = unwrapOuterTuple(m);
  if (sTuple !== null || mTuple !== null) {
    if (sTuple === null || mTuple === null) return s;
    if (!sTuple && !mTuple) return s;
    const sParts = splitTopLevelCommas(sTuple);
    const mParts = splitTopLevelCommas(mTuple);
    if (sParts.length !== mParts.length) return s;
    return `(${sParts.map((sp, idx) => enrichTypeRecursive(sp, mParts[idx])).join(", ")})`;
  }

  // Generic `Head[Arg1, Arg2, ...]`
  const sGen = splitGenericType(s);
  const mGen = splitGenericType(m);
  if (sGen || mGen) {
    if (!sGen || !mGen || sGen.args.length !== mGen.args.length) return s;
    const head = enrichTypeAtom(sGen.head, mGen.head);
    const args = sGen.args.map((sa, idx) => enrichTypeRecursive(sa, mGen.args[idx]));
    return `${head}[${args.join(", ")}]`;
  }

  return enrichTypeAtom(s, m);
}

/**
 * Reconcile a source type string with the (possibly stale) `.mbti` type. The
 * source wins unless the `.mbti` type has the exact same structural shape AND
 * adds qualification to a BARE node in `srcType` (e.g. `Json` → `@json.Json`,
 * `Array[Json?]` → `Array[@json.Json?]`). Any node in `srcType` that already
 * has an explicit `@alias.` qualifier (top-level or nested, such as
 * `Array[@current.Item?]`) is NEVER replaced.
 */
export function enrichType(srcType, mbtiType) {
  const s = String(srcType || "").trim();
  const m = String(mbtiType || "").trim();
  if (!m) return s;
  if (!s) return m;
  if (!sameTypeStructure(s, m)) return s;
  return enrichTypeRecursive(s, m);
}

/**
 * Is a source method parameter a genuine instance receiver? Accepts ONLY:
 *  - an unlabelled, non-optional, non-defaulted param whose type is `Self` or
 *    the exact unqualified `<StructName>`; OR
 *  - an untyped positional param literally named `self` (`p.type === ""`).
 * Rejects labelled/optional/defaulted params (`self~`, `self?`, `self~ = ...`),
 * foreign `@other.<StructName>`, `StructName?`, untyped params not named `self`,
 * and `self : Int32`.
 */
function isReceiverParam(p, structName) {
  if (!p || p.label || p.optional || p.hasDefault) return false;
  const type = String(p.type || "").trim();
  if (type === "") return p.name === "self";
  return type === "Self" || type === structName;
}

/**
 * Extract RPC methods from (masked) `.mbt` source for a struct, filtering out
 * static constructors/helpers (no instance receiver) and unconstrained generic
 * methods.
 */
function extractMethodsForStruct(sourceText, structName) {
  const clean = sourceText;
  const methods = [];
  const re = new RegExp(
    `\\bpub\\s+(?:(async)\\s+)?fn\\s+${structName}::([A-Za-z_][A-Za-z0-9_]*)\\s*\\(`,
    "g",
  );
  let m;
  while ((m = re.exec(clean)) !== null) {
    const isAsync = Boolean(m[1]);
    const methodName = m[2];
    const openIdx = re.lastIndex - 1; // index of '('
    const closeIdx = scanBalancedParens(clean, openIdx);
    if (closeIdx < 0) {
      re.lastIndex = openIdx + 1;
      continue;
    }
    const paramsRaw = clean.slice(openIdx + 1, closeIdx);
    const params = splitTopLevelCommas(paramsRaw)
      .map(parseParam)
      .filter((p) => p.name);

    const rest = clean.slice(closeIdx + 1);
    const braceIdx = rest.indexOf("{");
    const sigTail = (braceIdx >= 0 ? rest.slice(0, braceIdx) : rest).trim();
    let returnType = "Unit";
    const arrowIdx = sigTail.indexOf("->");
    if (arrowIdx >= 0) {
      returnType = cleanReturnType(sigTail.slice(arrowIdx + 2));
    }
    methods.push({ name: methodName, isAsync, params, returnType });
    re.lastIndex = closeIdx + 1;
  }
  return methods;
}

function detectTrait({ cleanCombined, name }) {
  const matched = [];
  for (const traitName of [
    "DurableObject",
    "WorkerEntrypoint",
    "WorkflowEntrypoint",
    "PipelineTransformationEntrypoint",
  ]) {
    if (
      new RegExp(
        `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?${traitName}\\s+for\\s+${name}\\b`,
      ).test(cleanCombined)
    ) {
      matched.push(traitName);
    }
  }
  if (matched.length > 1) {
    throw new Error(
      `[moonflare/vite] Struct "${name}" implements multiple entrypoint traits (${matched.join(", ")}). Each exported struct may implement only one Cloudflare entrypoint trait.`,
    );
  }
  return matched[0] || null;
}

function parseArrowMethodRef(s, name) {
  if (!s.startsWith("(")) return null;
  const paramsInner = extractBalancedBlock(s, 0, "(", ")");
  if (paramsInner === null) return null;
  const afterParen = s.slice(paramsInner.length + 2);
  const arrowMatch = /^\s*=>\s*([\s\S]+)$/.exec(afterParen);
  if (!arrowMatch) return null;
  const paramList = splitTopLevelCommas(paramsInner);
  if (paramList.length === 0) return null;
  const firstMatch =
    /^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([A-Z][A-Za-z0-9_]*)$/.exec(
      paramList[0].trim(),
    );
  if (!firstMatch) return null;
  const [, param, typeName] = firstMatch;
  if (typeName !== name) return null;
  let expr = arrowMatch[1].trim();
  if (expr.startsWith("{")) {
    const block = extractBalancedBlock(expr, 0, "{", "}");
    if (block !== null && block.length + 2 === expr.length) {
      expr = block.trim();
    }
  }
  const dotCall = new RegExp(`^${param}\\.([A-Za-z_][A-Za-z0-9_]*)\\s*\\(`).exec(
    expr,
  );
  if (dotCall) {
    const openParen = dotCall[0].length - 1;
    const args = extractBalancedBlock(expr, openParen, "(", ")");
    if (args !== null && openParen + args.length + 2 === expr.length) {
      return dotCall[1];
    }
  }
  const qualCall = new RegExp(
    `^${name}::([A-Za-z_][A-Za-z0-9_]*)\\s*\\(`,
  ).exec(expr);
  if (qualCall) {
    const openParen = qualCall[0].length - 1;
    const args = extractBalancedBlock(expr, openParen, "(", ")");
    if (args !== null && openParen + args.length + 2 === expr.length) {
      const firstArg = splitTopLevelCommas(args)[0]?.trim();
      if (firstArg === param) return qualCall[1];
    }
  }
  return null;
}

function parseRetryableArg(raw, name) {
  const s = raw.trim().replace(/,\s*$/, "").trim();
  if (!s) {
    throw new Error(
      `[moonflare/vite] DurableObject "${name}::configure" retryable(...) requires a method reference (e.g. ${name}::get_count) or tuple of method references.`,
    );
  }
  const arrowMethod = parseArrowMethodRef(s, name);
  if (arrowMethod !== null) return [arrowMethod];

  const directMatch = new RegExp(`^${name}::([A-Za-z_][A-Za-z0-9_]*)$`).exec(s);
  if (directMatch) return [directMatch[1]];

  if (s.startsWith("(")) {
    const inner = extractBalancedBlock(s, 0, "(", ")");
    if (inner !== null && inner.length + 2 === s.length) {
      const trimmedInner = inner.trim();
      if (!trimmedInner) {
        throw new Error(
          `[moonflare/vite] DurableObject "${name}::configure" retryable(...) cannot be given an empty tuple.`,
        );
      }
      const items = splitTopLevelCommas(trimmedInner);
      const out = [];
      for (const item of items) {
        out.push(...parseRetryableArg(item, name));
      }
      return out;
    }
  }

  throw new Error(
    `[moonflare/vite] DurableObject "${name}::configure" retryable(...) must contain only "${name}::<method>" references (or typed arrow wrappers for labelled-arg methods); got ${s}.`,
  );
}

function extractDurableObjectRetryableMethods(
  rawCommentStripped,
  name,
  allowedMethods,
) {
  const re = new RegExp(
    `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?DurableObject\\s+for\\s+${name}\\s+with\\s+(?:fn\\s+)?configure\\s*\\(`,
    "g",
  );
  const m = re.exec(rawCommentStripped);
  if (!m) return [];
  const openParen = re.lastIndex - 1;
  const paramBody = extractBalancedBlock(rawCommentStripped, openParen, "(", ")");
  if (paramBody === null) {
    throw new Error(
      `[moonflare/vite] Unbalanced parentheses in DurableObject "${name}::configure" signature.`,
    );
  }
  const closeParen = openParen + paramBody.length + 1;
  const paramMatch = /^\s*([A-Za-z_][A-Za-z0-9_]*)(?:\s*:|$)/.exec(paramBody);
  if (!paramMatch) {
    throw new Error(
      `[moonflare/vite] DurableObject "${name}::configure" must accept a single config parameter (e.g. configure(cfg)).`,
    );
  }
  const cfgParam = paramMatch[1];
  const afterParen = rawCommentStripped.slice(closeParen + 1);
  const braceRel = afterParen.indexOf("{");
  if (braceRel < 0) {
    throw new Error(
      `[moonflare/vite] Missing body block in DurableObject "${name}::configure".`,
    );
  }
  const openBrace = closeParen + 1 + braceRel;
  const body = extractBalancedBlock(rawCommentStripped, openBrace, "{", "}");
  if (body === null) {
    throw new Error(
      `[moonflare/vite] Unbalanced braces in DurableObject "${name}::configure".`,
    );
  }
  if (cfgParam === "_") return [];

  const methods = [];
  const seen = new Set();
  const addMethod = (methodName, via) => {
    if (!allowedMethods.has(methodName)) {
      if (via === "retryable_fetch") {
        throw new Error(
          `[moonflare/vite] DurableObject "${name}::configure" calls retryable_fetch(), but "${name}" does not implement DurableObject::fetch.`,
        );
      }
      if (via === "retryable_alarm") {
        throw new Error(
          `[moonflare/vite] DurableObject "${name}::configure" calls retryable_alarm(), but "${name}" does not implement DurableObject::alarm.`,
        );
      }
      throw new Error(
        `[moonflare/vite] DurableObject "${name}::configure" references "${methodName}", which is not an exported method on "${name}".`,
      );
    }
    if (!seen.has(methodName)) {
      seen.add(methodName);
      methods.push(methodName);
    }
  };

  const handleCall = (callee, argsBody) => {
    if (callee === "retryable_fetch") {
      if (argsBody.trim().length > 0) {
        throw new Error(
          `[moonflare/vite] DurableObject "${name}::configure" retryable_fetch() takes no arguments; got ${argsBody.trim()}.`,
        );
      }
      addMethod("fetch", "retryable_fetch");
    } else if (callee === "retryable_alarm") {
      if (argsBody.trim().length > 0) {
        throw new Error(
          `[moonflare/vite] DurableObject "${name}::configure" retryable_alarm() takes no arguments; got ${argsBody.trim()}.`,
        );
      }
      addMethod("alarm", "retryable_alarm");
    } else if (callee === "retryable") {
      for (const methodName of parseRetryableArg(argsBody, name)) {
        addMethod(methodName, "retryable");
      }
    }
  };

  const headRe = new RegExp(
    `^${cfgParam}\\s*(\\.\\.|\\.)(retryable_fetch|retryable_alarm|retryable)\\s*\\(`,
  );
  const cascadeRe = /^\s*(\.\.|\.)(retryable_fetch|retryable_alarm|retryable)\s*\(/;

  let i = 0;
  while (i < body.length) {
    if (/\s/.test(body[i]) || body[i] === ";") {
      i++;
      continue;
    }
    if (body[i] === "(") {
      const unitInner = extractBalancedBlock(body, i, "(", ")");
      if (unitInner !== null && unitInner.trim() === "") {
        i += unitInner.length + 2;
        continue;
      }
    }
    const hm = headRe.exec(body.slice(i));
    if (!hm) {
      const snippet = body.slice(i).trim().slice(0, 60);
      throw new Error(
        `[moonflare/vite] DurableObject "${name}::configure" contains unsupported or unparseable statement near ${JSON.stringify(snippet)}. Only ${cfgParam}.retryable(...), ${cfgParam}.retryable_fetch(), and ${cfgParam}.retryable_alarm() calls (and ".." cascades) are supported.`,
      );
    }
    const op = hm[1];
    const callee = hm[2];
    const callOpen = i + hm[0].length - 1;
    const argsBody = extractBalancedBlock(body, callOpen, "(", ")");
    if (argsBody === null) {
      throw new Error(
        `[moonflare/vite] Unbalanced parentheses in DurableObject "${name}::configure".`,
      );
    }
    handleCall(callee, argsBody);
    i = callOpen + argsBody.length + 2;
    if (op === "..") {
      while (i < body.length) {
        const cm = cascadeRe.exec(body.slice(i));
        if (!cm) break;
        const cOp = cm[1];
        const cCallee = cm[2];
        const cOpen = i + cm[0].length - 1;
        const cArgs = extractBalancedBlock(body, cOpen, "(", ")");
        if (cArgs === null) {
          throw new Error(
            `[moonflare/vite] Unbalanced parentheses in DurableObject "${name}::configure".`,
          );
        }
        handleCall(cCallee, cArgs);
        i = cOpen + cArgs.length + 2;
        if (cOp === ".") break;
      }
    }
  }
  return methods;
}

function detectDurableObjectLifecycle(cleanCombined, name) {
  const found = new Set();
  // `moonfmt` formats trait method impls as `with fn alarm(self)` — the `fn`
  // keyword is optional, so match it when present.
  const withRe = new RegExp(
    `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?DurableObject\\s+for\\s+${name}\\s+with\\s+(?:fn\\s+)?([A-Za-z_][A-Za-z0-9_]*)`,
    "g",
  );
  let m;
  while ((m = withRe.exec(cleanCombined)) !== null) found.add(m[1]);
  return found;
}

const DO_LIFECYCLE = new Set([
  "init",
  "fetch",
  "alarm",
  "web_socket_message",
  "web_socket_close",
  "web_socket_error",
  "configure",
  "new",
]);
const SVC_LIFECYCLE = new Set(["init", "new"]);

function extractRpcMethods({ mbti, source, name, trait }) {
  const srcMethods = extractMethodsForStruct(source, name)
    .filter((m) => m.params.length > 0 && isReceiverParam(m.params[0], name));

  const mbtiMethods = mbti
    ? mbti.methods.filter((mm) => mm.struct === name && !mm.generic)
    : [];

  // Source is authoritative: only methods still present in `.mbt` source are
  // returned. The `.mbti` only enriches (qualifies) their type spellings.
  const methods = srcMethods.map((sm) => {
    const mm = mbtiMethods.find((x) => x.name === sm.name);
    const params = sm.params.map((p, i) => {
      const mbtiType = mm && i < mm.params.length ? mbtiParamType(mm.params[i]) : "";
      return { ...p, type: enrichType(p.type, mbtiType) };
    });
    return {
      ...sm,
      params,
      returnType: enrichType(sm.returnType, mm ? mm.returnType : ""),
    };
  });

  const lifecycle = trait === "DurableObject" ? DO_LIFECYCLE : SVC_LIFECYCLE;
  return methods.filter((m) => !lifecycle.has(m.name));
}

/**
 * Discover trait-based structs in a single package directory.
 *
 * @param {string} pkgDir The package directory to scan.
 * @param {object|null} owner Cross-package ownership info for re-exported types.
 *   `null` means the struct is defined in the worker package itself.
 */
function discoverStructsInDir(pkgDir, owner, target) {
  const watchFiles = [];
  const files = listMbtFiles(pkgDir, target);
  watchFiles.push(...files);
  const pkgManifest = path.join(pkgDir, "moon.pkg");
  if (fs.existsSync(pkgManifest)) watchFiles.push(pkgManifest);
  // Mask string literals/comments and blank out `#cfg`-gated items PER FILE so
  // an inactive item at the end of one file can never spill into the next file.
  const rawSources = files.map((f) => fs.readFileSync(f, "utf8"));
  const cleanCombined = rawSources
    .map((src) => prepareSourceForDiscovery(src, target))
    .join("\n");
  const commentStrippedCombined = rawSources
    .map((src) => {
      const stripped = stripMoonbitComments(src);
      return target ? maskInactiveTargetItems(stripped, target) : stripped;
    })
    .join("\n");

  const mbtiPath = path.join(pkgDir, "pkg.generated.mbti");
  let mbti = null;
  if (fs.existsSync(mbtiPath)) {
    mbti = parseMbti(fs.readFileSync(mbtiPath, "utf8"));
    watchFiles.push(mbtiPath);
  }

  // Struct names come EXCLUSIVELY from `.mbt` source — a stale `.mbti` never
  // resurrects deleted structs.
  const names = new Set();
  const structRe = /\bpub(?:\([^)]*\))?\s+struct\s+([A-Z][A-Za-z0-9_]*)\b/g;
  let sm;
  while ((sm = structRe.exec(cleanCombined)) !== null) names.add(sm[1]);

  const importMap = Object.fromEntries(parseMoonPkgImports(pkgDir));

  const structs = [];
  for (const name of names) {
    const trait = detectTrait({ cleanCombined, name });
    if (!trait) continue;

    const allStructMethods = extractMethodsForStruct(cleanCombined, name);
    const initMethod = allStructMethods.find(
      (m) =>
        m.name === "init" &&
        m.params.length === 2 &&
        !isReceiverParam(m.params[0], name),
    );
    if (!initMethod) {
      const ctxType =
        trait === "DurableObject"
          ? "@workers.DurableObjectContext"
          : "@workers.ExecutionContext";
      throw new Error(
        `[moonflare/vite] ${trait} "${name}" must define ` +
          `\`pub [async] fn ${name}::init(ctx : ${ctxType}, env : AppEnv) -> ${name}\` ` +
          `(accepting \`AppEnv\`, \`@workers.Env\`, or any \`@workers.FromEnv\`).`,
      );
    }

    const spec = {
      name,
      trait,
      pkgPath: owner ? owner.pkgPath : null,
      pkgAlias: owner ? owner.pkgAlias : null,
      importPath: owner ? owner.importPath : null,
      importMap,
      rpcMethods: extractRpcMethods({ mbti, source: cleanCombined, name, trait }),
    };
    if (trait === "DurableObject") {
      const lifecycle = detectDurableObjectLifecycle(cleanCombined, name);
      spec.hasFetch = lifecycle.has("fetch");
      spec.hasAlarm = lifecycle.has("alarm");
      spec.hasWsMessage = lifecycle.has("web_socket_message");
      spec.hasWsClose = lifecycle.has("web_socket_close");
      spec.hasWsError = lifecycle.has("web_socket_error");
      spec.hasWebSocket =
        spec.hasWsMessage || spec.hasWsClose || spec.hasWsError;
      const allowedRetryable = new Set([
        ...(spec.rpcMethods || []).map((m) => m.name),
        ...(spec.hasFetch ? ["fetch"] : []),
        ...(spec.hasAlarm ? ["alarm"] : []),
      ]);
      spec.retryableMethods = lifecycle.has("configure")
        ? extractDurableObjectRetryableMethods(
            commentStrippedCombined,
            name,
            allowedRetryable,
          )
        : [];
    } else if (trait === "WorkerEntrypoint") {
      const instanceMethods = extractMethodsForStruct(cleanCombined, name).filter(
        (m) => m.params.length > 0 && isReceiverParam(m.params[0], name),
      );
      spec.hasFetch = instanceMethods.some((m) => m.name === "fetch");
      if (spec.hasFetch) {
        spec.rpcMethods = spec.rpcMethods.filter((m) => m.name !== "fetch");
      }
    } else if (trait === "WorkflowEntrypoint") {
      const instanceMethods = extractMethodsForStruct(cleanCombined, name).filter(
        (m) => m.params.length > 0 && isReceiverParam(m.params[0], name),
      );
      const runMethod = instanceMethods.find((m) => m.name === "run");
      if (!runMethod || runMethod.params.length < 3) {
        throw new Error(
          `[moonflare/vite] WorkflowEntrypoint "${name}" must define ` +
            `\`pub async fn ${name}::run(self, event : @workers.WorkflowEvent, ` +
            `step : @workers.WorkflowStep) -> Json raise Error\`.`,
        );
      }
      const mbtiMethods = mbti
        ? mbti.methods.filter((mm) => mm.struct === name && !mm.generic)
        : [];
      const mbtiRun = mbtiMethods.find((mm) => mm.name === "run");
      spec.runReturnType = enrichType(
        runMethod.returnType,
        mbtiRun ? mbtiRun.returnType : "",
      );
      spec.hasRun = true;
      spec.rpcMethods = [];
    } else if (trait === "PipelineTransformationEntrypoint") {
      spec.hasRun = true;
      spec.rpcMethods = [];
    }
    structs.push(spec);
  }

  return { structs, watchFiles };
}

/** Positively identify an `AppEnv` env type (bare `AppEnv` or `@pkg.AppEnv`). */
export function isAppEnvType(t) {
  return appEnvOwnerAlias(t) !== null;
}

/**
 * Return the owner alias of an `AppEnv` type: `""` for bare `AppEnv`,
 * `"other"` for `@other.AppEnv`, or `null` when the type is not `AppEnv`.
 */
export function appEnvOwnerAlias(t) {
  const s = String(t || "").trim().replace(/\?+$/, "");
  if (s === "AppEnv") return "";
  const lastDot = s.lastIndexOf(".");
  if (lastDot >= 0 && s.slice(lastDot + 1) === "AppEnv") {
    const head = s.slice(0, lastDot);
    return head.startsWith("@") ? head.slice(1) : head;
  }
  return null;
}

function paramTypeOf(param) {
  const s = String(param || "").trim();
  const colon = s.indexOf(":");
  return colon >= 0 ? s.slice(colon + 1).trim() : "";
}

/** Find the balanced parameter-list body of a `pub [async] fn <name>(...)`. */
function findFnSignature(source, name, { async } = {}) {
  const re = async
    ? new RegExp(`\\bpub\\s+async\\s+fn\\s+${name}\\s*\\(`)
    : new RegExp(`\\bpub\\s+fn\\s+${name}\\s*\\(`);
  const m = re.exec(source);
  if (!m) return null;
  const openIdx = m.index + m[0].length - 1;
  const closeIdx = scanBalancedParens(source, openIdx);
  if (closeIdx < 0) return null;
  return source.slice(openIdx + 1, closeIdx);
}

function detectHandlers({ cleanCombined, handlers }) {
  if (/#export_name\s*\(\s*"mf_init"\s*\)/.test(cleanCombined)) {
    handlers.explicit = true;
  }

  for (const key of ["fetch", "scheduled", "queue", "tail", "email"]) {
    if (handlers[key]) continue;
    const asyncRe = new RegExp(`\\bpub\\s+async\\s+fn\\s+${key}\\s*\\(`);
    const syncRe = new RegExp(`\\bpub\\s+fn\\s+${key}\\s*\\(`);
    if (asyncRe.test(cleanCombined)) {
      handlers[key] = true;
      handlers[`${key}IsSync`] = false;
    } else if (syncRe.test(cleanCombined)) {
      handlers[key] = true;
      handlers[`${key}IsSync`] = true;
    }
  }
  if (!handlers.register) {
    handlers.register = /\bpub\s+fn\s+register\s*\(/.test(cleanCombined);
  }

  // AppEnv detection from `.mbt` source is authoritative; capture the owner
  // alias so `@other.AppEnv` handlers wrap with `@other.AppEnv::from`.
  for (const key of ["fetch", "scheduled", "queue", "tail", "email"]) {
    if (!handlers[key]) continue;
    const sig =
      findFnSignature(cleanCombined, key, { async: !handlers[`${key}IsSync`] }) ??
      findFnSignature(cleanCombined, key, { async: true }) ??
      findFnSignature(cleanCombined, key, { async: false });
    const parts = sig ? splitTopLevelCommas(sig) : [];
    const envType = paramTypeOf(parts[1]);
    const owner = appEnvOwnerAlias(envType);
    handlers[`${key}UsesAppEnv`] = owner !== null;
    handlers[`${key}AppEnvOwner`] = owner;
  }
}

/**
 * Discover handlers, Durable Objects, WorkerEntrypoints, and Workflows for a
 * worker package.
 *
 * @param {string} [target="js"] Compilation target. When
 *   set, target-gated files/items (via `moon.pkg` `options(targets:)` and
 *   `#cfg(...)`) are excluded if they do not match `target`.
 * @returns {{ handlers, durableObjects, serviceEntrypoints, workflows, watchFiles, importedAliases }}
 */
export function discoverPackage({ moduleRoot, moduleName, pkgDir, target = "js" }) {
  const watchFiles = [];
  const handlers = {
    explicit: false,
    fetch: false,
    fetchUsesAppEnv: false,
    fetchAppEnvOwner: null,
    scheduled: false,
    scheduledUsesAppEnv: false,
    scheduledAppEnvOwner: null,
    queue: false,
    queueUsesAppEnv: false,
    queueAppEnvOwner: null,
    tail: false,
    tailUsesAppEnv: false,
    tailAppEnvOwner: null,
    email: false,
    emailUsesAppEnv: false,
    emailAppEnvOwner: null,
    register: false,
  };
  const durableObjects = [];
  const serviceEntrypoints = [];
  const workflows = [];
  const pipelineEntrypoints = [];

  const pkgFiles = listMbtFiles(pkgDir, target);
  watchFiles.push(...pkgFiles);
  for (const mf of ["moon.mod", "moon.mod.json"]) {
    const p = path.join(moduleRoot, mf);
    if (fs.existsSync(p)) watchFiles.push(p);
  }
  const cfgPath = findCloudflareConfig(pkgDir);
  if (cfgPath) watchFiles.push(cfgPath);
  const cleanPkg = pkgFiles
    .map((f) => prepareSourceForDiscovery(fs.readFileSync(f, "utf8"), target))
    .join("\n");

  detectHandlers({ cleanCombined: cleanPkg, handlers });

  const local = discoverStructsInDir(pkgDir, null, target);
  watchFiles.push(...local.watchFiles);
  const seen = new Set();
  for (const spec of local.structs) {
    seen.add(spec.name);
    if (spec.trait === "DurableObject") durableObjects.push(spec);
    else if (spec.trait === "WorkerEntrypoint") serviceEntrypoints.push(spec);
    else if (spec.trait === "WorkflowEntrypoint") workflows.push(spec);
    else if (spec.trait === "PipelineTransformationEntrypoint") {
      pipelineEntrypoints.push(spec);
    }
  }

  const pkgImports = parseMoonPkgImports(pkgDir);

  // Recursively collect watch files for all locally imported packages within
  // the same module (not only `pub using` re-exports) so HMR invalidates when
  // an ordinary imported helper package's `.mbt` or `moon.pkg` changes.
  const visitedLocalDirs = new Set([path.resolve(pkgDir)]);
  const collectLocalDepWatches = (importsMap) => {
    for (const importPath of importsMap.values()) {
      const subDir = resolveSubpackageDir({ moduleRoot, moduleName, importPath });
      if (!subDir) continue;
      const resolvedSub = path.resolve(subDir);
      if (visitedLocalDirs.has(resolvedSub)) continue;
      visitedLocalDirs.add(resolvedSub);
      for (const f of listMbtFiles(subDir, target)) watchFiles.push(f);
      const subManifest = path.join(subDir, "moon.pkg");
      if (fs.existsSync(subManifest)) watchFiles.push(subManifest);
      const subMbti = path.join(subDir, "pkg.generated.mbti");
      if (fs.existsSync(subMbti)) watchFiles.push(subMbti);
      collectLocalDepWatches(parseMoonPkgImports(subDir));
    }
  };
  collectLocalDepWatches(pkgImports);

  const usingRe = /\bpub\s+using\s+@([A-Za-z_][A-Za-z0-9_]*)\s*\{([^}]+)\}/g;
  let um;
  while ((um = usingRe.exec(cleanPkg)) !== null) {
    const alias = um[1];
    const importPath = pkgImports.get(alias);
    if (!importPath) continue;
    const subDir = resolveSubpackageDir({ moduleRoot, moduleName, importPath });
    if (!subDir) continue;

    const sub = discoverStructsInDir(
      subDir,
      { pkgPath: importPath, pkgAlias: alias, importPath },
      target,
    );
    watchFiles.push(...sub.watchFiles);

    const typeRe = /\btype\s+([A-Z][A-Za-z0-9_]*)\b/g;
    let tm;
    while ((tm = typeRe.exec(um[2])) !== null) {
      const name = tm[1];
      if (seen.has(name)) continue;
      const spec = sub.structs.find((s) => s.name === name);
      if (!spec) continue;
      seen.add(name);
      if (spec.trait === "DurableObject") durableObjects.push(spec);
      else if (spec.trait === "WorkerEntrypoint") serviceEntrypoints.push(spec);
      else if (spec.trait === "WorkflowEntrypoint") workflows.push(spec);
      else if (spec.trait === "PipelineTransformationEntrypoint") {
        pipelineEntrypoints.push(spec);
      }
    }
  }

  return {
    handlers,
    durableObjects,
    serviceEntrypoints,
    workflows,
    pipelineEntrypoints,
    watchFiles: [...new Set(watchFiles)],
    importedAliases: Object.fromEntries(pkgImports),
  };
}
