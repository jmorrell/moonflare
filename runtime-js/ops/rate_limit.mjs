import { getBinding, ok } from "./common.mjs";

export async function dispatchRateLimitOp(op, meta, _body, context) {
  if (op !== "rate_limit.limit") return undefined;
  const rl = getBinding(context, meta.binding, op);
  if (!rl || typeof rl.limit !== "function") {
    throw new Error("[moonflare] Rate limiter binding does not implement limit()");
  }
  const res = await rl.limit({ key: String(meta.key) });
  const success =
    res && typeof res === "object" ? Boolean(res.success) : Boolean(res);
  return ok({ success });
}
