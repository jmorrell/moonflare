import { configDefaults, defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    // Example-level `cloudflare:test` suites run under `@cloudflare/vitest-plugin`
    // via their own `examples/*/vitest.config.ts` (invoked by `tests/cloudflare-test.test.mjs`
    // and `npm run test:workers`).
    exclude: [...configDefaults.exclude, "examples/**"],
  },
});
