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

  it("skips retries immediately when a step raises NonRetryableError", async () => {
    const instanceId = "order-workflow-non-retryable-1";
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
        orderId: "ord-bad",
        amount: -1,
        failMode: "non-retryable",
      }),
    });
    expect(createRes.status).toBe(200);

    await instance.waitForStatus("errored");

    const attemptsRes = await SELF.fetch(
      `http://example.com/orders/attempts?id=${instanceId}`,
    );
    expect(attemptsRes.status).toBe(200);
    expect(await attemptsRes.json()).toEqual({
      id: instanceId,
      attempts: 1,
    });

    const statusRes = await SELF.fetch(
      `http://example.com/orders/status?id=${instanceId}`,
    );
    expect(statusRes.status).toBe(200);
    const status = await statusRes.json<{
      status: string;
      error?: { name?: string; message?: string };
    }>();
    expect(status.status).toBe("errored");
    expect(status.error?.name).toBe("WorkflowFatalError");
    expect(status.error?.message).toContain("NonRetryableError");
  });

  it("lets WorkflowEntrypoint::run catch NonRetryableError from step.do_step with exact message and 1 attempt", async () => {
    const instanceId = "order-workflow-catch-non-retryable-1";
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
        orderId: "ord-catch",
        amount: -1,
        failMode: "catch-non-retryable",
      }),
    });
    expect(createRes.status).toBe(200);

    await instance.waitForStatus("complete");
    expect(await instance.getOutput()).toEqual({
      caught: true,
      reason: "invalid payment method",
    });

    const attemptsRes = await SELF.fetch(
      `http://example.com/orders/attempts?id=${instanceId}`,
    );
    expect(attemptsRes.status).toBe(200);
    expect(await attemptsRes.json()).toEqual({
      id: instanceId,
      attempts: 1,
    });
  });

  it("retries normal errors on the same step configuration when not NonRetryableError", async () => {
    const instanceId = "order-workflow-retry-once-1";
    await using instance = await introspectWorkflowInstance(
      env.ORDER_WORKFLOW,
      instanceId,
    );
    await instance.modify(async (m) => {
      await m.disableSleeps();
      await m.mockEvent({
        type: "order-approved",
        payload: { approvedBy: "retry-qa" },
      });
    });

    const createRes = await SELF.fetch("http://example.com/orders", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        id: instanceId,
        orderId: "ord-retry",
        amount: 55,
        failMode: "retry-once",
      }),
    });
    expect(createRes.status).toBe(200);

    await instance.waitForStatus("complete");
    const attemptsRes = await SELF.fetch(
      `http://example.com/orders/attempts?id=${instanceId}`,
    );
    expect(attemptsRes.status).toBe(200);
    expect(await attemptsRes.json()).toEqual({
      id: instanceId,
      attempts: 2,
    });
  });

  it("fails immediately when WorkflowEntrypoint::run raises NonRetryableError directly", async () => {
    const instanceId = "order-workflow-run-non-retryable-1";
    await using instance = await introspectWorkflowInstance(
      env.ORDER_WORKFLOW,
      instanceId,
    );

    const createRes = await SELF.fetch("http://example.com/orders", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        id: instanceId,
        orderId: "ord-top-bad",
        amount: 10,
        failMode: "run-non-retryable",
      }),
    });
    expect(createRes.status).toBe(200);

    await instance.waitForStatus("errored");
    const statusRes = await SELF.fetch(
      `http://example.com/orders/status?id=${instanceId}`,
    );
    expect(statusRes.status).toBe(200);
    const status = await statusRes.json<{
      status: string;
      error?: { name?: string; message?: string };
    }>();
    expect(status.status).toBe("errored");
    expect(status.error?.name).toBe("WorkflowFatalError");
    expect(status.error?.message).toContain("NonRetryableError");
  });
});
