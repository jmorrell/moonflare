import {
  SELF,
  env,
  evictDurableObject,
  listDurableObjectIds,
  reset,
  runInDurableObject,
} from "cloudflare:test";
import { exports } from "cloudflare:workers";
import { afterEach, describe, expect, it } from "vitest";

describe("MoonBit SQLite Durable Object (cloudflare:test)", () => {
  afterEach(async () => {
    await reset();
  });

  it("handles end-to-end HTTP routes via SELF.fetch", async () => {
    const createRes = await SELF.fetch("http://example.com/boards/e2e/notes", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ title: "From SELF", body: "End-to-end workerd" }),
    });
    expect(createRes.status).toBe(201);
    const created = await createRes.json<{
      id: number;
      title: string;
      body: string;
      done: number;
    }>();
    expect(created.title).toBe("From SELF");
    expect(created.done).toBe(0);

    const listRes = await SELF.fetch("http://example.com/boards/e2e/notes");
    expect(listRes.status).toBe(200);
    const payload = await listRes.json<{
      board: string;
      notes: Array<{ id: number; title: string }>;
    }>();
    expect(payload.board).toBe("e2e");
    expect(payload.notes.map((n) => n.title)).toEqual(["From SELF"]);
  });

  it("invokes MoonBit DO RPC methods directly and inspects SQLite via runInDurableObject", async () => {
    const stub = env.NOTES.getByName("direct-do-room");

    const note = await stub.create_note("Direct RPC", "Stored in DO SQLite");
    expect(note).toMatchObject({
      title: "Direct RPC",
      body: "Stored in DO SQLite",
      done: 0,
    });

    // Directly inspect the Durable Object's underlying SQLite table.
    const rows = await runInDurableObject(stub, async (_instance, state) => {
      return state.storage.sql
        .exec("SELECT id, title, body, done FROM notes ORDER BY id ASC")
        .toArray();
    });
    expect(rows).toEqual([
      {
        id: note.id,
        title: "Direct RPC",
        body: "Stored in DO SQLite",
        done: 0,
      },
    ]);

    // Toggle via direct RPC and verify persistence across DO eviction.
    const toggled = await stub.toggle_note(note.id);
    expect(toggled?.done).toBe(1);

    await evictDurableObject(stub);

    const afterEvict = await stub.find_note(note.id);
    expect(afterEvict).toMatchObject({
      id: note.id,
      title: "Direct RPC",
      done: 1,
    });
  });

  it("supports loopback exports.Notes.getByName and listDurableObjectIds", async () => {
    const loopbackStub = exports.Notes.getByName("loopback-board");
    const created = await loopbackStub.create_note(
      "Loopback",
      "via cloudflare:workers exports",
    );
    expect(created.title).toBe("Loopback");

    const stats = await loopbackStub.stats();
    expect(stats).toMatchObject({ total: 1, completed: 0 });

    const ids = await listDurableObjectIds(env.NOTES);
    expect(ids.length).toBeGreaterThanOrEqual(1);
  });
});
