# AGENTS.md

- Read `node_modules/moonflare/skills/moonflare/SKILL.md` for MoonFlare idioms, traps, and verification commands.
- Check `src/moonflare.generated.mbt` for typed `AppEnv` / `AppExports` accessors and DO/Service RPC stubs (do not edit it by hand).
- Declare bindings and Worker exports in `cloudflare.config.ts`; add matching package imports in `src/moon.pkg`.
- Look up API signatures in `node_modules/moonflare/packages/*/pkg.generated.mbti` (and `node_modules/moonflare/packages/cf_sys/pkg.generated.mbti`) instead of guessing.
- Keep `moonflare()` build lints green (never interpolate inside SQL quotes, hoist `@router.Router`, wrap dynamic `href`/`src` with `Html::safe_url`, avoid `.unwrap()`/`panic()`).
- Verify changes before finishing:
  - `moon check --deny-warn --target js`
  - `moon test --target js --deny-warn`
  - `npm run build`
- Format only edited files with `moonfmt -w <file>` (never workspace-wide `moon fmt`).
