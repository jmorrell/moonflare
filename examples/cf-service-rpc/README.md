# MoonFlare Service Binding RPC (`WorkerEntrypoint`) + Standalone `.mbt?wasm` Compute

Demonstrates two advanced MoonFlare capabilities in one Cloudflare Worker:

1. **Named `WorkerEntrypoint` RPC (`MathService`)**:
   - Defined in `worker.mbt` via `pub impl @bindings.WorkerEntrypoint for MathService`.
   - Exposes `add(a : Int32, b : Int32) -> Int32` and `compute(input : CalcInput) -> CalcResult` using `#derive(ToJson, FromJson)` structs.
   - Wired via `cloudflare.config.ts` (`exports.worker()` + `bindings.worker({ worker: "moonflare-cf-service-rpc", exportName: "MathService" })`) with generated typed `AppEnv::math() -> MathServiceClient`.
   - Routes: `GET /add?a=12&b=30` and `POST /compute` (`{"op":"mul","a":6,"b":7}`), returning HTTP `400` JSON errors for invalid inputs, division by zero, and `INT32_MIN / -1` overflow.
2. **Standalone `.mbt?wasm` Compute Module (`compute/compute.mbt?wasm`)**:
   - Pure MoonBit package `compute/` exporting iterative `pub fn fib(n : Int) -> Int` and `pub fn checksum(s : String) -> Int` with `wasm-gc` `wasm:js/string-constants` link configuration.
   - Imported directly from `entry.mjs` via `import { fib, checksum } from "./compute/compute.mbt?wasm"` and served on `GET /fib?n=20` (`0 <= n <= 46`) and `GET /checksum?s=moonflare`.

## Build

```bash
cf build                                # native JS worker + WasmGC compute module
MOONFLARE_TARGET=wasm-gc cf build       # WasmGC worker + WasmGC compute module
```
