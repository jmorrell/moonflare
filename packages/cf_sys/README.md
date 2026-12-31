# `jmorrell/cf_sys`

Standalone, auto-generated Cloudflare Workers binding types for MoonBit (`--target js`).

- Compiles to `js` with direct V8 interop and native JS closures.
- Depends only on `moonbitlang/core/{json,string}` — zero dependency on `jmorrell/moonflare`.
- Implement `@cf_sys.EnvLike` for your own environment type to use `Type::from_env(env, "BINDING")`.
