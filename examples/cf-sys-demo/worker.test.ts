import { SELF, createExecutionContext, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import worker from "./worker.mbt";

describe("Generated @cf_sys bindings in workerd (Tracing, KVNamespace, ImagesBinding)", () => {
  it("calls real cloudflare:workers built-in tracing API via generated @cf_sys", async () => {
    const res = await SELF.fetch("http://example.com/tracing");
    expect(res.status).toBe(200);
    const data = await res.json<{
      has_active_span: boolean;
      is_traced: boolean;
      trace_id_len: number;
      span_id_len: number;
    }>();
    expect(typeof data.has_active_span).toBe("boolean");
    expect(typeof data.is_traced).toBe("boolean");
    expect(data.trace_id_len).toBeGreaterThanOrEqual(0);
    expect(data.span_id_len).toBeGreaterThanOrEqual(0);
  });

  it("exercises generated KVNamespace (put_text, get_text, get_json, get_with_metadata_json, list, delete)", async () => {
    const res = await SELF.fetch("http://example.com/kv");
    expect(res.status).toBe(200);
    const data = await res.json<{
      text: string;
      json: { mode: string; n: number };
      with_meta: { value: { mode: string; n: number }; metadata: { version: number } };
      listed: { keys: Array<{ name: string }> };
      deleted: boolean;
    }>();
    expect(data.text).toBe("hello from cf_sys");
    expect(data.json).toEqual({ mode: "auto", n: 7 });
    expect(data.with_meta).toMatchObject({
      value: { mode: "auto", n: 7 },
      metadata: { version: 1 },
    });
    expect(data.listed.keys.map((k) => k.name)).toEqual(["greeting"]);
    expect(data.deleted).toBe(true);
  });

  it("exercises generated ImagesBinding fluent builder chain (info + input -> transform -> output -> content_type)", async () => {
    const recorded: Array<{ op: string; arg: unknown }> = [];
    const mockImages = {
      async info(stream: unknown) {
        recorded.push({ op: "info", arg: stream });
        return { format: "image/png", width: 800, height: 600 };
      },
      input(stream: unknown) {
        recorded.push({ op: "input", arg: stream });
        const transformer = {
          transform(t: unknown) {
            recorded.push({ op: "transform", arg: t });
            return transformer;
          },
          draw(img: unknown, opts?: unknown) {
            recorded.push({ op: "draw", arg: { img, opts } });
            return transformer;
          },
          async output(opts: { format: string; quality?: number }) {
            recorded.push({ op: "output", arg: opts });
            return {
              contentType() {
                return opts.format;
              },
              response() {
                return new Response("webp-bytes", {
                  headers: { "content-type": opts.format },
                });
              },
              image() {
                return new ReadableStream();
              },
            };
          },
        };
        return transformer;
      },
    };

    const testEnv = { ...env, IMAGES: mockImages };
    const ctx = createExecutionContext();
    const res = await worker.fetch(new Request("http://example.com/images"), testEnv, ctx);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      info: { format: "image/png", width: 800, height: 600 },
      content_type: "image/webp",
    });
    expect(recorded).toEqual([
      { op: "info", arg: "fake-png-stream" },
      { op: "input", arg: "fake-png-stream" },
      { op: "transform", arg: { width: 320, fit: "scale-down" } },
      { op: "output", arg: { format: "image/webp", quality: 80 } },
    ]);
  });
});
