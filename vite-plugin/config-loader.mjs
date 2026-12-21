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
import {
  ConfigValidationError,
  loadAndParseConfig,
  loadConfig,
} from "@cloudflare/config";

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
  container: "container",
  "dispatch-namespace": "dispatchNamespace",
  "send-email": "sendEmail",
  "worker-loader": "workerLoader",
  "ai-search": "aiSearch",
  "ai-search-namespace": "aiSearchNamespace",
  "agent-memory": "agentMemory",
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
  otlp: "otlp",
  "federated-credential": "federatedCredential",
  logfwdr: "logfwdr",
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
 * metadata used by MoonFlare's codegen and export validation.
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
      exports.push({
        key,
        kind: "durableObject",
        type: def.type,
        state: def.state ?? null,
      });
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

  return { name, env, exports };
}

/**
 * Load and evaluate a `cloudflare.config.{ts,mts,js,mjs,cjs}` file.
 *
 * @param {string} configPath
 * @param {import("@cloudflare/config").ConfigContext} [ctx]
 * @returns {Promise<{
 *   configPath: string | null,
 *   config: any,
 *   worker: { name: string | null, env: Array<object>, exports: Array<object> } | null,
 *   dependencies: Set<string>,
 * }>}
 */
export async function loadCloudflareWorkerConfig(configPath, ctx = {}) {
  if (!configPath || !fs.existsSync(configPath)) {
    return {
      configPath: configPath || null,
      config: null,
      worker: null,
      dependencies: new Set(),
    };
  }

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
