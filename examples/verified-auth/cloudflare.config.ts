import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-verified-auth",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    env: {
      APP_NAME: bindings.text("verified-auth-demo"),
    },
  },
});
