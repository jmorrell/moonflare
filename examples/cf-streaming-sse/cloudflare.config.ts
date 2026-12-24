import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-streaming-sse",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
  },
});
