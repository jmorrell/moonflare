import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "magpie-cookbook",
    entrypoint: "./router_api.mbt",
    compatibilityDate: "2026-03-01",
    env: {
      ENVIRONMENT: bindings.text("production"),
      PREVIEW_API_KEY: bindings.secret(),
      SESSIONS: bindings.kv(),
      R2_BUCKET: bindings.r2(),
      DB: bindings.d1(),
      USER_ARCHIVE: bindings.durableObject({
        worker: "magpie-cookbook",
        exportName: "UserArchive",
      }),
      ENRICH_QUEUE: bindings.queue({ name: "magpie-enrich" }),
      ENRICH_WORKFLOW: bindings.workflow({
        name: "enrich-article",
        worker: "magpie-cookbook",
        exportName: "EnrichArticleWorkflow",
      }),
      AI: bindings.ai(),
      VECTORS: bindings.vectorize({ name: "magpie-articles" }),
      HYPERDRIVE: bindings.hyperdrive({
        id: "00000000000000000000000000000000",
      }),
      IMAGES: bindings.images(),
      DIGEST_LIMITER: bindings.rateLimit({
        namespace: "1001",
        simple: { limit: 10, period: 60 },
      }),
      MAILER: bindings.sendEmail(),
      RESIZE_IMAGE: bindings.worker({
        worker: "magpie-cookbook",
        exportName: "ResizeImage",
      }),
      CACHED_SESSION: bindings.worker({
        worker: "magpie-cookbook",
        exportName: "CachedSession",
      }),
    },
    exports: {
      UserArchive: exports.durableObject({ storage: "sqlite" }),
      EnrichArticleWorkflow: exports.workflow({ name: "enrich-article" }),
      ResizeImage: exports.worker(),
      CachedSession: exports.worker(),
    },
  },
});
