import worker, { MathService } from "./worker.mbt";
import { fib, checksum } from "./compute/compute.mbt?wasm";

export { MathService };

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.pathname === "/fib") {
      const raw = url.searchParams.get("n");
      if (raw !== null && !/^-?\d+$/.test(raw)) {
        return Response.json(
          { error: "n must be an integer between 0 and 46" },
          { status: 400 },
        );
      }
      const n = raw !== null ? Number(raw) : 10;
      if (!Number.isSafeInteger(n) || n < 0 || n > 46) {
        return Response.json(
          { error: "n must be an integer between 0 and 46" },
          { status: 400 },
        );
      }
      return Response.json({
        n,
        result: fib(n),
        source: "wasm-compute",
      });
    }
    if (url.pathname === "/checksum") {
      const s = url.searchParams.get("s") ?? "";
      return Response.json({
        s,
        checksum: checksum(s),
        source: "wasm-compute",
      });
    }
    return worker.fetch(request, env, ctx);
  },
};
