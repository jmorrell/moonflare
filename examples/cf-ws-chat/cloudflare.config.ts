import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "moonflare-cf-ws-chat",
    entrypoint: "./src/worker.mbt",
    compatibilityDate: "2026-03-01",
    compatibilityFlags: ["wasm_esm_integration_builtins"],
    env: {
      ROOMS: bindings.durableObject({
        worker: "moonflare-cf-ws-chat",
        exportName: "ChatRoom",
      }),
    },
    exports: {
      ChatRoom: exports.durableObject({ storage: "sqlite" }),
    },
  },
});
