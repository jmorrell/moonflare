/**
 * Cloudflare worker config loading via `@cloudflare/config`.
 *
 * Uses the exact same loader as the `cf` CLI and `@cloudflare/vite-plugin`
 * (`loadAndParseConfig`) so real TypeScript configs — imports, spreads,
 * helpers, `defineConfig(({ isPreview }) => ...)` — evaluate faithfully.
 *
 * When a partial/dev config fails schema validation (e.g. missing
 * `compatibilityDate` in a unit-test fixture), falls back to `loadConfig`
 * (raw evaluation) and resolves function/promise configs with `ctx`.
 */

import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";

const CLOUDFLARE_CONFIG_CACHE = new Map();

/**
 * Extract the best runnable entry target from a `package.json` `"exports"`
 * field, handling:
 *  - string shorthand (`"exports": "./dist/index.mjs"`)
 *  - top-level conditional objects (`"exports": { "import": "...", "default": "..." }`)
 *  - subpath maps (`"exports": { ".": ... }`)
 *  - nested conditional objects and fallback arrays
 */
function resolveExportEntry(exp) {
  if (typeof exp === "string") return exp;
  if (Array.isArray(exp)) {
    for (const item of exp) {
      const resolved = resolveExportEntry(item);
      if (resolved) return resolved;
    }
    return null;
  }
  if (!exp || typeof exp !== "object") return null;
  if (Object.prototype.hasOwnProperty.call(exp, ".")) {
    return resolveExportEntry(exp["."]);
  }
  const keys = Object.keys(exp);
  if (keys.length === 0) return null;
  // Subpath export map without a root "." entry: root is not exported.
  if (keys.every((k) => k.startsWith("."))) return null;
  for (const cond of ["import", "node", "default", "require"]) {
    if (Object.prototype.hasOwnProperty.call(exp, cond)) {
      const resolved = resolveExportEntry(exp[cond]);
      if (resolved) return resolved;
    }
  }
  return null;
}

function resolveFromPackageJson(pkgJsonPath) {
  if (!fs.existsSync(pkgJsonPath)) return null;
  const pkg = JSON.parse(fs.readFileSync(pkgJsonPath, "utf8"));
  const entry =
    pkg.exports !== undefined
      ? resolveExportEntry(pkg.exports)
      : pkg.module || pkg.main;
  if (typeof entry === "string") {
    return pathToFileURL(path.resolve(path.dirname(pkgJsonPath), entry)).href;
  }
  return null;
}

/**
 * Resolve an ESM/CJS package entry starting from `startDir`, walking up
 * ancestor directories so consumer-installed `@cloudflare/config` (including
 * ESM-only string or top-level conditional `"exports"`, or unhoisted
 * `node_modules/cf/node_modules/@cloudflare/config`) resolves cleanly when
 * `moonflare` is installed via a local `file:` symlink.
 */
export function resolvePackageFromRoot(pkgName, startDir, options = {}) {
  const pkgParts = pkgName.split("/");
  const viaPackages = Array.isArray(options.viaPackages)
    ? options.viaPackages
    : pkgName === "@cloudflare/config"
      ? ["cf"]
      : [];

  let dir = path.resolve(startDir);
  while (true) {
    // 1. Direct `node_modules/<pkgName>/package.json` at this level.
    const direct = resolveFromPackageJson(
      path.join(dir, "node_modules", ...pkgParts, "package.json"),
    );
    if (direct) return direct;

    // 2. Unhoisted nested `node_modules/<via>/node_modules/<pkgName>` (and
    //    pnpm symlinked virtual-store sibling) at this level before walking up
    //    to an ancestor `node_modules`.
    for (const via of viaPackages) {
      const viaDir = path.join(dir, "node_modules", ...via.split("/"));
      if (!fs.existsSync(viaDir)) continue;
      const nested = resolveFromPackageJson(
        path.join(viaDir, "node_modules", ...pkgParts, "package.json"),
      );
      if (nested) return nested;
      try {
        const realViaDir = fs.realpathSync(viaDir);
        if (realViaDir !== viaDir) {
          const realNested = resolveFromPackageJson(
            path.join(realViaDir, "node_modules", ...pkgParts, "package.json"),
          );
          if (realNested) return realNested;
          const viaDepth = via.split("/").length;
          let nmDir = realViaDir;
          for (let i = 0; i < viaDepth; i++) nmDir = path.dirname(nmDir);
          if (path.basename(nmDir) === "node_modules") {
            const sibling = resolveFromPackageJson(
              path.join(nmDir, ...pkgParts, "package.json"),
            );
            if (sibling) return sibling;
          }
        }
      } catch {
        // ignore broken symlinks
      }
    }

    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }

  // Final fallback for extensionless/CJS-only entries or NODE_PATH layouts.
  try {
    const req = createRequire(path.join(path.resolve(startDir), "package.json"));
    return pathToFileURL(req.resolve(pkgName)).href;
  } catch {
    return null;
  }
}

async function importCloudflareConfig(projectRoot) {
  const resolvedUrl = projectRoot
    ? resolvePackageFromRoot("@cloudflare/config", projectRoot)
    : null;
  const cacheKey = resolvedUrl || "@cloudflare/config";
  if (CLOUDFLARE_CONFIG_CACHE.has(cacheKey)) {
    return CLOUDFLARE_CONFIG_CACHE.get(cacheKey);
  }
  const mod = resolvedUrl
    ? await import(resolvedUrl)
    : await import("@cloudflare/config");
  CLOUDFLARE_CONFIG_CACHE.set(cacheKey, mod);
  return mod;
}

const ENV_BINDING_KINDS = {
  kv: "kv",
  d1: "d1",
  r2: "r2",
  "durable-object": "durableObject",
  worker: "service",
  queue: "queue",
  ai: "ai",
  vectorize: "vectorize",
  hyperdrive: "hyperdrive",
  "analytics-engine-dataset": "analytics",
  "rate-limit": "rateLimit",
  assets: "assets",
  text: "var",
  secret: "secret",
  json: "json",
  images: "images",
  workflow: "workflow",
  browser: "browser",
  pipeline: "pipeline",
  "secrets-store-secret": "secretsStore",
  stream: "stream",
  "dispatch-namespace": "dispatchNamespace",
  "send-email": "sendEmail",
  "worker-loader": "workerLoader",
  "ai-search": "aiSearch",
  "ai-search-namespace": "aiSearchNamespace",
  "analytics-sql": "analyticsSql",
  artifacts: "artifacts",
  flagship: "flagship",
  media: "media",
  "oidc-token": "oidcToken",
  "realtime-kit": "realtimeKit",
  "version-metadata": "versionMetadata",
  "mtls-certificate": "mtlsCertificate",
  "vpc-service": "vpcService",
  "vpc-network": "vpcNetwork",
  k2: "k2",
  "federated-credential": "federatedCredential",
};

const HISTORICAL_DURABLE_OBJECT_STATES = new Set([
  "deleted",
  "renamed",
  "transferred",
]);

function isLocalWorkerTarget(def, workerName) {
  return (
    !def.worker ||
    def.worker === "self" ||
    (typeof workerName === "string" && def.worker === workerName)
  );
}

/**
 * Project an evaluated `cloudflare.config` value into the structured worker
 * metadata used by Moonflare's codegen and export validation.
 */
export function normalizeWorkerConfig(config) {
  const worker =
    config && typeof config === "object" && config.worker && typeof config.worker === "object"
      ? config.worker
      : config && typeof config === "object"
        ? config
        : {};
  const name = typeof worker.name === "string" ? worker.name : null;

  const env = [];
  for (const [key, def] of Object.entries(worker.env || {})) {
    if (!def || typeof def !== "object" || typeof def.type !== "string") continue;
    const kind = ENV_BINDING_KINDS[def.type] || def.type;
    const entry = { key, kind, type: def.type };
    if (
      def.type === "durable-object" ||
      def.type === "worker" ||
      def.type === "workflow"
    ) {
      entry.worker = def.worker ?? null;
      entry.exportName = def.exportName ?? null;
      entry.isLocal = isLocalWorkerTarget(def, name);
    }
    if (def.type === "workflow") entry.name = def.name ?? null;
    if (def.type === "federated-credential") {
      entry.provider = typeof def.provider === "string" ? def.provider : null;
    }
    if (def.type === "text" || def.type === "json") entry.value = def.value;
    env.push(entry);
  }

  const exports = [];
  for (const [key, def] of Object.entries(worker.exports || {})) {
    if (!def || typeof def !== "object" || typeof def.type !== "string") continue;
    if (def.type === "durable-object") {
      if (HISTORICAL_DURABLE_OBJECT_STATES.has(def.state)) continue;
      const exportEntry = {
        key,
        kind: "durableObject",
        type: def.type,
        state: def.state ?? null,
      };
      if (def.container !== undefined) {
        exportEntry.container = def.container;
      }
      exports.push(exportEntry);
    } else if (def.type === "worker") {
      exports.push({ key, kind: "worker", type: def.type });
    } else if (def.type === "workflow") {
      exports.push({
        key,
        kind: "workflow",
        type: def.type,
        name: def.name ?? null,
      });
    }
  }

  const triggers = [];
  if (Array.isArray(worker.triggers)) {
    for (const trigger of worker.triggers) {
      if (
        !trigger ||
        typeof trigger !== "object" ||
        typeof trigger.type !== "string"
      ) {
        continue;
      }
      triggers.push({ ...trigger });
    }
  }

  return { name, env, exports, triggers };
}

/**
 * Load and evaluate a `cloudflare.config.{ts,mts,js,mjs,cjs}` file.
 *
 * Resolves `@cloudflare/config` from `options.projectRoot` (defaulting to
 * `path.dirname(configPath)`) first so local `file:` symlink installs pick up
 * the consumer project's `@cloudflare/config`, then falls back to Moonflare's
 * own dependency.
 *
 * @param {string} configPath
 * @param {import("@cloudflare/config").ConfigContext} [ctx]
 * @param {{ projectRoot?: string }} [options]
 * @returns {Promise<{
 *   configPath: string | null,
 *   config: any,
 *   worker: { name: string | null, env: Array<object>, exports: Array<object>, triggers: Array<object> } | null,
 *   dependencies: Set<string>,
 * }>}
 */
export async function loadCloudflareWorkerConfig(
  configPath,
  ctx = {},
  options = {},
) {
  if (!configPath || !fs.existsSync(configPath)) {
    return {
      configPath: configPath || null,
      config: null,
      worker: null,
      dependencies: new Set(),
    };
  }

  const projectRoot = options.projectRoot || path.dirname(path.resolve(configPath));
  const { ConfigValidationError, loadAndParseConfig, loadConfig } =
    await importCloudflareConfig(projectRoot);

  const resolvedCtx = { isPreview: false, ...ctx };
  let config;
  let dependencies;
  try {
    ({ config, dependencies } = await loadAndParseConfig(configPath, resolvedCtx));
  } catch (err) {
    if (
      !(err instanceof ConfigValidationError) &&
      err?.name !== "ConfigValidationError"
    ) {
      throw err;
    }
    const loaded = await loadConfig(configPath);
    dependencies = loaded.dependencies;
    config =
      typeof loaded.config === "function"
        ? await loaded.config(resolvedCtx)
        : await loaded.config;
  }

  return {
    configPath,
    config,
    worker: normalizeWorkerConfig(config),
    dependencies:
      dependencies instanceof Set ? dependencies : new Set(dependencies || []),
  };
}
