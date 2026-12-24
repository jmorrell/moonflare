import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-do-sqlite",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      NOTES: bindings.durableObject({
        worker: "moonflare-cf-do-sqlite",
        exportName: "Notes",
      }),
    },
    exports: {
      Notes: exports.durableObject({ storage: "sqlite" }),
    },
  },
});
