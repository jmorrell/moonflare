import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

describe("MoonBit WorkerEntrypoint RPC (cloudflare:test)", () => {
  it("invokes MathService WorkerEntrypoint RPC methods directly via env.MATH", async () => {
    expect(await env.MATH.add(20, 22)).toBe(42);
    expect(await env.MATH.compute({ op: "mul", a: 6, b: 7 })).toEqual({
      op: "mul",
      value: 42,
      label: "6 mul 7 = 42",
    });
  });

  it("handles HTTP routes via SELF.fetch", async () => {
    const sumRes = await SELF.fetch("http://example.com/add?a=13&b=29");
    expect(sumRes.status).toBe(200);
    expect(await sumRes.json()).toEqual({ a: 13, b: 29, sum: 42 });

    const computeRes = await SELF.fetch("http://example.com/compute", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ op: "add", a: 19, b: 23 }),
    });
    expect(computeRes.status).toBe(200);
    expect(await computeRes.json()).toEqual({
      op: "add",
      value: 42,
      label: "19 add 23 = 42",
    });
  });
});
