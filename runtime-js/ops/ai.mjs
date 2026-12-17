import { getBinding, ok } from "./common.mjs";

export async function dispatchAiOp(op, meta, _body, context) {
  if (op !== "ai.run") return undefined;
  const ai = getBinding(context, meta.binding, op);
  if (!ai || typeof ai.run !== "function") {
    throw new Error("[moonflare] AI binding does not implement run()");
  }
  const result = await ai.run(String(meta.model), meta.input);
  return ok({ result: result === undefined ? null : result });
}
