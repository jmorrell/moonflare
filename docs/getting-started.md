# Getting Started

MoonFlare turns a MoonBit package into a Cloudflare Worker that can be compiled to **JS**, **WasmGC**, or **Wasm** from the same source. This guide takes you from an empty directory to a deployed Worker.

> All examples target MoonBit **v1.0-rc2** syntax. Remember: there is no `await` keyword — async functions are simply called from other async functions.

---

## Prerequisites

| Tool | Why you need it | Check |
| --- | --- | --- |
| **MoonBit** (`moon`, `moonc`) | Compiles the Worker for `js`, `wasm-gc`, and `wasm`. Use a toolchain that supports v1.0-rc2 syntax. | `moon version` |
| **Node.js 18+** (20+ recommended) | Runs the `moonflare` CLI, esbuild bundling, and Miniflare/workerd locally. | `node --version` |
| **Wrangler v4+** | Deploys to Cloudflare and provides local `workerd`. Installed as a project dependency; a global install is optional. | `npx wrangler --version` |
| **Cloudflare account** | Required only for `moonflare deploy`. Authenticate with `wrangler login` or `CLOUDFLARE_API_TOKEN` + `CLOUDFLARE_ACCOUNT_ID`. | `npx wrangler whoami` |

If `moon` is not already on your `PATH`:

```bash
export PATH="$HOME/.moon/bin:/opt/homebrew/bin:$PATH"
```

---

## Recommended: Library + Vite Plugin with `cf` CLI (Zero Custom CLI)

MoonFlare works directly with Cloudflare's **`cf` CLI** and **`@cloudflare/vite-plugin` v2** via the `moonflare/vite` plugin — no Wrangler and no custom build CLI required.

1. Write `worker.mbt`:

```moonbit
///|
pub async fn fetch(
  req : @http.Request,
  env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  match req.url.pathname {
    "/" => @http.Response::text("Hello from MoonFlare + cf + Vite!")
    _ => @http.Response::not_found()
  }
}
```

2. Point `cloudflare.config.ts` directly at `./worker.mbt`:

```ts
import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "my-worker",
    entrypoint: "./worker.mbt",
    compatibilityDate: "2026-03-01",
    env: {
      GREETING: bindings.text("hello-from-cf-config"),
    },
  },
});
```

3. Add `moonflare/vite` to `vite.config.ts`:

```ts
import { defineConfig } from "vite";
import { cloudflare } from "@cloudflare/vite-plugin";
import { moonflare } from "moonflare/vite";

export default defineConfig({
  plugins: [
    moonflare({ target: (process.env.MOONFLARE_TARGET as "js" | "wasm-gc" | "wasm") || "js" }),
    cloudflare(),
  ],
});
```

4. Develop, build, and deploy with standard `cf`:

```bash
cf dev                              # local workerd + Local Explorer + .mbt hot reload
cf build                            # builds .cloudflare/output/v1/ (native JS)
MOONFLARE_TARGET=wasm-gc cf build   # compiles exact same .mbt to WasmGC + wasm-opt -Oz
cf deploy                           # builds and deploys directly to Cloudflare Workers
```

See [examples/cf-vite-starter](../examples/cf-vite-starter) for a complete runnable project.

---

## Alternative: Standalone `moonflare` CLI

## 1. Scaffold a project

```bash
moonflare new hello --template minimal
cd hello
```

Pick a template with `--template` (or `-t`):

- `minimal` — single-file Worker with one `on_fetch` handler and no bindings. Best for a first deploy.
- `api` — `@router.Router` with JSON routes, middleware, and error handling, plus example KV/D1 binding declarations.
- `full` — Router plus KV, D1, R2, Durable Objects, Queues, Cron, and outbound `fetch`, wired into `wrangler.toml`.

See the [CLI reference](cli.md) for all flags.

A typical project contains:

```text
hello/
├── moon.mod          # module manifest
├── moon.pkg          # package imports and foreign-library link options
├── wrangler.toml     # Worker name, entrypoint, compatibility date, bindings
├── src/
│   └── main.mbt      # handlers + mf_init / mf_dispatch / mf_resolve exports
└── package.json
```

The generated entry shim exports the three functions the host shim looks for:

```moonbit
///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}
```

`mf_init` installs the target-specific transport and registers your handlers.

---

## 2. Build all three targets

Each target produces the same Worker with a different backend:

```bash
moonflare build --target js
moonflare build --target wasm-gc
moonflare build --target wasm
```

Artifacts are written to `dist/` (override with `--out-dir`). For each build the CLI reports JS glue size, Wasm size (when present), and total raw/gzipped upload size. Example:

```text
Target: wasm-gc
  Component   Raw       Gzip
  JS glue     11.8 KB   4.0 KB
  Wasm        42.1 KB   16.8 KB
  Total       53.9 KB   20.8 KB
```

You can also use the underlying MoonBit toolchain directly:

```bash
moon check --target js && moon check --target wasm-gc && moon check --target wasm
moon test --target js && moon test --target wasm-gc && moon test --target wasm
moon fmt
```

Wrap async unit tests in `@runtime.run_async_for_test` with `@runtime.set_mock_host(...)` so they pass on all three targets without requiring a JS host.

---

## 3. Run locally

```bash
moonflare dev
```

`moonflare dev` builds the selected target and starts a local `workerd` runtime through Miniflare, with `wrangler.toml` bindings (KV, D1, R2, Durable Objects, Queues) emulated locally.

```bash
moonflare dev --target wasm-gc --port 8787
curl "http://localhost:8787/?name=MoonBit"
# Hello, MoonBit!
```

Useful flags:

- `--target <js|wasm-gc|wasm>` — backend to run locally (default `js`).
- `--port <number>` — listen port (default `8787`).
- `--persist-to <dir>` — persist local binding state between restarts.

The dev server rebuilds when your MoonBit sources change. See [CLI reference](cli.md#moonflare-dev) for every flag.

---

## 4. Deploy

Authenticate once:

```bash
npx wrangler login
```

Then deploy:

```bash
moonflare deploy
```

`moonflare deploy` builds the Worker with the selected target, generates the bundled entrypoint, and runs `wrangler deploy` using `wrangler.toml`.

```bash
moonflare deploy --target wasm-gc
moonflare deploy --env staging
moonflare deploy --dry-run
```

Target selection tips:

- **`--target js`** — default; lowest bridge overhead and best throughput for I/O-bound workers.
- **`--target wasm-gc`** — compact self-contained WasmGC binary for CPU-bound work, with no `wasm:js-string` dependency.
- **`--target wasm`** — linear-memory Wasm binary; same async runtime and host bridge.

See [Dual-Target Compilation](dual-target.md) for the trade-offs.

---

## Next steps

- [Bindings Reference](bindings.md) — KV, D1, R2, Durable Objects, Queues, Cron, and outbound `fetch`.
- [Dual-Target Compilation](dual-target.md) — how the CPS async runtime works on JS, WasmGC, and Wasm.
- [CLI Reference](cli.md) — templates, flags, and bundle-size output.
- [Benchmark Methodology](benchmarks.md) — workloads and how to reproduce numbers.
