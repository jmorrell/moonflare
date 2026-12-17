import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "../../vite-plugin/js.mjs";
import { moonflareWasm } from "../../vite-plugin/wasm.mjs";

const target = process.env.MOONFLARE_TARGET || "js";
// On JS, `moonflareJs` compiles `./worker.mbt` and passes `./compute/compute.mbt?wasm`
// through to `moonflareWasm({ target: "wasm-gc" })`. On Wasm/WasmGC, `computeTarget: "wasm-gc"`
// keeps the standalone compute module on `wasm-gc` (`wasm:js-string`) so exported functions
// accepting `String` (like `checksum`) receive JS strings directly on all 3 worker targets.
const plugins =
  target === "wasm-gc" || target === "wasm"
    ? [
        moonflareWasm({
          target,
          computeTarget: "wasm-gc",
          generateTypes: true,
        }),
        cloudflare(),
      ]
    : [
        moonflareJs({ generateTypes: true }),
        moonflareWasm({ target: "wasm-gc" }),
        cloudflare(),
      ];

export default defineConfig({
  plugins,
});
