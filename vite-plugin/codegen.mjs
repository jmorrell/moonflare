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
 * watch doesn't loop.
 */

import fs from "node:fs";
import path from "node:path";
import { discoverPackage } from "./mbti.mjs";
import { findDirUp, readModuleName, stripComments } from "./shared.mjs";
import { decodeArgExpr, encodeReturnExpr, qualifyType } from "./durable-objects.mjs";

function toSnakeCase(name) {
  return String(name)
    .replace(/([a-z0-9])([A-Z])/g, "$1_$2")
    .replace(/([A-Z]+)([A-Z][a-z])/g, "$1_$2")
    .replace(/[-\s]+/g, "_")
    .toLowerCase();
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

function parseEnvBindings(cfgText) {
  const clean = stripComments(cfgText);
  const envBlock = clean.match(/\benv\s*:\s*\{([\s\S]*?)\n\s*\}/);
  if (!envBlock) return [];
  const body = envBlock[1];
  const entries = [];
  const re =
    /([A-Za-z_$][A-Za-z0-9_$]*)\s*:\s*bindings\.([A-Za-z_$][A-Za-z0-9_$]*)\s*\(([^)]*)\)/g;
  let m;
  while ((m = re.exec(body)) !== null) {
    entries.push({ key: m[1], kind: m[2], args: m[3].trim() });
  }
  return entries;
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
  const method = toSnakeCase(entry.key);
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
    const entrypoint = extractStringArg(entry.args, "entrypoint");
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

function renderTypedRpcMethod({ typeName, receiver, method }) {
  const rpcParams = method.params.slice(1);
  const decls = rpcParams.map((p) => `${p.name} : ${qualifyType(p.type, null)}`);
  const encodings = rpcParams.map((p) => encodeReturnExpr(p.type, p.name, null));
  const argsExpr = encodings.length ? `args=[${encodings.join(", ")}]` : "";
  const rpcCall = argsExpr
    ? `self.${receiver}.rpc(${JSON.stringify(method.name)}, ${argsExpr})`
    : `self.${receiver}.rpc(${JSON.stringify(method.name)})`;
  const returnType = qualifyType(method.returnType, null);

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

  const decode = decodeArgExpr(method.returnType, "raw", null);
  return `pub async fn ${typeName}::${method.name}${sig} -> ${returnType} raise Error {
  let raw = ${rpcCall}
  ${decode}
}`;
}

function renderStub(spec) {
  const name = spec.name;
  const stubName = `${name}Stub`;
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
      renderTypedRpcMethod({ typeName: stubName, receiver: "stub", method }),
    );
  }
  return items;
}

function renderClient(spec) {
  const name = spec.name;
  const clientName = `${name}Client`;
  const items = [
    `pub struct ${clientName} {
  priv svc : @bindings.ServiceFetcher
}`,
  ];
  for (const method of spec.rpcMethods) {
    items.push(
      renderTypedRpcMethod({ typeName: clientName, receiver: "svc", method }),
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
