# `jmorrell/cf_sys`

Standalone, auto-generated Cloudflare Workers binding types for MoonBit.

- Compiles to both `js` (direct V8 interop) and `wasm-gc` (`externref` + `wasm:js-string`).
- Depends only on `moonbitlang/core/json` — zero dependency on `jmorrell/moonflare`.
- Implement `@cf_sys.EnvLike` for your own environment type to use `Type::from_env(env, "BINDING")`.
