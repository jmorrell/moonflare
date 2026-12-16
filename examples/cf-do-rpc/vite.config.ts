import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflare } from "../../vite-plugin/index.mjs";

export default defineConfig({
  plugins: [
    moonflare({
      target: (process.env.MOONFLARE_TARGET as "js" | "wasm-gc" | "wasm") || "js",
    }),
    cloudflare(),
  ],
});
