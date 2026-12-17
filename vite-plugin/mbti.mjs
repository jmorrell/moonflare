/**
 * `.mbti` (MoonBit compiler interface) discovery for MoonFlare Vite plugins.
 *
 * Parses `pkg.generated.mbti` files (MoonBit v1.0-rc2 syntax) to discover:
 *  - top-level handlers: `fetch` (incl. `AppEnv` vs `@runtime.Env`), `scheduled`,
 *    `queue`, `tail`, `email`, `register`
 *  - struct-based `DurableObject`s (local and re-exported via `pub using @pkg { type Name }`)
 *    plus their RPC methods and trait lifecycle hooks (`fetch`/`alarm`/`web_socket_*`)
 *  - struct-based `WorkerEntrypoint`s plus their RPC methods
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
  maskInactiveTargetItems,
  maskMoonbitLiteralsAndComments,
  scanBalancedParens,
  splitTopLevelCommas,
  stripMoonbitComments,
} from "./shared.mjs";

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
        const allowed = targetMap.get(e.name);
        // A file listed in `options(targets: { ... })` is only included when the
        // current target is in its list; unlisted files apply to every target.
        return !allowed || allowed.has(target);
      })
      .map((e) => path.join(dir, e.name));
  } catch {
    return [];
  }
}

/**
 * Parse `options(targets: { "file.mbt": ["js"], ... })` from `moon.pkg` into a
 * `Map<fileName, Set<target>>`.
 */
function parseMoonPkgTargets(pkgDir) {
  const map = new Map();
  const pkgFile = path.join(pkgDir, "moon.pkg");
  if (!fs.existsSync(pkgFile)) return map;
  const text = fs.readFileSync(pkgFile, "utf8");
  const m = text.match(/targets\s*:\s*\{([\s\S]*?)\n\s*\}/);
  if (!m) return map;
  const entryRe = /"([^"]+\.mbt)"\s*:\s*\[\s*([^\]]*)\]/g;
  let e;
  while ((e = entryRe.exec(m[1])) !== null) {
    const targets = [...e[2].matchAll(/"([^"]+)"/g)].map((x) => x[1]);
    map.set(e[1], new Set(targets));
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
 * Parse the `import { ... }` block of a `moon.pkg` into a `Map<alias, path>`.
 * Each entry is `"pkg/path"` or `"pkg/path" @alias`; the alias defaults to the
 * last path segment.
 */
export function parseMoonPkgImports(pkgDir) {
  const pkgFile = path.join(pkgDir, "moon.pkg");
  const imports = new Map();
  if (!fs.existsSync(pkgFile)) return imports;

  const text = stripMoonbitComments(fs.readFileSync(pkgFile, "utf8"));
  const blockMatch = text.match(/import\s*\{([\s\S]*?)\}/);
  if (!blockMatch) return imports;

  const body = blockMatch[1];
  const entryRe = /"([^"]+)"(?:\s+@([A-Za-z_][A-Za-z0-9_]*))?/g;
  let m;
  while ((m = entryRe.exec(body)) !== null) {
    const importPath = m[1];
    const alias = m[2] || importPath.split("/").filter(Boolean).pop();
    imports.set(alias, importPath);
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
    .replace(/@[A-Za-z_][A-Za-z0-9_]*\./g, "");
}

function sameTypeStructure(a, b) {
  const sa = canonicalTypeString(a);
  const sb = canonicalTypeString(b);
  return Boolean(sa) && Boolean(sb) && sa === sb;
}

/**
 * Reconcile a source type string with the (possibly stale) `.mbti` type. The
 * source wins unless the `.mbti` type is merely a more-qualified spelling of
 * the SAME structural type (e.g. `Json` → `@json.Json`), in which case the
 * qualified form is adopted. Optionality, tuple arity, and generic arguments
 * are compared exactly.
 */
function enrichType(srcType, mbtiType) {
  const s = String(srcType || "").trim();
  const m = String(mbtiType || "").trim();
  if (!m) return s;
  if (!s) return m;
  return sameTypeStructure(s, m) ? m : s;
}

/**
 * Is a source method parameter a genuine instance receiver? Accepts:
 *  - `Self`, `<StructName>`, or `@<alias>.<StructName>` as the exact type; OR
 *  - a bare `self` with NO type annotation (`p.type === ""`).
 * Rejects `StructName?`, `@other.StructName` (different struct), and
 * `self : Int32`.
 */
function isReceiverParam(p, structName) {
  const type = String(p.type || "").trim();
  if (type === "") return true; // bare `self` (no annotation)
  if (type === "Self" || type === structName) return true;
  const re = new RegExp(`^@[A-Za-z_][A-Za-z0-9_]*\\.${structName.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}$`);
  return re.test(type);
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
  if (
    new RegExp(
      `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?DurableObject\\s+for\\s+${name}\\b`,
    ).test(cleanCombined)
  ) {
    return "DurableObject";
  }
  if (
    new RegExp(
      `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?WorkerEntrypoint\\s+for\\s+${name}\\b`,
    ).test(cleanCombined)
  ) {
    return "WorkerEntrypoint";
  }
  return null;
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

/**
 * Return the `AppEnv` owner alias of a DO/Service `init`'s `env` parameter:
 * `""` for a bare `AppEnv`, `"other"` for `@other.AppEnv`, or `null` when the
 * parameter is not typed `AppEnv`.
 */
function detectInitAppEnvOwner(cleanCombined, name, trait) {
  const traitName = trait === "DurableObject" ? "DurableObject" : "WorkerEntrypoint";
  const re = new RegExp(
    `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?${traitName}\\s+for\\s+${name}\\s+with\\s+(?:fn\\s+)?init\\s*\\(`,
  );
  const m = re.exec(cleanCombined);
  if (!m) return null;
  const openIdx = m.index + m[0].length - 1;
  const closeIdx = scanBalancedParens(cleanCombined, openIdx);
  if (closeIdx < 0) return null;
  const params = splitTopLevelCommas(cleanCombined.slice(openIdx + 1, closeIdx));
  return appEnvOwnerAlias(paramTypeOf(params[1]));
}

const DO_LIFECYCLE = new Set([
  "init",
  "fetch",
  "alarm",
  "web_socket_message",
  "web_socket_close",
  "web_socket_error",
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
  const combined = files.map((f) => fs.readFileSync(f, "utf8")).join("\n");
  // Mask string literals/comments and blank out `#cfg`-gated items for other
  // targets so discovery is immune to string content and target-specific code.
  const cleanCombined = prepareSourceForDiscovery(combined, target);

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

    const spec = {
      name,
      trait,
      pkgPath: owner ? owner.pkgPath : null,
      pkgAlias: owner ? owner.pkgAlias : null,
      importPath: owner ? owner.importPath : null,
      importMap,
      rpcMethods: extractRpcMethods({ mbti, source: cleanCombined, name, trait }),
    };
    const initOwner = detectInitAppEnvOwner(cleanCombined, name, trait);
    spec.initUsesAppEnv = initOwner !== null;
    spec.initAppEnvOwner = initOwner;
    if (trait === "DurableObject") {
      const lifecycle = detectDurableObjectLifecycle(cleanCombined, name);
      spec.hasFetch = lifecycle.has("fetch");
      spec.hasAlarm = lifecycle.has("alarm");
      spec.hasWsMessage = lifecycle.has("web_socket_message");
      spec.hasWsClose = lifecycle.has("web_socket_close");
      spec.hasWsError = lifecycle.has("web_socket_error");
      spec.hasWebSocket =
        spec.hasWsMessage || spec.hasWsClose || spec.hasWsError;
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

  const fnHandlers = [
    ["fetch", true],
    ["scheduled", true],
    ["queue", true],
    ["tail", true],
    ["email", true],
    ["register", false],
  ];
  for (const [key, isAsync] of fnHandlers) {
    if (handlers[key]) continue;
    const re = isAsync
      ? new RegExp(`\\bpub\\s+async\\s+fn\\s+${key}\\b`)
      : new RegExp(`\\bpub\\s+fn\\s+${key}\\s*\\(`);
    handlers[key] = re.test(cleanCombined);
  }

  // AppEnv detection from `.mbt` source is authoritative; capture the owner
  // alias so `@other.AppEnv` handlers wrap with `@other.AppEnv::from`.
  for (const key of ["fetch", "scheduled", "queue", "tail", "email"]) {
    if (!handlers[key]) continue;
    const sig = findFnSignature(cleanCombined, key, { async: true });
    const parts = sig ? splitTopLevelCommas(sig) : [];
    const envType = paramTypeOf(parts[1]);
    const owner = appEnvOwnerAlias(envType);
    handlers[`${key}UsesAppEnv`] = owner !== null;
    handlers[`${key}AppEnvOwner`] = owner;
  }
}

/**
 * Discover handlers, Durable Objects, and WorkerEntrypoints for a worker package.
 *
 * @param {string} [target] Compilation target (`js`, `wasm-gc`, `wasm`). When
 *   set, target-gated files/items (via `moon.pkg` `options(targets:)` and
 *   `#cfg(...)`) are excluded.
 * @returns {{ handlers, durableObjects, serviceEntrypoints, watchFiles, importedAliases }}
 */
export function discoverPackage({ moduleRoot, moduleName, pkgDir, target }) {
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

  const pkgFiles = listMbtFiles(pkgDir, target);
  watchFiles.push(...pkgFiles);
  const pkgCombined = pkgFiles.map((f) => fs.readFileSync(f, "utf8")).join("\n");
  const cleanPkg = prepareSourceForDiscovery(pkgCombined, target);

  detectHandlers({ cleanCombined: cleanPkg, handlers });

  const local = discoverStructsInDir(pkgDir, null, target);
  watchFiles.push(...local.watchFiles);
  const seen = new Set();
  for (const spec of local.structs) {
    seen.add(spec.name);
    if (spec.trait === "DurableObject") durableObjects.push(spec);
    else if (spec.trait === "WorkerEntrypoint") serviceEntrypoints.push(spec);
  }

  const pkgImports = parseMoonPkgImports(pkgDir);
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
    }
  }

  return {
    handlers,
    durableObjects,
    serviceEntrypoints,
    watchFiles,
    importedAliases: Object.fromEntries(pkgImports),
  };
}
