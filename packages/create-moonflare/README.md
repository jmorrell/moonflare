# create-moonflare

Zero-dependency scaffolder for [Moonflare](https://github.com/jmorrell/moonflare) Cloudflare Workers (MoonBit `--target js` + Vite + Cloudflare's `cf` CLI).

## Usage

```bash
npm create moonflare my-worker
cd my-worker
npm run dev
```

Or interactively:

```bash
npm create moonflare
```

## Templates

| Template | Description |
| :--- | :--- |
| `starter` (default) | Minimal typed Worker using `AppEnv`, `@http.Html <+`, and `@http.Response::json`. |
| `router` | API Worker using a hoisted `@router.Router[AppEnv]`, CORS, `#derive(FromJson)` + `req.json_as()`, and `@http.Html <+`. |
| `durable-object` | SQLite Durable Object Worker using `AppEnv` directly in `Counter::init(ctx, env)` (`FromEnv`), `SqlQuery <+`, `ctx.exports` (`AppExports`), and `DurableObject::configure(cfg)` with `cfg.retryable(...)`. |

## Options

```text
npm create moonflare [project-dir] [options]

Options:
  -t, --template <name>   Template: starter | router | durable-object (default: starter)
      --name <pkg>        Package / Worker name (default: derived from directory)
      --no-install        Skip running `npm install`
  -y, --yes               Accept defaults without prompting
  -f, --force             Allow scaffolding into a non-empty directory
  -h, --help              Show this help message
```
