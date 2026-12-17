import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-exports-props",
    entrypoint: "./entry.mjs",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      FEATURE_FLAGS: bindings.json({ beta: true }),
    },
    exports: {
      Counter: exports.durableObject({ storage: "sqlite" }),
      Greeter: exports.worker(),
    },
  },
});
