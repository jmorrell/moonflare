# `jmorrell/moonflare`

Write Cloudflare Workers in MoonBit and compile to JS or WasmGC from one codebase.

Packages:

- `jmorrell/moonflare/cf` (`@cf`, auto-re-exports `jmorrell/cf_sys`)
- `jmorrell/moonflare/runtime`
- `jmorrell/moonflare/host_ffi`
- `jmorrell/moonflare/http`
- `jmorrell/moonflare/router`
- `jmorrell/moonflare/bindings`
- `jmorrell/moonflare/testing`

Workers import `"jmorrell/moonflare/cf"` (`@cf`) with a single `"jmorrell/moonflare@0.1.0"` dependency in `moon.mod`. `jmorrell/moonflare/cf` auto-re-exports `jmorrell/cf_sys`, while standalone third-party MoonBit libraries can still depend directly on `jmorrell/cf_sys` with zero MoonFlare dependency and identical types.
