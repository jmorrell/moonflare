import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";
import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { moonflare } from "../../vite-plugin/index.mjs";

const dir = path.dirname(fileURLToPath(import.meta.url));
const root = fs.existsSync(path.join(dir, "node_modules"))
  ? dir
  : path.resolve(dir, "../..");

export default defineConfig({
  root,
  cacheDir: path.join(root, "node_modules", ".vite-cf-sys-demo"),
  plugins: [
    moonflare(),
    cloudflareTest({
      config: path.join(dir, "cloudflare.config.ts"),
      miniflare: {
        compatibilityFlags: ["nodejs_compat"],
        cacheAPI: true,
      },
    }),
  ],
  test: {
    include: [path.relative(root, path.join(dir, "worker.test.ts"))],
  },
});
