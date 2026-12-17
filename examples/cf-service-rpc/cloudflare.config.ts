import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-service-rpc",
    entrypoint: "./entry.mjs",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      MATH: bindings.worker({
        worker: "moonflare-cf-service-rpc",
        exportName: "MathService",
      }),
    },
    exports: {
      MathService: exports.worker(),
    },
  },
});
