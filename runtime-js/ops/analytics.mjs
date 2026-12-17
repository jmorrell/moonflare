import { getBinding, ok } from "./common.mjs";

export async function dispatchAnalyticsOp(op, meta, _body, context) {
  if (op !== "analytics.write_data_point") return undefined;
  const ae = getBinding(context, meta.binding, op);
  if (!ae || typeof ae.writeDataPoint !== "function") {
    throw new Error("[moonflare] Analytics Engine binding does not implement writeDataPoint()");
  }
  ae.writeDataPoint({
    blobs: Array.isArray(meta.blobs) ? meta.blobs : [],
    doubles: Array.isArray(meta.doubles) ? meta.doubles : [],
    indexes: Array.isArray(meta.indexes) ? meta.indexes : [],
  });
  return ok({ ok: true });
}
