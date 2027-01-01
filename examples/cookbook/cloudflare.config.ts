import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cookbook",
    entrypoint: "./router_api.mbt",
    compatibilityDate: "2026-03-01",
    env: {
      ENVIRONMENT: bindings.text("production"),
      PREVIEW_API_KEY: bindings.secret(),
      SESSIONS: bindings.kv(),
      STORAGE: bindings.r2(),
      DB: bindings.d1(),
      INDEX_QUEUE: bindings.queue({ name: "cookbook-index" }),
      ENRICH_WORKFLOW: bindings.workflow({
        name: "enrich-bookmark",
        worker: "moonflare-cookbook",
        exportName: "EnrichBookmarkWorkflow",
      }),
      AI: bindings.ai(),
      VECTORS: bindings.vectorize({ name: "cookbook-bookmarks" }),
      HYPERDRIVE: bindings.hyperdrive({
        id: "00000000000000000000000000000000",
      }),
      IMAGES: bindings.images(),
      DIGEST_LIMITER: bindings.rateLimit({
        namespace: "1001",
        simple: { limit: 10, period: 60 },
      }),
      MAILER: bindings.sendEmail(),
      IMAGE_RESIZER: bindings.worker({
        worker: "moonflare-cookbook",
        exportName: "ImageResizer",
      }),
      SESSION_CACHE: bindings.worker({
        worker: "moonflare-cookbook",
        exportName: "SessionCache",
      }),
    },
    exports: {
      UserVault: exports.durableObject({ storage: "sqlite" }),
      EnrichBookmarkWorkflow: exports.workflow({ name: "enrich-bookmark" }),
      ImageResizer: exports.worker(),
      SessionCache: exports.worker(),
    },
  },
});
