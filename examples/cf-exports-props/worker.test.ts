import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

describe("Loopback ctx.exports + WorkerEntrypoint fetch + ctx.props (cloudflare:test)", () => {
  it("reads bindings.json env values via Env::var_json", async () => {
    const res = await SELF.fetch("http://example.com/flags");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ beta: true });
  });

  it("invokes an exported SQLite Durable Object via AppExports without env self-bindings", async () => {
    const inc1 = await SELF.fetch(
      "http://example.com/counter/inc?name=alpha&delta=5",
    );
    expect(inc1.status).toBe(200);
    expect(await inc1.json()).toEqual({ name: "alpha", value: 5 });

    const inc2 = await SELF.fetch(
      "http://example.com/counter/inc?name=alpha&delta=3",
    );
    expect(inc2.status).toBe(200);
    expect(await inc2.json()).toEqual({ name: "alpha", value: 8 });

    const other = await SELF.fetch(
      "http://example.com/counter/inc?name=beta&delta=2",
    );
    expect(other.status).toBe(200);
    expect(await other.json()).toEqual({ name: "beta", value: 2 });

    const get = await SELF.fetch("http://example.com/counter/get?name=alpha");
    expect(get.status).toBe(200);
    expect(await get.json()).toEqual({ name: "alpha", value: 8 });
  });

  it("invokes WorkerEntrypoint fetch() with ctx.props via AppExports", async () => {
    const withProps = await SELF.fetch(
      "http://example.com/greeter/fetch?prefix=Howdy",
    );
    expect(withProps.status).toBe(200);
    expect(await withProps.json()).toEqual({
      message: "Howdy from Greeter fetch",
      props: { prefix: "Howdy" },
    });

    const noProps = await SELF.fetch(
      "http://example.com/greeter/fetch-no-props",
    );
    expect(noProps.status).toBe(200);
    expect(await noProps.json()).toEqual({
      message: "Hello from Greeter fetch",
      props: {},
    });
  });

  it("invokes WorkerEntrypoint RPC with ctx.props via AppExports", async () => {
    const withProps = await SELF.fetch(
      "http://example.com/greeter/greet?name=Moon&prefix=Hi",
    );
    expect(withProps.status).toBe(200);
    expect(await withProps.json()).toEqual({ greeting: "Hi, Moon!" });

    const noProps = await SELF.fetch(
      "http://example.com/greeter/greet-no-props?name=Moon",
    );
    expect(noProps.status).toBe(200);
    expect(await noProps.json()).toEqual({ greeting: "Hello, Moon!" });
  });
});
