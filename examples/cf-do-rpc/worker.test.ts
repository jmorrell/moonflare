import {
  SELF,
  env,
  evictDurableObject,
  runDurableObjectAlarm,
  runInDurableObject,
} from "cloudflare:test";
import { describe, expect, it } from "vitest";

describe("MoonBit Durable Object RPC + Alarms + Eviction (cloudflare:test)", () => {
  it("runs HTTP end-to-end routes via SELF.fetch", async () => {
    const r1 = await SELF.fetch("http://example.com/rooms/alpha/inc?by=5", {
      method: "POST",
    });
    expect(r1.status).toBe(200);
    expect(await r1.json()).toEqual({ room: "alpha", count: 5 });

    const r2 = await SELF.fetch(
      "http://example.com/rooms/alpha/stats?label=alpha",
    );
    expect(r2.status).toBe(200);
    expect(await r2.json()).toMatchObject({
      label: "alpha",
      count: 5,
      env_tag: "do-rpc-demo",
    });
  });

  it("tests direct DO RPC, storage inspection, eviction, and alarm execution", async () => {
    const stub = env.COUNTER.getByName("alarm-room");

    expect(await stub.increment(10)).toBe(10);
    expect(await stub.increment(7)).toBe(17);

    const beforeEvict = await stub.get_stats("before");
    expect(beforeEvict).toMatchObject({
      label: "before",
      count: 17,
      in_memory_calls: 2,
      env_tag: "do-rpc-demo",
    });

    // Inspect DO KV storage directly and schedule an alarm.
    const storedCount = await runInDurableObject(
      stub,
      async (_instance, state) => {
        await state.storage.setAlarm(Date.now() + 60_000);
        return await state.storage.get<number>("count");
      },
    );
    expect(storedCount).toBe(17);

    // Evict the DO instance: in-memory state resets, persisted storage & alarm survive.
    await evictDurableObject(stub);
    const afterEvict = await stub.get_stats("after-evict");
    expect(afterEvict).toMatchObject({
      label: "after-evict",
      count: 17,
      in_memory_calls: 0,
    });

    // Trigger the scheduled MoonBit Counter::alarm() hook immediately!
    const ran = await runDurableObjectAlarm(stub);
    expect(ran).toBe(true);
    expect(await stub.get_count()).toBe(0);
  });
});
