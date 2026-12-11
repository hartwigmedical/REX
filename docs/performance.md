# Request performance

Build the release harness, then benchmark the same BAM and loci before and
again after a change. Include small, large, dense and spliced regions relevant
to the change. Use a quiet machine on the same power settings.

```sh
swift build -c release --product rex
.build/release/rex benchmark test_data/HG002_SV_V38.redux.bam \
  chr17:7668000-7678000 chr17:7600000-7850000 \
  --iterations 50 --out /tmp/rex-baseline.json \
  --flamegraph /tmp/rex-baseline.speedscope.json

# After rebuilding the changed code:
.build/release/rex benchmark test_data/HG002_SV_V38.redux.bam \
  chr17:7668000-7678000 chr17:7600000-7850000 \
  --iterations 50 --out /tmp/rex-current.json \
  --flamegraph /tmp/rex-current.speedscope.json \
  --baseline /tmp/rex-baseline.json
```

`rex benchmark` exits nonzero for incompatible baselines, changed read counts,
or regressions in median, p95 or estimated window bytes. The default allowance
is 20% plus 0.2 ms for timings, and 20% for window bytes; adjust the fraction
with `--tolerance 0.10`. Raw samples are retained in JSON. Rerun a failing timing
comparison to establish whether it is repeatable. This is a local performance
gate, not a portable absolute speed assertion.

Rebuild requests bypass the whole-window cache and disable speculative
prefetch, after three unmeasured warmups per locus (`--warmup N`). They retain
inflated block and OS file caches. Cached requests are timed separately, after
populating the window cache. Under htslib the second case is labeled
`repeat (uncached)`, because that engine has no whole-window cache. These are
warm request benchmarks, not disk-cold or end-to-end UI measurements. Use
`rex session1` for person-like sessions and the `rendertime` tour command for
drawing. Windows here use the default filters, sort and layout.

Open the flamegraph JSON in [Speedscope](https://www.speedscope.app/) (use a
local installation for sensitive workloads). The exporter follows its
[evented profile format](https://github.com/jlfwong/speedscope/blob/main/src/lib/file-format-spec.ts).
Choose a thread and Time Order or Left Heavy. Named stages include request,
cache hit, planning, decode runs, finishing names/depth, row following, column
assembly and row sorting. Workers have separate thread profiles; parallel
worker time must not be added to obtain request latency. The trace is wall
time, including waits, not sampled CPU stacks. It does not measure L1 misses.
Use Instruments Time Profiler / Counters to investigate individual functions
or hardware cache behavior more closely.

Trace capture runs *after* timed samples, so instrumentation locks and export
do not inflate the regression timings. `RequestProfile` is also available to
callers of `AlignmentWindow.fetch(profile:)`; normal app requests pass no
collector. Trace names contain no loci, read names or source paths. Benchmark
reports contain requested loci and source file metadata; keep them local.
Every output is checked against the BAM and its indexes before writing.

Memory reports include process peak RSS and the window's existing
`approximateBytes` estimate (fixed fields, arenas and coverage, excluding
allocator overhead and some optional fields). RSS is a process high-water
mark, not per-request allocations or retained heap, and is informational
rather than a regression gate. The source size, modification time, file
identity, engine, build configuration, OS, core count and memory/cache/thread
settings must match a baseline. A report does not prove correctness: keep
`swift test`, `PackingTests` and `rex truthset <bam> --full` passing for window
changes. Drawing changes also require the tour's `drawcheck` and `rendercheck`.

Exercise the CLI's export, success/failure gates, malformed baseline handling
and source protection with a nonempty large region:

```sh
python3 tools/test_request_benchmark.py .build/release/rex \
  test_data/HG002_SV_V38.redux.bam chr17:7600000-7850000
```

## Memory locality

A cache fetches a line of neighboring bytes, not just one integer. Traversing
contiguous arrays often uses those neighboring values immediately; following
pointers can fetch unrelated lines and wait for each pointer before knowing
what comes next. The exact line size depends on the CPU. REX already uses
parallel contiguous columns and shared payload arenas, so copying less and
reading only relevant columns can matter more than replacing containers.

## Measured change, 2026-10-15

On this Apple silicon Mac, four alternating before/after runs of 100 rebuilds
per locus, three warmups, GIAB HG002 Redux BAM, native engine defaults:

| Requested region | Reads | Before median | After median | Less request time |
|---|---:|---:|---:|---:|
| chr17:7668000-7678000 | 2,234 | 0.176 ms | 0.146 ms | 17% |
| chr17:7600000-7850000 | 55,351 | 1.999 ms | 1.273 ms | 36% |

Numbers are the median of the four run medians. These measure warm rebuilds,
not overall app speed. The changes reuse the already computed drawn-span
columns while sorting rows, avoiding CIGAR lookups for every read, and copy
large quality arenas across disjoint runs in parallel, as bases already did.
The initial trace identified quality copying and final packing as substantial
stages. No reduction in retained window storage is claimed.

Validation: 234 Swift tests passed; CLI integration checks passed for both
engines; the GIAB truth set matched 2,000 plans, 709,934 records over 200
regions, 650 window configurations, and all 759,595,665 whole-file records.
Local raw samples and the resulting trace are in `scratch/performance/`
(ignored by git).

## Zooming out, 2026-11-18

`rex zoombench <bam> <locus>` zooms out at a trackpad's pace, 60 steps a
second growing 1.05 times each, through the read of the view the app makes:
the view with its margin, built without the engine's window cache, its
alleles counted. It reads three ways: as REX read before, a read at every
step past what is held, none stopped; a newer read stopping the last, as a
button or key zoom now reads; and as a pinch or the wheel now reads, what is
held drawn at every step and one read as the fingers lift, or 150 ms after
the wheel stops. Medians of three, alternated, after one untimed run.

GIAB HG002, native engine, on 18 cores.

| Zoom | Way | Stood still | Settled | Reads | Decoded | CPU |
|---|---|---|---|---|---|---|
| chr17 TP53, 2 to 126 kb, 30x | before | 657 ms | 53 ms | 41 | 1,215,779 | 1.65 s |
| | newer stops the last | 238 ms | 53 ms | 19 | 596,193 | 0.89 s |
| | now, fingers lift | 0 | 102 ms | 1 | 50,490 | 0.12 s |
| | now, wheel | 0 | 258 ms | 1 | 50,490 | 0.13 s |
| chrM, 1 to 16.6 kb, one run | before | 2,903 ms | 2,503 ms | 25 | 44,947,670 | 35.80 s |
| | newer stops the last | 1,450 ms | 1,050 ms | 25 | 1,801,205 | 1.55 s |
| | now, fingers lift | 0 | 1,092 ms | 1 | 1,801,205 | 1.12 s |
| | now, wheel | 0 | 1,249 ms | 1 | 1,801,205 | 1.12 s |

Stood still is the longest the view did not follow the fingers; now it
follows every step, blank past what was read until the read lands. Settled
is from the last step to the view's reads ready.

Run as the app ran its reads before, in `Task.detached`, the chrM zoom out
before never finished: all 18 of Swift's cooperative threads waited in
`NativeBlockPipeline.advance()` on batches queued to GCD, which made no
thread for them, and the process sat at 0% CPU for 14 minutes until
stopped. The app's reads of the view now run on GCD threads through
`offThePool`, where one waiting is made up for. `REX_BENCH_POOL=cooperative`
reads as before.
