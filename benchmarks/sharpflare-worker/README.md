# SharpFlare C# Benchmark Worker (8 Workloads)

This directory holds the 8-workload C# benchmark implementation (`Worker.cs`) built against [`sebastienros/SharpFlare`](https://github.com/sebastienros/SharpFlare) for both:

- **`net10.0-netwasm`** (`BenchCSharpWorker.csproj`, compiled with NetWasm + `wasm-opt -Oz`)
- **`net12.0-wasi`** (`BenchCSharpWasiWorker.csproj`, compiled with `.NET 12` NativeAOT `ilc` + `wasi-sdk`)

It implements the exact same 8 endpoints as the TypeScript, MoonBit, and Rust benchmark workers (`/plaintext`, `/json`, `/compute`, `PUT/GET /kv/:key`, `/markdown`, and `/echo` for 0 B / 1 KB / 64 KB) with byte-for-byte SHA-256 output parity.

## Reproducing Locally

```bash
git clone --depth 1 https://github.com/sebastienros/SharpFlare.git /tmp/SharpFlare
cp benchmarks/sharpflare-worker/Worker.cs /tmp/SharpFlare/benchmarks/csharp-worker/Worker.cs
(cd /tmp/SharpFlare && \
  dotnet build benchmarks/csharp-worker/BenchCSharpWorker.csproj -c Release && \
  dotnet publish benchmarks/csharp-wasi-worker/BenchCSharpWasiWorker.csproj -c Release)
SHARPFLARE_DIR=/tmp/SharpFlare node benchmarks/run-bench.mjs
```
