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

Every measured response is verified against the expected canonical output (or checksum) for that workload. For `plaintext`, `compute100k`, `kv`, and `markdown`, responses are deterministic and checked directly; for `json`, canonical fields are verified (the `runtime` label differs per runtime by design). A runtime whose output mismatches is not silently ranked — the benchmark fails, so a faster wrong answer cannot win.

### Total gzipped upload size

Bundle size is reported as **total upload payload** = JS glue (host shim + adapters + generated JS) + Wasm module (when present), both raw and gzipped, with per-component breakdown. Gzipped total is emphasized because Cloudflare Workers uploads are compressed and startup/module-size cost tracks the compressed payload. For Wasm targets, the JS shim is part of the bundle and is never omitted from the total.

### Latency and throughput

For each workload the runner reports request counts, concurrency, requests per second (RPS), latency percentiles (mean, p50, p95, p99, min, max), and, where available, handler-only timing from the `server-timing` header. Concurrency and request counts follow the SharpFlare reference configuration (for example `plaintext`/`json` at concurrency 16, `compute100k` at concurrency 8 and fewer requests).

---

## Same-machine 7-runtime comparison (including SharpFlare)

All 7 runtimes — TypeScript (V8 JS), MoonBit (JS, WasmGC, Wasm), Rust (`workers-rs`), and C# (SharpFlare `net10.0-netwasm` and `net12.0-wasi`) — are built locally and benchmarked interleaved in the same `workerd` process using **64 discarded warmup requests** per workload (ensuring V8 TurboFan reaches steady-state optimization on JS workloads) and **3 interleaved rounds**.

See [`benchmarks/sharpflare-worker/README.md`](../benchmarks/sharpflare-worker/README.md) for reproducing the SharpFlare builds locally, and [`benchmarks/RESULTS.md`](../benchmarks/RESULTS.md) for the full 7-runtime report.

---

## Reproducing locally

Run the benchmark runner from the repository root:

```bash
node benchmarks/run-bench.mjs
# Include locally built SharpFlare (net10.0-netwasm + net12.0-wasi) workers:
SHARPFLARE_DIR=/path/to/SharpFlare node benchmarks/run-bench.mjs
```

or via npm:

```bash
npm run bench:local
```

This builds the MoonBit worker for `js`, `wasm-gc`, and `wasm`, bundles the TypeScript baseline, starts local `workerd` via Miniflare, runs the interleaved workloads with warmup discard and checksum verification, and writes fresh results to `benchmarks/RESULTS.md` (including bundle-size tables). `benchmarks/RESULTS.md` is generated — run the command above to populate current numbers on your machine rather than relying on stale figures.

Typical prerequisites:

```bash
export PATH="$HOME/.moon/bin:/opt/homebrew/bin:$PATH"
npm install
```

---

## Reproducing on live Cloudflare Workers

To measure real edge behavior instead of local `workerd`:

```bash
node benchmarks/run-bench.mjs --mode live
```

Live mode deploys the benchmark Workers to your Cloudflare account (using Wrangler credentials) and measures requests against the deployed endpoints. Requirements:

- Authenticated Wrangler (`npx wrangler login`) or `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`.
- A KV namespace binding for the `kv` workload.
- The same `compatibility_date` across runtimes.

Compare live numbers only with other live numbers collected in the same region, account, and time window — network distance and edge scheduling dominate latency differences. Live mode still reports bundle sizes separately, since upload size is deterministic and independent of request placement.
