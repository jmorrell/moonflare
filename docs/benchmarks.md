# Benchmark Methodology

MoonFlare benchmarks compare the same Worker logic across MoonBit targets and against TypeScript and Rust baselines. This document explains what is measured, how runs are kept fair, and how to reproduce results locally or on live Cloudflare Workers.

---

## Workloads

### SharpFlare-equivalent workloads

Four workloads mirror the SharpFlare baseline (`benchmarks/sharpflare-reference.json`):

| Workload | Request | What it measures |
| --- | --- | --- |
| `plaintext` | `GET /plaintext` → `Hello, World!` | Bare HTTP/bridge path and fixed response cost (`text/plain; charset=utf-8`) |
| `json` | `POST /json` with `{id, message, values}` | JSON parse/serialize, Unicode-aware string reversal of `message`, numeric sum of `values`; returns `{id, reversed, sum, count, runtime}` |
| `compute100k` | `GET /compute?n=100000` | Sieve of Eratosthenes over 100,000 (`9592` primes, sum `454396537`); isolates CPU-bound compute |
| `kv` | `PUT` / `GET /kv/:key` via `BENCH_KV` | Async binding round-trip through Workers KV and host call suspend/resume |

The compute workload clamps requested `n` to `[2, 500000]`, defaulting to `50000` when absent or malformed — matching the TypeScript/Rust workers and SharpFlare's `GET /compute`.

### Additional MoonFlare workloads

| Workload | Request | What it measures |
| --- | --- | --- |
| `markdown` | `POST /markdown` | CPU + string/allocation heavy pure-algorithm Markdown-to-HTML renderer (headings, lists, blockquotes, fenced code, inline formatting, HTML escaping) |
| `echo` (`0B`, `1KB`, `64KB`) | Request/response body round-trip at each size | Host-bridge microbenchmark: pure transport encode/decode and payload copy cost for empty, small, and medium-large bodies across JS vs Wasm/WasmGC |

`echo` separates application compute from bridge overhead: `0B` shows per-request dispatch cost, while `1KB` and `64KB` show how payload size affects string/byte transfer on each target's host transport.

---

## Measurement methodology

### Interleaved execution

Runtimes/workloads are executed **interleaved** (round-robin across runtimes and workloads) within a run instead of running all of one runtime and then the next. This cancels drift from CPU frequency scaling, thermal throttling, background load, and local `workerd` warm-up effects. Comparisons are only valid within the same run on the same machine.

### Warmup discard

Each runtime/workload combination performs unmeasured warmup requests first to initialize the module, JIT, and host shim. Warmup samples are discarded; reported latency/RPS figures come only from the measured steady-state window.

### Output checksum verification

Before timing begins, every runtime is verified against the expected canonical output (and SHA-256 checksum) for every workload. For `plaintext`, `kv`, `markdown`, and `echo`, responses are checked byte-for-byte; for `json` and `compute100k`, canonical payload fields are verified while each runtime's `runtime` tag is checked separately. A runtime whose output mismatches fails the benchmark immediately, so a faster wrong answer cannot win.

### Total gzipped upload size

Bundle size is reported as **total upload payload** = JS glue (host shim + adapters + generated JS) + Wasm module (when present), both raw and gzipped, with per-component breakdown. Gzipped total is emphasized because Cloudflare Workers uploads are compressed and startup/module-size cost tracks the compressed payload. For Wasm targets, the JS shim is part of the bundle and is never omitted from the total.

### Latency and throughput

For each workload the runner reports request counts, concurrency, requests per second (RPS), latency percentiles (mean, p50, p95, p99, min, max), and, where available, handler-only timing from the `server-timing` header. Concurrency and request counts follow the SharpFlare reference configuration (for example `plaintext`/`json` at concurrency 16, `compute100k` at concurrency 8 and fewer requests).

---

## Same-machine 7-runtime comparison (including SharpFlare)

All 7 runtimes — TypeScript (V8 JS), MoonBit (JS, WasmGC, Wasm), Rust (`workers-rs`), and C# (SharpFlare `net10.0-netwasm` and `net12.0-wasi`) — are built locally and benchmarked interleaved across isolated local Miniflare 5 / `workerd` instances (one `workerd` instance per runtime running the exact same engine version, accessed over its direct workerd socket with keep-alive HTTP) using **64 discarded warmup requests** per workload (ensuring V8 TurboFan reaches steady-state optimization on JS workloads) and **3 interleaved rounds**.

See [`benchmarks/sharpflare-worker/README.md`](../benchmarks/sharpflare-worker/README.md) for reproducing the SharpFlare builds locally, and [`benchmarks/RESULTS.md`](../benchmarks/RESULTS.md) for the full 7-runtime report.

---

## Reproducing locally

Run the benchmark runner from the repository root:

```bash
node benchmarks/run-bench.mjs
# Quick smoke run (fewer requests, 1 round):
node benchmarks/run-bench.mjs --quick
# Include locally built SharpFlare (net10.0-netwasm + net12.0-wasi) workers:
SHARPFLARE_DIR=/path/to/SharpFlare node benchmarks/run-bench.mjs
```

or via npm:

```bash
npm run bench:local
```

This builds the MoonBit worker for `js`, `wasm-gc`, and `wasm`, bundles the TypeScript (and Rust, plus SharpFlare when `SHARPFLARE_DIR` is set) baselines, starts one local Miniflare / `workerd` instance per runtime, verifies output parity before timing, runs the interleaved workloads with warmup discard, and writes fresh results to `benchmarks/results.json` and `benchmarks/RESULTS.md` (including bundle-size and cold-start tables). `benchmarks/RESULTS.md` is generated — run the command above to populate current numbers on your machine rather than relying on stale figures.

Typical prerequisites:

```bash
export PATH="$HOME/.moon/bin:/opt/homebrew/bin:$PATH"
npm install
```

---

## Reproducing on live Cloudflare Workers

Live mode benchmarks **already-deployed** Cloudflare Workers URLs over HTTP with the same pre-timing output verification and interleaved rounds. First emit deployable bundles, deploy them to your Cloudflare account (with a bound `BENCH_KV` namespace and identical `compatibility_date`), and then pass the deployed URLs via `--urls`:

```bash
# 1. Emit deployable Worker bundles under benchmarks/dist/
node benchmarks/run-bench.mjs --emit-dist

# 2. Deploy each worker from benchmarks/dist/<runtime>/ (e.g. with wrangler deploy),
#    then run the live benchmark against the deployed URLs:
node benchmarks/run-bench.mjs --mode live --urls '{
  "typescript": "https://moonflare-bench-typescript.<subdomain>.workers.dev",
  "moonbit-js": "https://moonflare-bench-moonbit-js.<subdomain>.workers.dev",
  "moonbit-wasm-gc": "https://moonflare-bench-moonbit-wasm-gc.<subdomain>.workers.dev",
  "moonbit-wasm": "https://moonflare-bench-moonbit-wasm.<subdomain>.workers.dev",
  "rust": "https://moonflare-bench-rust.<subdomain>.workers.dev"
}'
```

Optional flags: `--quick`, `--rounds N`, `--requests N`. Live mode writes `benchmarks/results-live.json` and updates `benchmarks/RESULTS.md` (measuring client latency plus `server-timing` handler latency; deterministic bundle sizes are recorded by local mode in `benchmarks/results.json`).

Compare live numbers only with other live numbers collected in the same region, account, and time window — network distance and edge scheduling dominate latency differences.
