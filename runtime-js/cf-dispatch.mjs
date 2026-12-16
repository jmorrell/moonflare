/**
 * Cloudflare binding dispatcher for MoonFlare's unified host bridge.
 *
 * Individual binding groups live under `./ops/*.mjs` so bundlers (esbuild) can
 * statically tree-shake unused bindings when using `createHostDispatcher`.
 * `executeHostOp` remains exported with all bindings enabled for convenience
 * and backwards compatibility.
 */

import { createHostDispatcher } from "./ops/common.mjs";
import { dispatchCoreOp } from "./ops/core.mjs";
import { dispatchD1Op } from "./ops/d1.mjs";
import { dispatchDoOp } from "./ops/do.mjs";
import { dispatchFetchOp } from "./ops/fetch.mjs";
import { dispatchKvOp } from "./ops/kv.mjs";
import { dispatchQueueOp } from "./ops/queue.mjs";
import { dispatchR2Op } from "./ops/r2.mjs";

export {
  createHostDispatcher,
  dispatchCoreOp,
  dispatchD1Op,
  dispatchDoOp,
  dispatchFetchOp,
  dispatchKvOp,
  dispatchQueueOp,
  dispatchR2Op,
};

export const executeHostOp = createHostDispatcher([
  dispatchCoreOp,
  dispatchFetchOp,
  dispatchKvOp,
  dispatchD1Op,
  dispatchR2Op,
  dispatchDoOp,
  dispatchQueueOp,
]);
