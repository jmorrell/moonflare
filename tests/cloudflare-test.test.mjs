import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const VITEST_BIN = path.join(ROOT, "node_modules", ".bin", "vitest");

function runCloudflareVitest(exampleRelDir, target) {
  const configPath = path.join(ROOT, exampleRelDir, "vitest.config.mjs");
  const home = process.env.HOME || "";
  const pathParts = [
    path.join(home, ".moon", "bin"),
    "/opt/homebrew/bin",
    process.env.PATH || "",
  ];
  const res = spawnSync(
    VITEST_BIN,
    ["run", "--config", configPath, "--configLoader", "native"],
    {
      cwd: ROOT,
      env: {
        ...process.env,
        PATH: pathParts.filter(Boolean).join(":"),
        MOONFLARE_TARGET: target,
      },
      encoding: "utf8",
      timeout: 120_000,
    },
  );
  return res;
}

describe("@cloudflare/vitest-plugin (cloudflare:test) Worker & Durable Object E2E", () => {
  const suites = [
    {
      name: "examples/cf-do-sqlite (SELF.fetch + direct SQLite DO RPC + runInDurableObject + evictDurableObject + exports)",
      dir: "examples/cf-do-sqlite",
    },
    {
      name: "examples/cf-do-rpc (SELF.fetch + DO RPC + storage inspection + evictDurableObject + runDurableObjectAlarm)",
      dir: "examples/cf-do-rpc",
    },
    {
      name: "examples/cf-service-rpc (WorkerEntrypoint RPC via env.MATH + SELF.fetch + .mbt?wasm)",
      dir: "examples/cf-service-rpc",
    },
    {
      name: "examples/cf-sys-demo (auto-generated @cf_sys Tracing + KVNamespace + ImagesBinding)",
      dir: "examples/cf-sys-demo",
    },
    {
      name: "examples/cf-exports-props (loopback ctx.exports DO + WorkerEntrypoint fetch/RPC + ctx.props + bindings.json)",
      dir: "examples/cf-exports-props",
    },
    {
      name: "examples/cf-workflows (WorkflowEntrypoint + WorkflowStep + introspectWorkflowInstance E2E)",
      dir: "examples/cf-workflows",
    },
  ];

  for (const suite of suites) {
    for (const target of ["js", "wasm-gc"]) {
      it(
        `runs ${suite.name} on ${target}`,
        () => {
          const res = runCloudflareVitest(suite.dir, target);
          expect(
            res.status,
            `cloudflare:test failed for ${suite.dir} (${target}):\nSTDOUT:\n${res.stdout}\nSTDERR:\n${res.stderr}`,
          ).toBe(0);
        },
        120_000,
      );
    }
  }
});
