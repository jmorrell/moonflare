name = "jmorrell/moonflare"

version = "0.1.0"

readme = "README.md"

repository = "https://github.com/jmorrell/moonflare"

license = "MIT"

keywords = [
  "cloudflare-workers",
  "moonbit",
  "wasm",
  "wasm-gc",
  "serverless",
  "edge",
]

preferred_target = "js"

supported_targets = "js+wasm-gc"

description = "Write Cloudflare Workers in MoonBit and compile to JS or WasmGC from one codebase"

import {
  "jmorrell/cf_sys@0.1.0",
}
