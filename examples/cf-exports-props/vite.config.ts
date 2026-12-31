import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "../../vite-plugin/js.mjs";

export default defineConfig({
  plugins: [moonflareJs(), cloudflare()],
});
