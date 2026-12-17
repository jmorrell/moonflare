/**
 * Official Vite plugin for MoonFlare (`moonflare/vite`).
 *
 * `moonflare()` is a backwards-compatible wrapper that routes to:
 *  - `moonflareJs(options)`  when the resolved target is `"js"`
 *  - `moonflareWasm(options)` when the resolved target is `"wasm-gc"` or `"wasm"`
 *
 * The dedicated plugins are also available as `moonflare/vite/js` and
 * `moonflare/vite/wasm`.
 */

import { moonflareJs } from "./js.mjs";
import { moonflareWasm } from "./wasm.mjs";
import { resolveTarget } from "./shared.mjs";
import { generateMoonflareTypes } from "./codegen.mjs";

export { moonflareJs, moonflareWasm, generateMoonflareTypes };

/**
 * @param {object} [options]
 * @param {"js"|"wasm-gc"|"wasm"} [options.target] Compilation target (defaults to `process.env.MOONFLARE_TARGET || "js"`).
 */
export function moonflare(options = {}) {
  const target = resolveTarget(options);
  if (target === "js") return moonflareJs(options);
  return moonflareWasm(options);
}

export default moonflare;
