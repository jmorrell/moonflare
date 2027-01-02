import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "{{WORKER_NAME}}",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    env: {
      GREETING: bindings.text("Hello from Moonflare!"),
    },
  },
});
