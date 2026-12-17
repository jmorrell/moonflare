/**
 * Cloudflare binding dispatcher for MoonFlare's unified host bridge.
 *
 * Individual binding groups live under `./ops/*.mjs` so bundlers (esbuild) can
 * statically tree-shake unused bindings when using `createHostDispatcher`.
 * `executeHostOp` remains exported with all bindings enabled for convenience
 * and backwards compatibility.
 */

import { createHostDispatcher } from "./ops/common.mjs";
import { dispatchCoreOp, dispatchCoreSyncOp } from "./ops/core.mjs";
import { dispatchDoOp, dispatchDoSyncOp } from "./ops/do.mjs";
import { dispatchFetchOp } from "./ops/fetch.mjs";
import { dispatchServiceOp } from "./ops/service.mjs";
import { dispatchSocketsOp } from "./ops/sockets.mjs";
import { dispatchStreamOp } from "./ops/stream.mjs";
import { dispatchWebSocketOp } from "./ops/websocket.mjs";
import { dispatchWorkflowOp } from "./ops/workflow.mjs";

export {
  createHostDispatcher,
  dispatchCoreOp,
  dispatchCoreSyncOp,
  dispatchDoOp,
  dispatchDoSyncOp,
  dispatchFetchOp,
  dispatchServiceOp,
  dispatchSocketsOp,
  dispatchStreamOp,
  dispatchWebSocketOp,
  dispatchWorkflowOp,
};

export const executeHostOp = createHostDispatcher([
  dispatchCoreOp,
  dispatchFetchOp,
  dispatchStreamOp,
  dispatchWebSocketOp,
  dispatchDoOp,
  dispatchServiceOp,
  dispatchSocketsOp,
  dispatchWorkflowOp,
], [dispatchCoreSyncOp, dispatchDoSyncOp]);
