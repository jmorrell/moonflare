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
 * Falls back to `.mbt` source parsing when `pkg.generated.mbti` is not present yet.
 */

import fs from "node:fs";
import path from "node:path";

function stripComments(source) {
  return source
    .replace(/\/\/[^\n]*/g, "")
    .replace(/\/\*[\s\S]*?\*\//g, "");
}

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

function splitTopLevelCommas(text) {
  const parts = [];
  let depth = 0;
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === "(" || ch === "[" || ch === "{") depth++;
    else if (ch === ")" || ch === "]" || ch === "}") depth--;
    else if (ch === "," && depth === 0) {
      const seg = text.slice(start, i).trim();
      if (seg) parts.push(seg);
      start = i + 1;
    }
  }
  const tail = text.slice(start).trim();
  if (tail) parts.push(tail);
  return parts;
}

function parseParam(raw) {
  const eqIdx = raw.indexOf("=");
  const noDefault = eqIdx >= 0 ? raw.slice(0, eqIdx).trim() : raw.trim();
  const colonIdx = noDefault.indexOf(":");
  if (colonIdx < 0) return { name: noDefault, type: "Json", optional: false };
  const rawName = noDefault.slice(0, colonIdx).trim();
  const type = noDefault.slice(colonIdx + 1).trim();
  const optional = rawName.endsWith("?") || type.endsWith("?");
  const name = rawName.replace(/[?~]$/, "");
  return { name, type, optional };
}

function cleanReturnType(raw) {
  if (!raw) return "Unit";
  return raw
    .trim()
    .replace(/\s+(?:raise|noraise)\b.*$/, "")
    .trim();
}

/**
 * Parse a `pkg.generated.mbti` file into a structured object.
 */
export function parseMbti(text) {
  const result = {
    package: null,
    values: [], // { name, async, params: [typeStr], returnType }
    methods: [], // { struct, name, async, params: [typeStr], returnType }
    impls: [], // { trait, struct }
    structs: [], // [name]
    using: [], // { alias, types: [name] }
  };

  const lines = text.split(/\r?\n/);
  let inStruct = false;
  let inTrait = false;

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || line.startsWith("//")) continue;

    const pkgMatch = line.match(/^package\s+"([^"]+)"/);
    if (pkgMatch) {
      result.package = pkgMatch[1];
      continue;
    }

    if (inStruct) {
      if (/\}/.test(line)) inStruct = false;
      continue;
    }
    if (inTrait) {
      if (/\}/.test(line)) inTrait = false;
      continue;
    }

    const structMatch = line.match(
      /^pub(?:\([^)]*\))?\s+struct\s+([A-Z][A-Za-z0-9_]*)\b/,
    );
    if (structMatch) {
      result.structs.push(structMatch[1]);
      const opens = (line.match(/\{/g) || []).length;
      const closes = (line.match(/\}/g) || []).length;
      if (opens > closes) inStruct = true;
      continue;
    }

    const traitMatch = line.match(
      /^pub(?:\([^)]*\))?\s+trait\s+([A-Z][A-Za-z0-9_]*)\b/,
    );
    if (traitMatch) {
      const opens = (line.match(/\{/g) || []).length;
      const closes = (line.match(/\}/g) || []).length;
      if (opens > closes) inTrait = true;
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

    const methodMatch = line.match(
      /^pub\s+(async\s+)?fn(?:\[[^\]]*\])?\s+([A-Z][A-Za-z0-9_]*)::([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)\s*(?:->\s*(.+?))?(?:\s+(?:raise|noraise)\b.*)?$/,
    );
    if (methodMatch) {
      result.methods.push({
        struct: methodMatch[2],
        name: methodMatch[3],
        async: Boolean(methodMatch[1]),
        params: splitTopLevelCommas(methodMatch[4])
          .map((p) => p.trim())
          .filter(Boolean),
        returnType: cleanReturnType(methodMatch[5]),
      });
      continue;
    }

    const valueMatch = line.match(
      /^pub\s+(async\s+)?fn(?:\[[^\]]*\])?\s+([a-zA-Z_][A-Za-z0-9_]*)\s*\(([^)]*)\)\s*(?:->\s*(.+?))?(?:\s+(?:raise|noraise)\b.*)?$/,
    );
    if (valueMatch) {
      result.values.push({
        name: valueMatch[2],
        async: Boolean(valueMatch[1]),
        params: splitTopLevelCommas(valueMatch[3])
          .map((p) => p.trim())
          .filter(Boolean),
        returnType: cleanReturnType(valueMatch[4]),
      });
    }
  }

  return result;
}

function parseMoonPkgImports(pkgDir) {
  const pkgFile = path.join(pkgDir, "moon.pkg");
  const imports = new Map();
  if (!fs.existsSync(pkgFile)) return imports;

  const text = fs.readFileSync(pkgFile, "utf8");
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

function extractMethodsForStruct(sourceText, structName) {
  const clean = stripComments(sourceText);
  const fnRe = new RegExp(
    `\\bpub\\s+(?:(async)\\s+)?fn\\s+${structName}::([A-Za-z_][A-Za-z0-9_]*)\\s*\\(`,
    "g",
  );
  const methods = [];
  let m;
  while ((m = fnRe.exec(clean)) !== null) {
    const isAsync = Boolean(m[1]);
    const methodName = m[2];
    let idx = fnRe.lastIndex;
    let depth = 1;
    while (idx < clean.length && depth > 0) {
      if (clean[idx] === "(") depth++;
      else if (clean[idx] === ")") depth--;
      idx++;
    }
    const paramsRaw = clean.slice(fnRe.lastIndex, idx - 1).trim();
    const rest = clean.slice(idx);
    const braceIdx = rest.indexOf("{");
    const sigTail = (braceIdx >= 0 ? rest.slice(0, braceIdx) : rest).trim();
    let returnType = "Unit";
    const arrowMatch = sigTail.match(
      /^->\s*([^\n]+?)(?:\s+(?:raise|noraise)\b|$)/,
    );
    if (arrowMatch) returnType = arrowMatch[1].trim();
    const params = splitTopLevelCommas(paramsRaw).map(parseParam);
    methods.push({ name: methodName, isAsync, params, returnType });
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
  const srcMethods = extractMethodsForStruct(source, name);
  const mbtiMethods = mbti ? mbti.methods.filter((mm) => mm.struct === name) : [];

  const merged = srcMethods.map((sm) => {
    const mm = mbtiMethods.find((x) => x.name === sm.name);
    if (!mm) return sm;
    const params = sm.params.map((p, i) => {
      const mbtiType = i < mm.params.length ? mm.params[i] : undefined;
      if (mbtiType && mbtiType !== "Self" && mbtiType.trim() !== "") {
        return { ...p, type: mbtiType.trim() };
      }
      return p;
    });
    return {
      ...sm,
      params,
      returnType: mm.returnType || sm.returnType,
    };
  });

  const seen = new Set(merged.map((x) => x.name));
  for (const mm of mbtiMethods) {
    if (seen.has(mm.name)) continue;
    const argTypes = mm.params.slice(1);
    const params = [
      { name: "self", type: "Self", optional: false },
      ...argTypes.map((t, i) => ({
        name: `arg_${i}`,
        type: t.trim(),
        optional: false,
      })),
    ];
    merged.push({
      name: mm.name,
      isAsync: mm.async,
      params,
      returnType: mm.returnType,
    });
  }

  const lifecycle = trait === "DurableObject" ? DO_LIFECYCLE : SVC_LIFECYCLE;
  return merged.filter((m) => !lifecycle.has(m.name));
}

function discoverStructsInDir(pkgDir) {
  const watchFiles = [];
  const files = listMbtFiles(pkgDir);
  watchFiles.push(...files);
  const combined = files.map((f) => fs.readFileSync(f, "utf8")).join("\n");

  const mbtiPath = path.join(pkgDir, "pkg.generated.mbti");
  let mbti = null;
  if (fs.existsSync(mbtiPath)) {
    mbti = parseMbti(fs.readFileSync(mbtiPath, "utf8"));
    watchFiles.push(mbtiPath);
  }

  const names = new Set();
  if (mbti) for (const n of mbti.structs) names.add(n);
  const cleanCombined = stripComments(combined);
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
      rpcMethods: extractRpcMethods({ mbti, source: combined, name, trait }),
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
    }
    structs.push(spec);
  }

  return { structs, watchFiles };
}

function detectAppEnvParam(params) {
  const env = (params[1] || "").trim();
  return Boolean(env) && env !== "@runtime.Env";
}

function detectHandlers({ pkgCombined, mbti, handlers }) {
  if (/#export_name\s*\(\s*"mf_init"\s*\)/.test(pkgCombined)) {
    handlers.explicit = true;
  }

  if (mbti) {
    for (const v of mbti.values) {
      switch (v.name) {
        case "fetch":
          handlers.fetch = true;
          handlers.fetchUsesAppEnv = detectAppEnvParam(v.params);
          break;
        case "scheduled":
          handlers.scheduled = true;
          break;
        case "queue":
          handlers.queue = true;
          break;
        case "tail":
          handlers.tail = true;
          break;
        case "email":
          handlers.email = true;
          break;
        case "register":
          handlers.register = true;
          break;
        default:
          break;
      }
    }
  }

  if (!handlers.fetch && /\bpub\s+async\s+fn\s+fetch\b/.test(pkgCombined)) {
    handlers.fetch = true;
  }
  if (!handlers.scheduled && /\bpub\s+async\s+fn\s+scheduled\b/.test(pkgCombined)) {
    handlers.scheduled = true;
  }
  if (!handlers.queue && /\bpub\s+async\s+fn\s+queue\b/.test(pkgCombined)) {
    handlers.queue = true;
  }
  if (!handlers.tail && /\bpub\s+async\s+fn\s+tail\b/.test(pkgCombined)) {
    handlers.tail = true;
  }
  if (!handlers.email && /\bpub\s+async\s+fn\s+email\b/.test(pkgCombined)) {
    handlers.email = true;
  }
  if (!handlers.register && /\bpub\s+fn\s+register\s*\(/.test(pkgCombined)) {
    handlers.register = true;
  }

  // `AppEnv` detection from the `.mbt` source is authoritative (the `.mbti`
  // may be stale relative to a freshly generated `moonflare.generated.mbt`).
  if (handlers.fetch) {
    const fetchSig = pkgCombined.match(/\bpub\s+async\s+fn\s+fetch\s*\(([^)]*)\)/);
    if (fetchSig) {
      const parts = splitTopLevelCommas(fetchSig[1]);
      const envParam = (parts[1] || "").trim();
      const colon = envParam.indexOf(":");
      const t = colon >= 0 ? envParam.slice(colon + 1).trim() : "";
      handlers.fetchUsesAppEnv = Boolean(t) && t !== "@runtime.Env";
    }
  }
}

/**
 * Discover handlers, Durable Objects, and WorkerEntrypoints for a worker package.
 *
 * @returns {{ handlers, durableObjects, serviceEntrypoints, watchFiles }}
 */
export function discoverPackage({ moduleRoot, moduleName, pkgDir }) {
  const watchFiles = [];
  const handlers = {
    explicit: false,
    fetch: false,
    fetchUsesAppEnv: false,
    scheduled: false,
    queue: false,
    tail: false,
    email: false,
    register: false,
  };
  const durableObjects = [];
  const serviceEntrypoints = [];

  const pkgFiles = listMbtFiles(pkgDir);
  watchFiles.push(...pkgFiles);
  const pkgCombined = pkgFiles.map((f) => fs.readFileSync(f, "utf8")).join("\n");

  const mbtiPath = path.join(pkgDir, "pkg.generated.mbti");
  let mbti = null;
  if (fs.existsSync(mbtiPath)) {
    mbti = parseMbti(fs.readFileSync(mbtiPath, "utf8"));
    watchFiles.push(mbtiPath);
  }

  detectHandlers({ pkgCombined, mbti, handlers });

  const local = discoverStructsInDir(pkgDir);
  watchFiles.push(...local.watchFiles);
  const seen = new Set();
  for (const spec of local.structs) {
    seen.add(spec.name);
    if (spec.trait === "DurableObject") durableObjects.push(spec);
    else if (spec.trait === "WorkerEntrypoint") serviceEntrypoints.push(spec);
  }

  const pkgImports = parseMoonPkgImports(pkgDir);
  const cleanPkg = stripComments(pkgCombined);
  const usingRe = /\bpub\s+using\s+@([A-Za-z_][A-Za-z0-9_]*)\s*\{([^}]+)\}/g;
  let um;
  while ((um = usingRe.exec(cleanPkg)) !== null) {
    const alias = um[1];
    const importPath = pkgImports.get(alias);
    if (!importPath) continue;
    const subDir = resolveSubpackageDir({ moduleRoot, moduleName, importPath });
    if (!subDir) continue;

    const sub = discoverStructsInDir(subDir);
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

  return { handlers, durableObjects, serviceEntrypoints, watchFiles };
}
