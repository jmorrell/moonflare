# MoonFlare + `cf` + Vite Starter (Zero-CLI)

This starter demonstrates using **MoonFlare strictly as a library + Vite plugin** with Cloudflare's `cf` CLI and `@cloudflare/vite-plugin` v2 — no Wrangler and no custom MoonFlare CLI required.

## Files

- `src/worker.mbt` — Pure MoonBit Worker using `@router.Router[AppEnv]` and generated `env.greeting()`
- `src/moon.pkg` — MoonBit package imports
- `src/moonflare.generated.mbt` — Auto-generated typed `AppEnv` wrapper from `cloudflare.config.ts`
- `cloudflare.config.ts` — Standard `cf` config pointing `entrypoint` directly at `./src/worker.mbt`
- `vite.config.ts` — Enables `moonflareJs()` (or `moonflareWasm()`) + `cloudflare()`

## Commands

```bash
# Local development with workerd + Local Explorer (/cdn-cgi/local/explorer)
cf dev

# Production build to .cloudflare/output/v1/ (defaults to native JS)
cf build

# Compile the exact same worker to WasmGC
MOONFLARE_TARGET=wasm-gc cf build

# Validate or deploy directly with cf
cf deploy --dry-run
cf deploy
```

> In an external project (outside this monorepo), import `moonflareJs` from `"moonflare/vite/js"` (or `moonflareWasm` from `"moonflare/vite/wasm"`) in `vite.config.ts` and depend on `"jmorrell/moonflare@0.1.0"` in `moon.mod`.
