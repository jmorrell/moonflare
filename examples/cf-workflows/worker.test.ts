import {
  SELF,
  env,
  introspectWorkflowInstance,
} from "cloudflare:test";
import { describe, expect, it } from "vitest";

describe("Cloudflare Workflows (WorkflowEntrypoint + WorkflowStep)", () => {
  it("runs a full OrderWorkflow instance across step.do, sleep, waitForEvent, and retries", async () => {
    const instanceId = "order-workflow-test-1";
    await using instance = await introspectWorkflowInstance(
      env.ORDER_WORKFLOW,
      instanceId,
    );
    await instance.modify(async (m) => {
      await m.disableSleeps();
      await m.mockEvent({
        type: "order-approved",
        payload: { approvedBy: "qa" },
      });
    });

    const createRes = await SELF.fetch("http://example.com/orders", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        id: instanceId,
        orderId: "ord-42",
        amount: 125,
      }),
    });
    expect(createRes.status).toBe(200);
    expect(await createRes.json()).toEqual({ id: instanceId });

    const validated = await instance.waitForStepResult({
      name: "validate-order",
    });
    expect(validated).toEqual({
      orderId: "ord-42",
      amount: 125,
      attempt: 1,
    });

    await instance.waitForStatus("complete");
    const output = await instance.getOutput();
    expect(output).toEqual({
      orderId: "ord-42",
      approvedBy: "qa",
      status: "completed",
      attempt: 1,
    });

    const statusRes = await SELF.fetch(
      `http://example.com/orders/status?id=${instanceId}`,
    );
    expect(statusRes.status).toBe(200);
    const status = await statusRes.json<{
      status: string;
      output?: unknown;
    }>();
    expect(status.status).toBe("complete");
    expect(status.output).toEqual(output);
  });

  it("sends order-approved via POST /orders/approve for an introduced id", async () => {
    const instanceId = "order-workflow-test-2";
    await using instance = await introspectWorkflowInstance(
      env.ORDER_WORKFLOW,
      instanceId,
    );
    await instance.modify(async (m) => {
      await m.disableSleeps();
    });

    const createRes = await SELF.fetch("http://example.com/orders", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        id: instanceId,
        orderId: "ord-99",
        amount: 7,
      }),
    });
    expect(createRes.status).toBe(200);
    await instance.waitForStepResult({ name: "validate-order" });

    // The workflow reaches waitForEvent right after the sleep; retry the
    // approval request briefly in case the event is sent before it begins.
    let approved = false;
    for (let attempt = 0; attempt < 20 && !approved; attempt++) {
      const approveRes = await SELF.fetch(
        `http://example.com/orders/approve?id=${instanceId}`,
        {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ approvedBy: "ops" }),
        },
      );
      if (approveRes.status === 200) {
        approved = true;
        expect(await approveRes.json()).toEqual({ ok: true, id: instanceId });
      } else {
        await new Promise((resolve) => setTimeout(resolve, 50));
      }
    }
    expect(approved).toBe(true);

    await instance.waitForStatus("complete");
    const output = await instance.getOutput();
    expect(output).toEqual({
      orderId: "ord-99",
      approvedBy: "ops",
      status: "completed",
      attempt: 1,
    });

    const statusRes = await SELF.fetch(
      `http://example.com/orders/status?id=${instanceId}`,
    );
    expect(statusRes.status).toBe(200);
    const status = await statusRes.json<{ status: string; output?: unknown }>();
    expect(status.status).toBe("complete");
    expect(status.output).toEqual(output);
  });
});
