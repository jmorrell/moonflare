import worker, { MathService } from "./worker.mbt";
import { fib } from "./compute/compute.mbt?wasm";

export { MathService };

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.pathname === "/fib") {
      const raw = url.searchParams.get("n");
      const n = raw !== null ? Number.parseInt(raw, 10) : 10;
      if (!Number.isFinite(n) || n < 0 || n > 40) {
        return new Response("n must be an integer between 0 and 40", {
          status: 400,
        });
      }
      return Response.json({
        n,
        result: fib(n),
        source: "wasm-compute",
      });
    }
    return worker.fetch(request, env, ctx);
  },
};
