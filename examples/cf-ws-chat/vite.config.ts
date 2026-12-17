import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "../../vite-plugin/js.mjs";
import { moonflareWasm } from "../../vite-plugin/wasm.mjs";

const target = process.env.MOONFLARE_TARGET || "js";
const moonflarePlugin =
  target === "wasm-gc" || target === "wasm"
    ? moonflareWasm({ target, generateTypes: true })
    : moonflareJs({ generateTypes: true });

export default defineConfig({
  plugins: [moonflarePlugin, cloudflare()],
});
