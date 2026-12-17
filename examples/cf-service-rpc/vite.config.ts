import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflareJs } from "../../vite-plugin/js.mjs";
import { moonflareWasm } from "../../vite-plugin/wasm.mjs";

const target = process.env.MOONFLARE_TARGET || "js";
// On the native JS target, `moonflareJs` handles `./worker.mbt` and returns
// `null` for `./compute/compute.mbt?wasm` so `moonflareWasm` compiles the
// standalone WasmGC compute module alongside the JS worker.
const plugins =
  target === "wasm-gc" || target === "wasm"
    ? [moonflareWasm({ target, generateTypes: true }), cloudflare()]
    : [
        moonflareJs({ generateTypes: true }),
        moonflareWasm({ target: "wasm-gc" }),
        cloudflare(),
      ];

export default defineConfig({
  plugins,
});
