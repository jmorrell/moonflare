import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-workflows",
    entrypoint: "./entry.mjs",
    compatibilityDate: "2026-03-01",
    env: {
      ORDER_WORKFLOW: bindings.workflow({
        name: "order-workflow",
        worker: "moonflare-cf-workflows",
        exportName: "OrderWorkflow",
      }),
    },
    exports: {
      OrderWorkflow: exports.workflow({ name: "order-workflow" }),
    },
  },
});
