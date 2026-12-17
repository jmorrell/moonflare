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

/** snake_case a binding key into a valid MoonBit method name (digit-prefix safe). */
function snakeCaseAccessor(key) {
  let name = toSnakeCase(key);
  if (/^[0-9]/.test(name)) name = `_${name}`;
  return safeAccessorName(name);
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
  const method = snakeCaseAccessor(entry.key);
  const binding = entry.key;

  if (entry.kind === "text" || entry.kind === "secret") {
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
    // `bindings.service({ entrypoint })`. Only classify a binding as a LOCAL
    // `<X>Client` when the target worker is absent/self; a remote worker
    // (`service: "other"` / `worker: "other"`) falls back to ServiceFetcher.
    const entrypoint = extractStringArgAny(entry.args, ["entrypoint", "exportName"]);
    const remote = extractStringArgAny(entry.args, ["service", "worker"]);
    const isLocal = !remote || remote === "self";
    if (isLocal && entrypoint && svcNames.has(entrypoint)) {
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
  // Required labelled (`foo~`) and defaulted params are not marshalable.
  for (const p of rpcParams) {
    if ((p.label && !p.optional) || p.hasDefault) {
      const kind = p.hasDefault ? "defaulted" : "required labelled";
      throw new Error(
        `[moonflare/vite] RPC method "${method.name}" has a ${kind} parameter ` +
          `"${p.name}${p.hasDefault ? "~ : T = ..." : "~"}" which cannot be marshalled ` +
          `over Workers RPC. Use a positional or optional-labelled (\`${p.name}? : T\`) ` +
          `parameter instead.`,
      );
    }
  }
  const decls = rpcParams.map((p) => {
    const t = qualifyType(p.type, { ownerAlias, userAlias: null });
    return p.optional ? `${p.name}? : ${t}` : `${p.name} : ${t}`;
  });
  const encodings = rpcParams.map((p) => {
    if (p.optional) {
      // `match foo { Some(v) => ToJson::to_json(v); None => Json::null() }`
      return `(match ${p.name} { Some(v) => ${encodeReturnExpr(p.type, "v", {
        ownerAlias,
        userAlias: null,
      })}; None => Json::null() })`;
    }
    return encodeReturnExpr(p.type, p.name, { ownerAlias, userAlias: null });
  });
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
    if (method.name === "fetch") continue; // avoid duplicate `fetch` on the stub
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
    if (method.name === "fetch") continue; // avoid duplicate `fetch` on `<Svc>Client`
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

  // Guard against AppEnv accessor name collisions (e.g. `FOO_BAR` and `FooBar`
  // both snake_case to `foo_bar`).
  const seen = new Map();
  for (const entry of envBindings) {
    const method = snakeCaseAccessor(entry.key);
    const prev = seen.get(method);
    if (prev && prev !== entry.key) {
      throw new Error(
        `[moonflare/vite] AppEnv binding keys "${prev}" and "${entry.key}" both map to ` +
          `method "${method}". Rename one of the bindings to avoid a collision.`,
      );
    }
    seen.set(method, entry.key);
  }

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

  return `// Generated by MoonFlare (moonflare/vite) — DO NOT EDIT.
${items.map((item) => `///|\n${item}`).join("\n\n")}
`;
}

/**
 * Validate that every `@alias.` reference in the generated file resolves to the
 * EXACT package path imported by the user's `moon.pkg` (or a discovered
 * subpackage alias). Throws a clear, actionable error naming missing aliases.
 */
function validateGeneratedImports({ content, pkgDir, durableObjects, serviceEntrypoints }) {
  const imports = parseMoonPkgImports(pkgDir); // Map<alias, path>

  const KNOWN = {
    runtime: "jmorrell/moonflare/src/runtime",
    bindings: "jmorrell/moonflare/src/bindings",
    http: "jmorrell/moonflare/src/http",
    json: "moonbitlang/core/json",
  };
  const aliasToPath = {};
  for (const spec of [...durableObjects, ...serviceEntrypoints]) {
    if (spec.pkgAlias && spec.importPath) aliasToPath[spec.pkgAlias] = spec.importPath;
    // Include the subpackage's own imports so re-exported types referencing
    // e.g. `@models.Item` (imported by `notes/moon.pkg`) resolve.
    if (spec.importMap) Object.assign(aliasToPath, spec.importMap);
  }

  const aliases = new Set();
  const re = /@([A-Za-z_][A-Za-z0-9_]*)\./g;
  let m;
  while ((m = re.exec(content))) aliases.add(m[1]);

  const missing = [];
  for (const alias of aliases) {
    const expectedPath = KNOWN[alias] || aliasToPath[alias];
    if (!expectedPath) {
      throw new Error(
        `[moonflare/vite] moonflare.generated.mbt references "@${alias}." which has no known ` +
          `import path. Add the package to the \`import { ... }\` block in ` +
          `${path.join(pkgDir, "moon.pkg")}.`,
      );
    }
    if (imports.get(alias) !== expectedPath) {
      missing.push({ alias, expectedPath });
    }
  }
  if (missing.length) {
    throw new Error(
      `[moonflare/vite] moonflare.generated.mbt references packages that are not imported ` +
        `(under the exact expected alias) in ${path.join(pkgDir, "moon.pkg")}. Add the missing ` +
        `import(s) to the \`import { ... }\` block:\n` +
        missing
          .map(({ alias, expectedPath }) => `  ${JSON.stringify(expectedPath)} as @${alias},`)
          .join("\n"),
    );
  }
}

/**
 * Generate (or refresh) `moonflare.generated.mbt` in `pkgDir`.
 *
 * @param {object} opts
 * @param {boolean} [opts.force] Overwrite an existing non-MoonFlare-generated file.
 * @param {string} [opts.target] Compilation target (target-gates discovery).
 * @returns {{ generatedPath, content, changed, envBindings, durableObjects, serviceEntrypoints }}
 */
export function generateMoonflareTypes({ pkgDir, moduleRoot, moduleName, force = false, target }) {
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
    target,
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
  const GENERATED_MARKER = "// Generated by MoonFlare";
  let changed = false;
  const existing = fs.existsSync(generatedPath)
    ? fs.readFileSync(generatedPath, "utf8")
    : null;
  if (existing !== null && !existing.startsWith(GENERATED_MARKER) && force !== true) {
    throw new Error(
      `[moonflare/vite] Refusing to overwrite ${generatedPath}: the file was not generated by ` +
        `MoonFlare. Delete it, or pass { force: true } to overwrite it.`,
    );
  }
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
