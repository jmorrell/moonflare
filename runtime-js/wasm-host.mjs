import { executeHostOp } from "./cf-dispatch.mjs";
import { createWasmEngineWith } from "./wasm-engine.mjs";

export { createWasmEngineWith };

export function createWasmEngine(wasmModule, options = {}) {
  return createWasmEngineWith(
    wasmModule,
    options.hostDispatch || executeHostOp,
    options,
  );
}
