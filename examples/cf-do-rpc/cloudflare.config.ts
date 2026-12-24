import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-do-rpc",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      ENV_TAG: bindings.text("do-rpc-demo"),
      COUNTER: bindings.durableObject({
        worker: "moonflare-cf-do-rpc",
        exportName: "Counter",
      }),
    },
    exports: {
      Counter: exports.durableObject({ storage: "sqlite" }),
    },
  },
});
