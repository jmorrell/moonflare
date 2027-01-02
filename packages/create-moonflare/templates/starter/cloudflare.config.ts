import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "{{WORKER_NAME}}",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-04-07",
    env: {
      GREETING: bindings.text("Hello from Moonflare!"),
    },
  },
});
