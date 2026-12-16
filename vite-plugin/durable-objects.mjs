/**
 * Automatic discovery & RPC codegen for MoonBit struct-based Durable Objects.
 *
 * Supports:
 * 1. Local structs in the worker package (`counter.mbt` next to `worker.mbt`).
 * 2. Cross-package re-exported structs via MoonBit's native
 *    `pub using @counter { type Counter }` syntax.
 *
 * Any `pub struct Name` with `pub fn Name::new(ctx : @bindings.DurableObjectContext[, env : @runtime.Env])`
 * is automatically exported as a Cloudflare `DurableObject` class with:
 * - `fetch` (if `Name::fetch` is defined)
 * - `alarm` (if `Name::alarm` is defined)
 * - real Workers RPC methods for every other `pub [async] fn Name::<method>(self, ...)`
 */

import fs from "node:fs";
import path from "node:path";

function stripComments(source) {
  return source
    .replace(/\/\/[^\n]*/g, "")
    .replace(/\/\*[\s\S]*?\*\//g, "");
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
  // Handle optional / labelled suffixes like `amount? : Int` or `amount : Int = 1`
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

function extractMethodsForStruct(sourcesText, structName) {
  const clean = stripComments(sourcesText);
  const fnRe = new RegExp(
    `\\bpub\\s+(?:(async)\\s+)?fn\\s+${structName}::([A-Za-z_][A-Za-z0-9_]*)\\s*\\(`,
    "g",
  );
  const methods = [];
  let m;
  while ((m = fnRe.exec(clean)) !== null) {
    const isAsync = Boolean(m[1]);
    const methodName = m[2];
    // Find matching closing paren for parameter list
    let idx = fnRe.lastIndex;
    let depth = 1;
    while (idx < clean.length && depth > 0) {
      if (clean[idx] === "(") depth++;
      else if (clean[idx] === ")") depth--;
      idx++;
    }
    const paramsRaw = clean.slice(fnRe.lastIndex, idx - 1).trim();
    // Parse return type up to `{`
    const rest = clean.slice(idx);
    const braceIdx = rest.indexOf("{");
    const sigTail = (braceIdx >= 0 ? rest.slice(0, braceIdx) : rest).trim();
    let returnType = "Unit";
    const arrowMatch = sigTail.match(/^->\s*([^\n]+?)(?:\s+(?:raise|noraise)\b|$)/);
    if (arrowMatch) {
      returnType = arrowMatch[1].trim();
    }
    const raises = /\braise\b/.test(sigTail);
    const params = splitTopLevelCommas(paramsRaw).map(parseParam);
    methods.push({ name: methodName, isAsync, raises, params, returnType });
  }
  return methods;
}

function buildDoSpec(structName, sourcesText) {
  const methods = extractMethodsForStruct(sourcesText, structName);
  const ctor = methods.find((m) => m.name === "new");
  if (!ctor) return null;
  if (
    ctor.params.length < 1 ||
    !ctor.params[0].type.includes("DurableObjectContext")
  ) {
    return null;
  }

  const ctorTakesEnv = ctor.params.length >= 2;
  const fetchMethod = methods.find((m) => m.name === "fetch") || null;
  const alarmMethod = methods.find((m) => m.name === "alarm") || null;
  const rpcMethods = methods.filter(
    (m) =>
      m.name !== "new" &&
      m.name !== "fetch" &&
      m.name !== "alarm" &&
      m.params.length >= 1 &&
      m.params[0].name === "self",
  );

  return {
    name: structName,
    ctorTakesEnv,
    ctorIsAsync: Boolean(ctor.isAsync),
    ctorRaises: Boolean(ctor.raises),
    hasFetch: Boolean(fetchMethod),
    hasAlarm: Boolean(alarmMethod),
    rpcMethods,
  };
}

/**
 * Discover all struct-based Durable Objects exported by `pkgDir`, both local
 * and re-exported via `pub using @alias { type Name }`.
 */
export function discoverDurableObjects({ moduleRoot, moduleName, pkgDir }) {
  const pkgFiles = listMbtFiles(pkgDir);
  const pkgCombined = pkgFiles.map((f) => fs.readFileSync(f, "utf8")).join("\n");
  const cleanPkg = stripComments(pkgCombined);
  const watchFiles = [];
  const specs = [];
  const seen = new Set();

  // 1. Local `pub struct Name` in pkgDir
  const structRe = /\bpub(?:\(all\))?\s+struct\s+([A-Z][A-Za-z0-9_]*)\b/g;
  let sm;
  while ((sm = structRe.exec(cleanPkg)) !== null) {
    const name = sm[1];
    if (seen.has(name)) continue;
    const spec = buildDoSpec(name, pkgCombined);
    if (spec) {
      seen.add(name);
      specs.push(spec);
    }
  }

  // 2. Cross-package re-exports: `pub using @alias { type Name, ... }`
  const pkgImports = parseMoonPkgImports(pkgDir);
  const usingRe = /\bpub\s+using\s+@([A-Za-z_][A-Za-z0-9_]*)\s*\{([^}]+)\}/g;
  let um;
  while ((um = usingRe.exec(cleanPkg)) !== null) {
    const alias = um[1];
    const itemsRaw = um[2];
    const importPath = pkgImports.get(alias);
    if (!importPath) continue;
    const subDir = resolveSubpackageDir({ moduleRoot, moduleName, importPath });
    if (!subDir) continue;
    const subFiles = listMbtFiles(subDir);
    watchFiles.push(...subFiles);
    const subPkgManifest = path.join(subDir, "moon.pkg");
    if (fs.existsSync(subPkgManifest)) watchFiles.push(subPkgManifest);
    const subCombined = subFiles
      .map((f) => fs.readFileSync(f, "utf8"))
      .join("\n");

    const typeRe = /\btype\s+([A-Z][A-Za-z0-9_]*)\b/g;
    let tm;
    while ((tm = typeRe.exec(itemsRaw)) !== null) {
      const name = tm[1];
      if (seen.has(name)) continue;
      const spec = buildDoSpec(name, subCombined);
      if (spec) {
        seen.add(name);
        specs.push(spec);
      }
    }
  }

  return { durableObjects: specs, watchFiles };
}

function decodeArgExpr(type, indexExpr, argLabel) {
  const t = type.trim();
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(if ${indexExpr} >= args.length() { None } else { match args[${indexExpr}] { Null => None; _ => Some(${decodeArgExpr(inner, indexExpr, argLabel)}) } })`;
  }
  const argAt = `(if ${indexExpr} < args.length() { args[${indexExpr}] } else { fail("Missing RPC argument ${argLabel}") })`;
  switch (t) {
    case "Int":
    case "Int32":
      return `(match ${argAt} { Number(n, ..) => n.to_int(); _ => fail("RPC argument ${argLabel} must be an Int") })`;
    case "Int64":
      return `(match ${argAt} { Number(n, ..) => n.to_int64(); _ => fail("RPC argument ${argLabel} must be an Int64") })`;
    case "Double":
      return `(match ${argAt} { Number(n, ..) => n; _ => fail("RPC argument ${argLabel} must be a Double") })`;
    case "Bool":
      return `(match ${argAt} { True => true; False => false; _ => fail("RPC argument ${argLabel} must be a Bool") })`;
    case "String":
      return `(match ${argAt} { String(s) => s; _ => fail("RPC argument ${argLabel} must be a String") })`;
    case "Json":
    case "@json.Json":
      return argAt;
    case "Array[String]":
      return `(match ${argAt} { Array(items) => { let out : Array[String] = []; for item in items { match item { String(s) => out.push(s); _ => fail("Expected string element in ${argLabel}") } }; out }; _ => fail("RPC argument ${argLabel} must be Array[String]") })`;
    case "Array[Int]":
    case "Array[Int32]":
      return `(match ${argAt} { Array(items) => { let out : Array[Int32] = []; for item in items { match item { Number(n, ..) => out.push(n.to_int()); _ => fail("Expected int element in ${argLabel}") } }; out }; _ => fail("RPC argument ${argLabel} must be Array[Int]") })`;
    case "Array[Json]":
      return `(match ${argAt} { Array(items) => items; _ => fail("RPC argument ${argLabel} must be Array[Json]") })`;
    default:
      throw new Error(
        `[moonflare/vite] Unsupported Durable Object RPC parameter type "${t}" for argument "${argLabel}". ` +
          "Supported types: Int/Int32, Int64, Double, Bool, String, Json, Array[String|Int|Json], and T?.",
      );
  }
}

function encodeReturnExpr(type, valueExpr) {
  const t = type.trim();
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${valueExpr} { Some(v) => ${encodeReturnExpr(inner, "v")}; None => Json::null() })`;
  }
  switch (t) {
    case "Unit":
      return `{ let _ = ${valueExpr}; Json::null() }`;
    case "Int":
    case "Int32":
      return `Json::number((${valueExpr}).to_double())`;
    case "Int64":
      return `Json::number((${valueExpr}).to_double())`;
    case "Double":
      return `Json::number(${valueExpr})`;
    case "Bool":
      return `Json::boolean(${valueExpr})`;
    case "String":
      return `Json::string(${valueExpr})`;
    case "Json":
    case "@json.Json":
      return valueExpr;
    case "Array[String]":
      return `{ let out : Array[Json] = []; for item in ${valueExpr} { out.push(Json::string(item)) }; Json::array(out) }`;
    case "Array[Int]":
    case "Array[Int32]":
      return `{ let out : Array[Json] = []; for item in ${valueExpr} { out.push(Json::number(item.to_double())) }; Json::array(out) }`;
    case "Array[Json]":
      return `Json::array(${valueExpr})`;
    default:
      throw new Error(
        `[moonflare/vite] Unsupported Durable Object RPC return type "${t}". ` +
          "Supported types: Unit, Int/Int32, Int64, Double, Bool, String, Json, Array[String|Int|Json], and T?.",
      );
  }
}

/**
 * Emit MoonBit helper functions + `mf_init` registrations for discovered
 * struct-based Durable Objects (including per-do_id instance caching!).
 */
export function renderDurableObjectMoonbitCode({ durableObjects, userAlias }) {
  const helperBlocks = [];
  const initLines = [];

  for (const spec of durableObjects) {
    const cls = spec.name;
    const mapName = `mf_do_${cls}_instances`;
    const getterName = `mf_do_${cls}_get`;
    const ctorCall = spec.ctorTakesEnv
      ? `@${userAlias}.${cls}::new(ctx, env)`
      : `@${userAlias}.${cls}::new(ctx)`;

    const getterAsync = spec.ctorIsAsync ? "async " : "";
    const getterRaise = spec.ctorRaises ? " raise Error" : "";

    helperBlocks.push(`///|
let ${mapName} : Map[String, @${userAlias}.${cls}] = Map([])

///|
${getterAsync}fn ${getterName}(
  ctx : @bindings.DurableObjectContext,
  env : @runtime.Env,
) -> @${userAlias}.${cls}${getterRaise} {
  let _ = env
  match ${mapName}.get(ctx.do_id) {
    Some(inst) => inst
    None => {
      let inst = ${ctorCall}
      ${mapName}.set(ctx.do_id, inst)
      inst
    }
  }
}`);

    if (spec.hasFetch) {
      initLines.push(`  @bindings.on_durable_object_fetch_with_env(${JSON.stringify(cls)}, async fn(ctx, env, req) {
    let inst = ${getterName}(ctx, env)
    inst.fetch(req)
  })`);
    }

    if (spec.hasAlarm) {
      initLines.push(`  @bindings.on_durable_object_alarm_with_env(${JSON.stringify(cls)}, async fn(ctx, env) {
    let inst = ${getterName}(ctx, env)
    inst.alarm()
  })`);
    }

    if (spec.rpcMethods.length > 0) {
      const arms = [];
      for (const method of spec.rpcMethods) {
        const rpcParams = method.params.slice(1); // drop `self`
        const argBindings = rpcParams.map((p, idx) => {
          const expr = decodeArgExpr(p.type, String(idx), `${cls}.${method.name}(${p.name})`);
          return `        let arg_${idx} = ${expr}`;
        });
        const callArgs = rpcParams.map((_, idx) => `arg_${idx}`).join(", ");
        const callExpr = `inst.${method.name}(${callArgs})`;
        const encoded = encodeReturnExpr(method.returnType, "res");
        arms.push(`      ${JSON.stringify(method.name)} => {
${argBindings.length > 0 ? `${argBindings.join("\n")}\n` : ""}        let res = ${callExpr}
        ${encoded}
      }`);
      }
      initLines.push(`  @bindings.on_durable_object_rpc(${JSON.stringify(cls)}, async fn(ctx, env, method_name, args) {
    let _ = args
    let inst = ${getterName}(ctx, env)
    match method_name {
${arms.join("\n")}
      _ => fail("Unknown Durable Object RPC method: ${cls}.\\{method_name}")
    }
  })`);
    }
  }

  return { helperBlocks, initLines };
}
