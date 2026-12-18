# MoonFlare Service Binding RPC (`WorkerEntrypoint`)

Demonstrates typed Cloudflare Workers Service Binding RPC in MoonBit:

- `pub struct MathService` implementing `@bindings.WorkerEntrypoint`.
- Exposes `add(a : Int32, b : Int32) -> Int32` and `compute(input : CalcInput) -> CalcResult` using `#derive(ToJson, FromJson)` structs.
- Auto-generated `MathServiceClient` (`env.math()`) from `cloudflare.config.ts` (`MATH: bindings.worker(...)`).
- Routes: `GET /add?a=12&b=30` and `POST /compute` (`{"op":"mul","a":6,"b":7}`), returning HTTP `400` JSON errors for invalid inputs, division by zero, and `INT32_MIN / -1` overflow.

## Build & Run

```bash
cf build                                # native JS worker
MOONFLARE_TARGET=wasm-gc cf build       # WasmGC worker
```
