import { executeHostOp } from "./cf-dispatch.mjs";
import { createJsEngineWith } from "./js-engine.mjs";

export { createJsEngineWith };

export function createJsEngine(moonbitModule, options = {}) {
  return createJsEngineWith(moonbitModule, options.hostDispatch || executeHostOp);
}
