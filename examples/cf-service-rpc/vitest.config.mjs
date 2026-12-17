import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";
import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { moonflareJs } from "../../vite-plugin/js.mjs";
import { moonflareWasm } from "../../vite-plugin/wasm.mjs";

const dir = path.dirname(fileURLToPath(import.meta.url));
const root = fs.existsSync(path.join(dir, "node_modules"))
  ? dir
  : path.resolve(dir, "../..");
const target = process.env.MOONFLARE_TARGET || "js";
const moonflarePlugins =
  target === "wasm-gc"
    ? [moonflareWasm({ generateTypes: true })]
    : [moonflareJs({ generateTypes: true }), moonflareWasm()];

export default defineConfig({
  root,
  cacheDir: path.join(root, "node_modules", ".vite-cf-service-rpc"),
  plugins: [
    ...moonflarePlugins,
    cloudflareTest({
      config: path.join(dir, "cloudflare.config.ts"),
      miniflare: {
        compatibilityFlags: ["nodejs_compat"],
      },
    }),
  ],
  test: {
    include: [path.relative(root, path.join(dir, "worker.test.ts"))],
  },
});
