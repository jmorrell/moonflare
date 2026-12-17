import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "../../vite-plugin/js.mjs";
import { moonflareWasm } from "../../vite-plugin/wasm.mjs";

const target = process.env.MOONFLARE_TARGET || "js";
// On JS, `moonflareJs` compiles `./worker.mbt` and passes `./compute/compute.mbt?wasm`
// through to `moonflareWasm()`. On WasmGC, `moonflareWasm()` handles both the worker
// and the standalone WasmGC (`wasm:js-string`) compute module.
const plugins =
  target === "wasm-gc"
    ? [
        moonflareWasm({ generateTypes: true }),
        cloudflare(),
      ]
    : [
        moonflareJs({ generateTypes: true }),
        moonflareWasm(),
        cloudflare(),
      ];

export default defineConfig({
  plugins,
});
