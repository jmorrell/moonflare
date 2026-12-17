/**
 * Type-safe `AppEnv` + typed RPC client stub codegen for MoonFlare Vite plugins.
 *
 * `generateMoonflareTypes` parses `cloudflare.config.{ts,mts,js,mjs}` `env`
 * entries and the package's discovered `DurableObject` / `WorkerEntrypoint`
 * structs, then writes a `moonflare.generated.mbt` providing:
 *  - a typed `AppEnv` (one accessor per binding, snake_cased)
 *  - typed `<Name>Namespace` + `<Name>Stub` per Durable Object (with strongly
 *    typed RPC methods), and `<Name>Client` per WorkerEntrypoint
 *
 * The generated file only overwrites on-disk contents when they change, so Vite
 * watch doesn't loop. Required package imports are validated against the user's
 * `moon.pkg` before writing, and the output is written to compile with zero
 * unused-import / unused-field warnings.
 */

import fs from "node:fs";
import path from "node:path";
import { discoverPackage, parseMoonPkgImports } from "./mbti.mjs";
import { findDirUp, readModuleName } from "./shared.mjs";
import {
  decodeArgExpr,
  encodeReturnExpr,
  parseEnvBindings,
  qualifyType,
} from "./durable-objects.mjs";

function toSnakeCase(name) {
  return String(name)
    .replace(/([a-z0-9])([A-Z])/g, "$1_$2")
    .replace(/([A-Z]+)([A-Z][a-z])/g, "$1_$2")
    .replace(/[-\s]+/g, "_")
    .toLowerCase();
}

// AppEnv built-in method names and MoonBit keywords that a snake_cased binding
// key must not collide with.
const RESERVED_METHOD_NAMES = new Set(["env", "from"]);
const MOONBIT_KEYWORDS = new Set([
  "as", "async", "break", "continue", "defer", "else", "enum", "error", "false",
  "fn", "for", "guard", "if", "impl", "import", "let", "loop", "match", "mut",
  "priv", "pub", "raise", "readonly", "return", "self", "struct", "trait", "true",
  "type", "while",
]);

function safeAccessorName(name) {
  if (RESERVED_METHOD_NAMES.has(name) || MOONBIT_KEYWORDS.has(name)) {
    return `${name}_`;
  }
  return name;
}

function findCloudflareConfig(pkgDir) {
  for (const file of [
    "cloudflare.config.ts",
    "cloudflare.config.mts",
    "cloudflare.config.js",
    "cloudflare.config.mjs",
  ]) {
    const p = path.join(pkgDir, file);
    if (fs.existsSync(p)) return p;
  }
  return null;
}

function extractStringArg(args, key) {
  const m = String(args || "").match(
    new RegExp(`\\b${key}\\s*:\\s*["']([^"']+)["']`),
  );
  return m ? m[1] : null;
}

function extractStringArgAny(args, keys) {
  for (const key of keys) {
    const v = extractStringArg(args, key);
    if (v) return v;
  }
  return null;
}

// Simple constructors: positional `(env, binding)`.
const POSITIONAL_KINDS = {
  kv: { type: "@bindings.KvNamespace", fn: "kv" },
  d1: { type: "@bindings.D1Database", fn: "d1" },
  r2: { type: "@bindings.R2Bucket", fn: "r2" },
  queue: { type: "@bindings.QueueProducer", fn: "queue" },
  vectorize: { type: "@bindings.VectorizeIndex", fn: "vectorize" },
  hyperdrive: { type: "@bindings.Hyperdrive", fn: "hyperdrive" },
  analyticsEngine: { type: "@bindings.AnalyticsEngine", fn: "analytics_engine" },
  rateLimit: { type: "@bindings.RateLimiter", fn: "rate_limiter" },
};

// Constructors that take `binding~` (labelled).
const LABELLED_KINDS = {
  assets: { type: "@bindings.ServiceFetcher", fn: "assets" },
  ai: { type: "@bindings.Ai", fn: "ai" },
};

function renderAppEnvAccessor({ entry, doNames, svcNames }) {
  const method = safeAccessorName(toSnakeCase(entry.key));
  const binding = entry.key;

  if (entry.kind === "text") {
    return `pub async fn AppEnv::${method}(self : AppEnv) -> String raise @runtime.HostError {
  self.env.var_required(${JSON.stringify(binding)})
}`;
  }

  if (entry.kind === "durableObject") {
    const exportName = extractStringArg(entry.args, "exportName");
    if (exportName && doNames.has(exportName)) {
      return `pub fn AppEnv::${method}(self : AppEnv) -> ${exportName}Namespace {
  { ns: @bindings.durable_object(self.env, ${JSON.stringify(binding)}), }
}`;
    }
    return `pub fn AppEnv::${method}(self : AppEnv) -> @bindings.DurableObjectNamespace {
  @bindings.durable_object(self.env, ${JSON.stringify(binding)})
}`;
  }

  if (entry.kind === "service") {
    // Support both `bindings.worker({ exportName })` and
    // `bindings.service({ entrypoint })`.
    const entrypoint = extractStringArgAny(entry.args, ["entrypoint", "exportName"]);
    if (entrypoint && svcNames.has(entrypoint)) {
      return `pub fn AppEnv::${method}(self : AppEnv) -> ${entrypoint}Client {
  { svc: @bindings.service(self.env, ${JSON.stringify(binding)}), }
}`;
    }
    return `pub fn AppEnv::${method}(self : AppEnv) -> @bindings.ServiceFetcher {
  @bindings.service(self.env, ${JSON.stringify(binding)})
}`;
  }

  const positional = POSITIONAL_KINDS[entry.kind];
  if (positional) {
    return `pub fn AppEnv::${method}(self : AppEnv) -> ${positional.type} {
  @bindings.${positional.fn}(self.env, ${JSON.stringify(binding)})
}`;
  }

  const labelled = LABELLED_KINDS[entry.kind];
  if (labelled) {
    return `pub fn AppEnv::${method}(self : AppEnv) -> ${labelled.type} {
  @bindings.${labelled.fn}(self.env, binding=${JSON.stringify(binding)})
}`;
  }

  return null;
}

function renderNamespace(spec) {
  const name = spec.name;
  return [
    `pub struct ${name}Namespace {
  priv ns : @bindings.DurableObjectNamespace
}`,
    `pub fn ${name}Namespace::get_by_name(
  self : ${name}Namespace,
  name : String,
  location_hint? : String,
) -> ${name}Stub {
  { stub: self.ns.get_by_name(name, location_hint?), }
}`,
    `pub fn ${name}Namespace::get_by_id(
  self : ${name}Namespace,
  id : String,
  location_hint? : String,
) -> ${name}Stub {
  { stub: self.ns.get_by_id(id, location_hint?), }
}`,
    `pub async fn ${name}Namespace::new_unique_id(
  self : ${name}Namespace,
  jurisdiction? : String,
) -> String raise @runtime.HostError {
  self.ns.new_unique_id(jurisdiction?)
}`,
  ];
}

function renderTypedRpcMethod({ typeName, receiver, method, ownerAlias }) {
  const rpcParams = method.params.slice(1);
  for (const p of rpcParams) {
    if (p.label) {
      throw new Error(
        `[moonflare/vite] RPC method "${method.name}" has a labelled parameter ` +
          `"${p.name}~" which cannot be marshalled over Workers RPC. Use a ` +
          `positional parameter instead.`,
      );
    }
  }
  const decls = rpcParams.map(
    (p) => `${p.name} : ${qualifyType(p.type, { ownerAlias, userAlias: null })}`,
  );
  const encodings = rpcParams.map((p) =>
    encodeReturnExpr(p.type, p.name, { ownerAlias, userAlias: null }),
  );
  const argsExpr = encodings.length ? `args=[${encodings.join(", ")}]` : "";
  const rpcCall = argsExpr
    ? `self.${receiver}.rpc(${JSON.stringify(method.name)}, ${argsExpr})`
    : `self.${receiver}.rpc(${JSON.stringify(method.name)})`;
  const returnType = qualifyType(method.returnType, { ownerAlias, userAlias: null });

  const allDecls = [`self : ${typeName}`, ...decls];
  const sig =
    allDecls.length === 1
      ? `(${allDecls[0]})`
      : `(\n  ${allDecls.join(",\n  ")},\n)`;

  if (method.returnType === "Unit") {
    return `pub async fn ${typeName}::${method.name}${sig} -> Unit raise Error {
  let _ = ${rpcCall}
  ()
}`;
  }

  const decode = decodeArgExpr(method.returnType, "raw", { ownerAlias, userAlias: null });
  return `pub async fn ${typeName}::${method.name}${sig} -> ${returnType} raise Error {
  let raw = ${rpcCall}
  ${decode}
}`;
}

function renderStub(spec) {
  const name = spec.name;
  const stubName = `${name}Stub`;
  const ownerAlias = spec.pkgAlias;
  const items = [
    `pub struct ${stubName} {
  priv stub : @bindings.DurableObjectStub
}`,
    `pub async fn ${stubName}::fetch(
  self : ${stubName},
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> @bindings.FetchResponse raise @runtime.HostError {
  self.stub.fetch(url, http_method~, headers~, body~)
}`,
  ];
  for (const method of spec.rpcMethods) {
    items.push(
      renderTypedRpcMethod({ typeName: stubName, receiver: "stub", method, ownerAlias }),
    );
  }
  return items;
}

function renderClient(spec) {
  const name = spec.name;
  const clientName = `${name}Client`;
  const ownerAlias = spec.pkgAlias;
  const items = [
    `pub struct ${clientName} {
  priv svc : @bindings.ServiceFetcher
}`,
    `pub async fn ${clientName}::fetch(
  self : ${clientName},
  url : String,
  http_method~ : String = "GET",
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> @bindings.FetchResponse raise @runtime.HostError {
  self.svc.fetch(url, http_method~, headers~, body~)
}`,
  ];
  for (const method of spec.rpcMethods) {
    items.push(
      renderTypedRpcMethod({ typeName: clientName, receiver: "svc", method, ownerAlias }),
    );
  }
  return items;
}

function assembleContent({
  envBindings,
  doNames,
  svcNames,
  durableObjects,
  serviceEntrypoints,
}) {
  const items = [];

  items.push(`pub struct AppEnv {
  priv env : @runtime.Env
}`);
  items.push(`pub fn AppEnv::from(raw_env : @runtime.Env) -> AppEnv {
  { env: raw_env, }
}`);
  items.push(`pub fn AppEnv::env(self : AppEnv) -> @runtime.Env {
  self.env
}`);

  for (const entry of envBindings) {
    const accessor = renderAppEnvAccessor({ entry, doNames, svcNames });
    if (accessor) items.push(accessor);
  }

  for (const spec of durableObjects) {
    items.push(...renderNamespace(spec));
    items.push(...renderStub(spec));
  }
  for (const spec of serviceEntrypoints) {
    items.push(...renderClient(spec));
  }

  return `// Generated by moonflare/vite — DO NOT EDIT.
${items.map((item) => `///|\n${item}`).join("\n\n")}
`;
}

/**
 * Validate that every `@alias.` reference in the generated file resolves to a
 * package imported by the user's `moon.pkg` (default alias) or a discovered
 * subpackage alias. Throws a clear, actionable error naming missing imports.
 */
function validateGeneratedImports({ content, pkgDir, durableObjects, serviceEntrypoints }) {
  const imports = parseMoonPkgImports(pkgDir); // Map<alias, path>
  const byPath = new Map();
  for (const [alias, p] of imports) byPath.set(p, alias);

  const KNOWN = {
    runtime: "jmorrell/moonflare/src/runtime",
    bindings: "jmorrell/moonflare/src/bindings",
    http: "jmorrell/moonflare/src/http",
    json: "moonbitlang/core/json",
  };
  const aliasToPath = {};
  for (const spec of [...durableObjects, ...serviceEntrypoints]) {
    if (spec.pkgAlias && spec.importPath) aliasToPath[spec.pkgAlias] = spec.importPath;
  }

  const aliases = new Set();
  const re = /@([A-Za-z_][A-Za-z0-9_]*)\./g;
  let m;
  while ((m = re.exec(content))) aliases.add(m[1]);

  const missing = [];
  for (const alias of aliases) {
    const p = KNOWN[alias] || aliasToPath[alias];
    if (!p) continue;
    if (!byPath.has(p)) missing.push(p);
  }
  if (missing.length) {
    throw new Error(
      `[moonflare/vite] moonflare.generated.mbt references packages that are not imported in ` +
        `${path.join(pkgDir, "moon.pkg")}. Add the missing import(s) to the \`import { ... }\` block:\n` +
        missing.map((p) => `  ${JSON.stringify(p)},`).join("\n"),
    );
  }
}

/**
 * Generate (or refresh) `moonflare.generated.mbt` in `pkgDir`.
 *
 * @returns {{ generatedPath, content, changed, envBindings, durableObjects, serviceEntrypoints }}
 */
export function generateMoonflareTypes({ pkgDir, moduleRoot, moduleName }) {
  const root = moduleRoot || findDirUp(pkgDir, ["moon.mod", "moon.mod.json"]);
  const name = moduleName || readModuleName(root);

  const cfgPath = findCloudflareConfig(pkgDir);
  const envBindings = cfgPath
    ? parseEnvBindings(fs.readFileSync(cfgPath, "utf8"))
    : [];

  const { durableObjects, serviceEntrypoints } = discoverPackage({
    moduleRoot: root,
    moduleName: name,
    pkgDir,
  });

  const doNames = new Set(durableObjects.map((d) => d.name));
  const svcNames = new Set(serviceEntrypoints.map((s) => s.name));

  const content = assembleContent({
    envBindings,
    doNames,
    svcNames,
    durableObjects,
    serviceEntrypoints,
  });

  validateGeneratedImports({ content, pkgDir, durableObjects, serviceEntrypoints });

  const generatedPath = path.join(pkgDir, "moonflare.generated.mbt");
  let changed = false;
  const existing = fs.existsSync(generatedPath)
    ? fs.readFileSync(generatedPath, "utf8")
    : null;
  if (existing !== content) {
    fs.writeFileSync(generatedPath, content, "utf8");
    changed = true;
  }

  return {
    generatedPath,
    content,
    changed,
    envBindings,
    durableObjects,
    serviceEntrypoints,
  };
}
