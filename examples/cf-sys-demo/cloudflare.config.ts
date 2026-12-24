import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-sys-demo",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      DEMO_KV: bindings.kv(),
      DEMO_R2: bindings.r2(),
      DEMO_DB: bindings.d1(),
    },
  },
});
