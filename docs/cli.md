# CLI Reference

The `moonflare` CLI scaffolds Workers, builds them for any backend, runs them locally on `workerd`, and deploys them to Cloudflare.

```bash
moonflare --help
moonflare --version
moonflare <command> --help
```

Commands:

| Command | Purpose |
| --- | --- |
| [`moonflare new`](#moonflare-new) | Scaffold a new MoonFlare project from a template |
| [`moonflare build`](#moonflare-build) | Compile the Worker and report bundle sizes |
| [`moonflare dev`](#moonflare-dev) | Build and run locally with Miniflare/workerd |
| [`moonflare deploy`](#moonflare-deploy) | Build and deploy to Cloudflare with Wrangler |

---

## `moonflare new`

Create a new Worker project.

```bash
moonflare new <name> [options]
```

### Arguments

| Argument | Description |
| --- | --- |
| `<name>` | Project directory and Worker name. Use lowercase letters, digits, and hyphens. |

### Flags

| Flag | Default | Description |
| --- | --- | --- |
| `-t, --template <name>` | `minimal` | Template to scaffold: `minimal`, `api`, or `full` |
| `--dir <path>` | `./<name>` | Target directory for the generated project |
| `--force` | off | Scaffold into a non-empty directory (overwrites conflicting files) |

### Templates

| Template | What it includes | Good starting point for |
| --- | --- | --- |
| `minimal` | Single `src/main.mbt` with one `@http.on_fetch` handler, `moon.mod`, `moon.pkg`, `wrangler.toml`, and the `mf_init` / `mf_dispatch` / `mf_resolve` entry shim. No bindings. | Hello World, first deploy, learning the build flow |
| `api` | `@router.Router` with `GET`/`POST` JSON routes, middleware, `not_found` and `on_error` handlers, plus example KV and D1 binding declarations in `wrangler.toml`. | JSON APIs, REST endpoints, CRUD services |
| `full` | Router plus KV, D1, R2, Durable Objects (fetch + alarm), Queues (producer + consumer), Cron, and outbound `fetch`, wired with example `wrangler.toml` bindings. | Touring every binding or bootstrapping a full app |

Example:

```bash
moonflare new hello --template minimal
moonflare new items-api --template api --dir ./items
moonflare new showcase --template full
```

After scaffolding:

```bash
cd hello
moonflare dev
```

---

## `moonflare build`

Compile the project for a target and emit a Workers-ready bundle. The build prints a bundle-size summary (raw and gzipped JS glue, Wasm, and total).

```bash
moonflare build [options]
```

### Flags

| Flag | Default | Description |
| --- | --- | --- |
| `-t, --target <target>` | project default (`js`) | Backend: `js`, `wasm-gc`, or `wasm` |
| `-o, --out-dir <path>` | `dist` | Output directory for bundled artifacts |
| `--minify` / `--no-minify` | minify on | Minify the JS glue/bundle |
| `--sourcemap` | off | Emit source maps for the JS glue |
| `--json` | off | Print bundle-size output as JSON instead of a table |

Examples:

```bash
moonflare build --target js
moonflare build --target wasm-gc
moonflare build --target wasm
moonflare build --target wasm-gc --out-dir build/wasm-gc --sourcemap
```

Each target produces the same Worker behavior; see [Dual-Target Compilation](dual-target.md) for the differences and how to choose.

### Bundle-size output

After a successful build, the CLI reports the upload size for the selected target. Cloudflare Workers uploads are gzipped, so both raw and gzip figures are shown. Example format:

```text
Target: wasm-gc
  Component   Raw        Gzip
  JS glue     11.8 KB    4.0 KB
  Wasm        42.1 KB    16.8 KB
  Total       53.9 KB    20.8 KB
```

- **JS glue** — the Workers shim plus host adapters and any generated JS module code.
- **Wasm** — the compiled `.wasm` module (shown only for `wasm-gc` and `wasm` targets).
- **Total** — the full upload payload; the gzipped total is the number that matters for Worker size limits and upload/startup cost.

With `--json`, the same fields are emitted as structured data for CI or benchmark scripts.

---

## `moonflare dev`

Build the Worker and start a local `workerd` instance through Miniflare, loading bindings from `wrangler.toml`. The server rebuilds when MoonBit sources change.

```bash
moonflare dev [options]
```

### Flags

| Flag | Default | Description |
| --- | --- | --- |
| `-t, --target <target>` | project default (`js`) | Backend to run locally: `js`, `wasm-gc`, or `wasm` |
| `-p, --port <number>` | `8787` | Local HTTP port |
| `--host <host>` | `localhost` | Host interface to bind |
| `--persist-to <dir>` | `.wrangler/state` | Directory for local KV/D1/R2/DO/Queue state |
| `--compatibility-date <date>` | `wrangler.toml` value | Override the Workers compatibility date locally |

Examples:

```bash
moonflare dev
moonflare dev --target wasm-gc
moonflare dev --port 3000 --persist-to .wrangler/dev-state
```

Local bindings (KV namespaces, D1 databases, R2 buckets, Durable Objects, Queues) are emulated by Miniflare, so the same MoonBit code that runs on the edge runs locally with async calls resolving through the host bridge.

---

## `moonflare deploy`

Build the Worker (unless `--no-build`) and deploy it to Cloudflare using Wrangler and `wrangler.toml`.

```bash
moonflare deploy [options]
```

### Flags

| Flag | Default | Description |
| --- | --- | --- |
| `-t, --target <target>` | project default (`js`) | Backend to deploy: `js`, `wasm-gc`, or `wasm` |
| `-e, --env <name>` | none | Wrangler environment from `wrangler.toml` |
| `--dry-run` | off | Build and validate the bundle without uploading |
| `--no-build` | off | Deploy an existing build output |
| `-o, --out-dir <path>` | `dist` | Build output directory to deploy |
| `--message <text>` | none | Deployment message passed to Wrangler |

Examples:

```bash
moonflare deploy
moonflare deploy --target wasm-gc
moonflare deploy --env staging --dry-run
moonflare deploy --no-build --out-dir dist
```

Authentication uses Wrangler's standard mechanisms:

```bash
npx wrangler login
# or
export CLOUDFLARE_API_TOKEN=...
export CLOUDFLARE_ACCOUNT_ID=...
```

The Worker's bindings (`kv_namespaces`, `d1_databases`, `r2_buckets`, `durable_objects`, `queues`, `triggers.crons`, `vars`) are declared in `wrangler.toml` as usual.
