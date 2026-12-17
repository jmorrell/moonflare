import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-sys-demo",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      DEMO_KV: bindings.kv(),
    },
  },
});
