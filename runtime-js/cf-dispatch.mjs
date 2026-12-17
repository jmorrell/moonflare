/**
 * Cloudflare binding dispatcher for MoonFlare's unified host bridge.
 *
 * Individual binding groups live under `./ops/*.mjs` so bundlers (esbuild) can
 * statically tree-shake unused bindings when using `createHostDispatcher`.
 * `executeHostOp` remains exported with all bindings enabled for convenience
 * and backwards compatibility.
 */

import { createHostDispatcher } from "./ops/common.mjs";
import { dispatchAiOp } from "./ops/ai.mjs";
import { dispatchAnalyticsOp } from "./ops/analytics.mjs";
import { dispatchCacheOp } from "./ops/cache.mjs";
import { dispatchCoreOp, dispatchCoreSyncOp } from "./ops/core.mjs";
import { dispatchD1Op } from "./ops/d1.mjs";
import { dispatchDoOp, dispatchDoSyncOp } from "./ops/do.mjs";
import { dispatchFetchOp } from "./ops/fetch.mjs";
import { dispatchHyperdriveOp } from "./ops/hyperdrive.mjs";
import { dispatchKvOp } from "./ops/kv.mjs";
import { dispatchQueueOp } from "./ops/queue.mjs";
import { dispatchR2Op } from "./ops/r2.mjs";
import { dispatchRateLimitOp } from "./ops/rate_limit.mjs";
import { dispatchServiceOp } from "./ops/service.mjs";
import { dispatchSocketsOp } from "./ops/sockets.mjs";
import { dispatchStreamOp } from "./ops/stream.mjs";
import { dispatchVectorizeOp } from "./ops/vectorize.mjs";
import { dispatchWebSocketOp } from "./ops/websocket.mjs";
import { dispatchWorkflowOp } from "./ops/workflow.mjs";

export {
  createHostDispatcher,
  dispatchAiOp,
  dispatchAnalyticsOp,
  dispatchCacheOp,
  dispatchCoreOp,
  dispatchCoreSyncOp,
  dispatchD1Op,
  dispatchDoOp,
  dispatchDoSyncOp,
  dispatchFetchOp,
  dispatchHyperdriveOp,
  dispatchKvOp,
  dispatchQueueOp,
  dispatchR2Op,
  dispatchRateLimitOp,
  dispatchServiceOp,
  dispatchSocketsOp,
  dispatchStreamOp,
  dispatchVectorizeOp,
  dispatchWebSocketOp,
  dispatchWorkflowOp,
};

export const executeHostOp = createHostDispatcher([
  dispatchCoreOp,
  dispatchFetchOp,
  dispatchStreamOp,
  dispatchWebSocketOp,
  dispatchKvOp,
  dispatchD1Op,
  dispatchR2Op,
  dispatchDoOp,
  dispatchQueueOp,
  dispatchServiceOp,
  dispatchCacheOp,
  dispatchAiOp,
  dispatchVectorizeOp,
  dispatchHyperdriveOp,
  dispatchSocketsOp,
  dispatchAnalyticsOp,
  dispatchRateLimitOp,
  dispatchWorkflowOp,
], [dispatchCoreSyncOp, dispatchDoSyncOp]);
