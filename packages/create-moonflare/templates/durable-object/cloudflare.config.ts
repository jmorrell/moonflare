import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "{{WORKER_NAME}}",
    entrypoint: "./entry.mjs",
    compatibilityDate: "2026-03-01",
    env: {
      APP_NAME: bindings.text("{{WORKER_NAME}}"),
    },
    exports: {
      Counter: exports.durableObject({ storage: "sqlite" }),
    },
  },
});
