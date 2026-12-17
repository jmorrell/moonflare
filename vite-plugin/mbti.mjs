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
  scanBalancedParens,
  splitTopLevelCommas,
  stripMoonbitComments,
} from "./shared.mjs";

function listMbtFiles(dir) {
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
      .map((e) => path.join(dir, e.name));
  } catch {
    return [];
  }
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
 * Each entry is `"pkg/path"` or `"pkg/path" as @alias`; the alias defaults to
 * the last path segment.
 */
export function parseMoonPkgImports(pkgDir) {
  const pkgFile = path.join(pkgDir, "moon.pkg");
  const imports = new Map();
  if (!fs.existsSync(pkgFile)) return imports;

  const text = stripMoonbitComments(fs.readFileSync(pkgFile, "utf8"));
  const blockMatch = text.match(/import\s*\{([\s\S]*?)\}/);
  if (!blockMatch) return imports;

  const body = blockMatch[1];
  const entryRe = /"([^"]+)"(?:\s+as\s+@?([A-Za-z_][A-Za-z0-9_]*))?/g;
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
      label: body.endsWith("~"),
      optional: body.endsWith("?"),
      hasDefault,
      type: "",
    };
  }
  const rawName = body.slice(0, colonIdx).trim();
  const type = body.slice(colonIdx + 1).trim();
  return {
    name: rawName.replace(/[?~]$/, ""),
    label: rawName.endsWith("~"),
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

/** The head identifier of a type string (`@json.Json` → `Json`, `Note?` → `Note`). */
function baseTypeName(t) {
  let s = String(t || "").trim();
  s = s.replace(/^@[A-Za-z_][A-Za-z0-9_.]*\./, "");
  s = s.replace(/\?+$/, "");
  const b = s.indexOf("[");
  if (b >= 0) s = s.slice(0, b);
  s = s.replace(/^\(/, "").replace(/\)$/, "");
  return s.trim();
}

function sameBaseName(a, b) {
  const sa = baseTypeName(a);
  const sb = baseTypeName(b);
  return Boolean(sa) && Boolean(sb) && sa === sb;
}

/**
 * Reconcile a source type string with the (possibly stale) `.mbti` type. The
 * source wins unless the `.mbti` type is merely a more-qualified spelling of
 * the same base type (e.g. `Json` → `@json.Json`), in which case the qualified
 * form is adopted.
 */
function enrichType(srcType, mbtiType) {
  const s = String(srcType || "").trim();
  const m = String(mbtiType || "").trim();
  if (!m) return s;
  if (!s) return m;
  return sameBaseName(s, m) ? m : s;
}

/** Is a source method parameter an instance receiver (`self` / `Self` / the type)? */
function isReceiverParam(p, structName) {
  const name = String(p.name || "").toLowerCase();
  if (name === "self") return true;
  const t = baseTypeName(p.type);
  return t === "Self" || t === structName;
}

/**
 * Extract RPC methods from `.mbt` source for a struct, filtering out static
 * constructors/helpers (no instance receiver) and unconstrained generic methods.
 */
function extractMethodsForStruct(sourceText, structName) {
  const clean = stripMoonbitComments(sourceText);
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

function detectTrait({ mbti, cleanCombined, name }) {
  if (mbti) {
    for (const impl of mbti.impls) {
      if (impl.struct !== name) continue;
      if (impl.trait === "DurableObject") return "DurableObject";
      if (impl.trait === "WorkerEntrypoint") return "WorkerEntrypoint";
    }
  }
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
  const withRe = new RegExp(
    `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?DurableObject\\s+for\\s+${name}\\s+with\\s+([A-Za-z_][A-Za-z0-9_]*)`,
    "g",
  );
  let m;
  while ((m = withRe.exec(cleanCombined)) !== null) found.add(m[1]);
  return found;
}

/** Detect whether a DO/Service `init`'s `env` parameter is typed `AppEnv`. */
function detectInitAppEnv(cleanCombined, name, trait) {
  const traitName = trait === "DurableObject" ? "DurableObject" : "WorkerEntrypoint";
  const re = new RegExp(
    `\\bimpl\\s+(?:@[A-Za-z_][A-Za-z0-9_]*\\.)?${traitName}\\s+for\\s+${name}\\s+with\\s+init\\s*\\(`,
  );
  const m = re.exec(cleanCombined);
  if (!m) return false;
  const openIdx = m.index + m[0].length - 1;
  const closeIdx = scanBalancedParens(cleanCombined, openIdx);
  if (closeIdx < 0) return false;
  const params = splitTopLevelCommas(cleanCombined.slice(openIdx + 1, closeIdx));
  return isAppEnvType(paramTypeOf(params[1]));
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
function discoverStructsInDir(pkgDir, owner) {
  const watchFiles = [];
  const files = listMbtFiles(pkgDir);
  watchFiles.push(...files);
  const combined = files.map((f) => fs.readFileSync(f, "utf8")).join("\n");
  const cleanCombined = stripMoonbitComments(combined);

  const mbtiPath = path.join(pkgDir, "pkg.generated.mbti");
  let mbti = null;
  if (fs.existsSync(mbtiPath)) {
    mbti = parseMbti(fs.readFileSync(mbtiPath, "utf8"));
    watchFiles.push(mbtiPath);
  }

  const names = new Set();
  if (mbti) for (const n of mbti.structs) names.add(n);
  const structRe = /\bpub(?:\([^)]*\))?\s+struct\s+([A-Z][A-Za-z0-9_]*)\b/g;
  let sm;
  while ((sm = structRe.exec(cleanCombined)) !== null) names.add(sm[1]);

  const structs = [];
  for (const name of names) {
    const trait = detectTrait({ mbti, cleanCombined, name });
    if (!trait) continue;

    const spec = {
      name,
      trait,
      pkgPath: owner ? owner.pkgPath : null,
      pkgAlias: owner ? owner.pkgAlias : null,
      importPath: owner ? owner.importPath : null,
      rpcMethods: extractRpcMethods({ mbti, source: combined, name, trait }),
    };
    spec.initUsesAppEnv = detectInitAppEnv(cleanCombined, name, trait);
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
  const s = String(t || "").trim().replace(/\?+$/, "");
  if (s === "AppEnv") return true;
  const lastDot = s.lastIndexOf(".");
  return lastDot >= 0 && s.slice(lastDot + 1) === "AppEnv";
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

  // AppEnv detection from `.mbt` source is authoritative.
  for (const key of ["fetch", "scheduled", "queue", "tail", "email"]) {
    if (!handlers[key]) continue;
    const sig = findFnSignature(cleanCombined, key, { async: true });
    const parts = sig ? splitTopLevelCommas(sig) : [];
    const envType = paramTypeOf(parts[1]);
    handlers[`${key}UsesAppEnv`] = isAppEnvType(envType);
  }
}

/**
 * Discover handlers, Durable Objects, and WorkerEntrypoints for a worker package.
 *
 * @returns {{ handlers, durableObjects, serviceEntrypoints, watchFiles, importedAliases }}
 */
export function discoverPackage({ moduleRoot, moduleName, pkgDir }) {
  const watchFiles = [];
  const handlers = {
    explicit: false,
    fetch: false,
    fetchUsesAppEnv: false,
    scheduled: false,
    scheduledUsesAppEnv: false,
    queue: false,
    queueUsesAppEnv: false,
    tail: false,
    tailUsesAppEnv: false,
    email: false,
    emailUsesAppEnv: false,
    register: false,
  };
  const durableObjects = [];
  const serviceEntrypoints = [];

  const pkgFiles = listMbtFiles(pkgDir);
  watchFiles.push(...pkgFiles);
  const pkgCombined = pkgFiles.map((f) => fs.readFileSync(f, "utf8")).join("\n");
  const cleanPkg = stripMoonbitComments(pkgCombined);

  detectHandlers({ cleanCombined: cleanPkg, handlers });

  const local = discoverStructsInDir(pkgDir, null);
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

    const sub = discoverStructsInDir(subDir, { pkgPath: importPath, pkgAlias: alias, importPath });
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
