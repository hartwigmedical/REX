# Performance

## Measuring a change

`tools/perf.py` is the one way to measure a change to REX. It builds REX in
release, measures it, saves the run and compares it with the run before.

```sh
python3 tools/perf.py                       # build, measure, compare with the last run
python3 tools/perf.py --baseline <run>      # compare with that run instead
python3 tools/perf.py --compare <old> <new> # print two saved runs side by side
python3 tools/perf.py --record              # also write the headline under Now
```

Run it before a change and again after, on a quiet Mac on the same power
settings: anything else running moves the numbers. It reads the GIAB BAM and
the synthetic bench from the main checkout's `test_data/`, whichever worktree
it builds, and saves each run in the main checkout's
`scratch/perf/<date>-<commit>/`, with `+dirty` for uncommitted changes. Git
ignores the folder: the reports name loci and source files, so keep them local.

| In a run | What it holds |
|---|---|
| `perf.json`, `perf.txt` | `rex perf`: every number in [the parts](#the-parts), how each is gated, the timings behind each window's medians, and the machine and settings it ran under |
| `requests.speedscope.json` | A time profile of the windows, stage by stage |
| `session.tsv`, `session.tour` | Every fetch of the seeded session, and the same session as a tour the app can replay |
| `perf.tour`, `drawing/`, `rex-timed.tsv` | The app through `tools/perf.tour`: four views, each timed from the request until its picture is whole, with the longest the main thread was held, checked with `drawcheck` and `rendercheck`, its background render timed and the app's memory read |
| `summary.json`, `summary.txt` | Every number, and its change from the baseline |
| `headline.md` | The few numbers that say where REX stands |

A run fails when:

- a drawing check fails: `drawcheck` must stay identical, and `rendercheck`
  within one shade;
- a count changes: a window's reads, rows or records, the session's reads,
  what both engines read, or a view's reads. A faster REX still shows every
  read: nothing filtered, sampled or approximated;
- a timing grows by more than 20% plus 0.2 ms, or 5 ms for a zoom's
  settling, or a window's bytes by more than 20%. `--tolerance` sets the
  share.

Peak memory, p95s, each action's session median, first reads from cold
caches, the app's view times, the engines side by side and panning are
shown, marked when higher, but never fail a run: high-water marks, tails,
cold reads and a single launch of the app move with whatever else the Mac is
doing. Four launches of one build took 38 to 72 ms for the first view. Rerun a failing comparison to see whether it
repeats. A run is compared only with one of the same workload on the same
machine and settings, as `rex perf` records them. `--baseline` says when the
run it names is not comparable.

The app runs with your own `settings.json`, read but never saved during a
tour, so a change of preferences, such as the interface size or Every core,
changes what is measured: keep them as they were between runs you compare.

To measure another build, such as PROD, give its binaries with `--rex`,
`--app` and `--no-build`; its `rex` must have `perf`. Copy an old `REXApp`
beside the one in `.build/release` before rebuilding, so that it can still
load Sparkle.

A run does not prove correctness. Keep `swift test`, `PackingTests` and
`rex truthset <bam> --full` passing for window changes. After a change to
`rex perf` itself, run its checks, with a locus that has reads:

```sh
python3 tools/test_perf.py .build/release/rex \
  test_data/HG002_SV_V38.redux.bam chr17:7600000-7850000
```

## Now

<!-- perf.py --record writes from here -->
No run recorded yet.
<!-- to here -->

## The parts

`rex perf <bam> --out <folder>` measures how REX reads, in five parts, in
this order. Each starts from cold caches: no reader, built window or
decompressed block is kept from the part before, though macOS keeps the
file's pages. Every window is fetched as the app fetches one, its alleles
counted at base quality 20. `--parts` runs some alone; `rex` lists every
option. Medians take the midpoint of the two central timings, p95s the
nearest rank.

### Requests

At 10 kb and 250 kb around TP53: the first build from cold caches, then,
after three untimed, 20 builds past the window cache and 20 returns from it.
Builds keep the decompressed blocks and file pages warm and leave out
prefetching. A repeat is `cached` only when every one returns the window
primed before timing, its serial included. With htslib, without a window
cache, or for a window too large for it, a repeat is `repeat (uncached)`;
mixed hits and misses fail the run. Each window's reads, rows, reads left
out and bytes are kept, with the minor page faults of a build. The records
alone, decoded without a window, show what REX adds on top of decoding, and
the Filter panel's counts are timed over the whole window.

For a full-depth pileup, use the synthetic bench that
`tools/make_test_bench.sh` makes. `rex bench` checks it against its
manifest, building temporary indexes and removing them afterwards.

```sh
.build/release/rex bench test_data/bench
.build/release/rex perf test_data/bench/deep_pileup.bam --parts requests \
  --loci chr17:7674900-7675600 --iterations 50 --out scratch/perf/deep
```

### Sessions

A seeded, person-like session of 200 actions: jumps to new places, pans,
zooms and returns, 100 ms apart. Only an action that leaves what was fetched
fetches, the view with a margin either side, as in the app. The same seed
gives the same session in every build, and `session.tour` is that session
for the app to replay.

### Engines

htslib and REX's own engine side by side, taking turns to go first so that
neither reads pages the other has just read, and held to the same reads: 20
windows at each of the 1, 10, 50 and 150 kb views, built first and again; the
records alone on 20 more; a pan of 30 steps; the first 20 million records of
the file end to end, as the read name index reads them; and the seeded
session. Left out when the native engine cannot read the source.

### Panning

The 10 kb locus and the seven beside it, fetched a window at a time as a pan
fetches, with a reader opened for each fetch and with the reader pool's.

### Zooming

From 2 kb at TP53 out to 120 kb at a trackpad's pace, 60 steps a second
growing 1.05 times each, four ways: as REX read before, a read at every step
past what is held; a newer read stopping the last, as a button or key zoom
reads; and as a pinch and the wheel read, one read as the fingers lift or
150 ms after the wheel stops. Stood still is the longest the view did not
follow the fingers; settled, from the last step to the reads of the view it
ends on. Medians of three runs, alternated, after one untimed.

### Time profiles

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
collector. Trace names contain no loci, read names or source paths. Reports
contain loci and source file metadata; keep them local. Every output is
checked against the BAM, its indexes and reference before anything is read.

### Memory

Memory reports include process peak RSS and the window's existing
`approximateBytes` estimate (fixed fields, arenas and coverage, excluding
allocator overhead and some optional fields). RSS is a process high-water
mark, not per-request allocations or retained heap, and is informational
rather than a regression gate. The source size, modification time, file
identity, engine, build configuration, OS, core count and memory/cache/thread
settings must match a baseline. A report does not prove correctness: keep
`swift test`, `PackingTests` and `rex truthset <bam> --full` passing for window
changes. Drawing changes also require the tour's `drawcheck` and `rendercheck`.

## Loading windows with allele counts

Release medians in milliseconds on 2026-12-13, native engine, three warmups
and 11 samples with `--alleles 20` at full depth. The earlier build counted
alleles after every fetch. The new build reads packed bases directly and
keeps the counts with the window. Each cache hit returned the same window
serial as the priming request. These times exclude drawing and the extra
margin the app requests around the visible region.

| Requested interval | Reads | Rebuild before | Rebuild after | Cached before | Cached after |
|---|---:|---:|---:|---:|---:|
| GIAB chr17:7668000-7678000 | 2,234 | 1.463 | 0.995 | 1.239 | 0.001 |
| GIAB chr17:7600000-7749999 | 33,959 | 26.337 | 12.655 | 23.554 | 0.002 |
| Deep pileup chr17:7674900-7675600 | 32,149 | 13.708 | 10.304 | 12.084 | 0.001 |

## Full-depth graphics

`perf.py` runs the drawing checks over the GIAB BAM and the deep pileup and
insertion fixtures in `test_data/bench`, in a REX window it opens and closes.
In-place drawing with and without path and colour caching must match exactly.
Background rendering may differ from in-place drawing by one shade per
channel. Each render time is the median of 21 background renders of the
visible rectangle, excluding fetching, layout and display compositing. The
read count includes offscreen rows.

### Release measurements, 2026-12-13

Two runs per build in reverse order on the second pass. Both builds used
the packed row index. The change reused the segment buffer and base paths,
avoided retaining the picture per base, and reduced colour conversions.
All drawing checks passed. Times below are in milliseconds.

| View | Reads | Before | After |
|---|---:|---:|---:|
| GIAB, 10 kb | 7,358 | 16.91 | 2.17 |
| GIAB, 150 kb | 55,395 | 247.44 | 12.30 |
| Synthetic pileup, 701 bp | 40,000 | 0.26 | 0.23 |
| GIAB beside pileup, 701 bp | 1,011 | 2.09 | 0.65 |
| Insertion track, 61 bp | 600 | 0.09 | 0.12 |
| Pileup beside insertions, 61 bp | 40,000 | 0.08 | 0.08 |
| GIAB beside insertions, 61 bp | 882 | 0.07 | 0.07 |

The short views have little work per band. The difference on the insertion
track was 0.03 ms and needs more runs to establish whether it persists.

## Library choices

- [HTSlib](https://pubmed.ncbi.nlm.nih.gov/33594436/) provides the reference
  implementation for testing and handles CRAM and remote reads. Both HTSlib
  and the native BGZF reader use [libdeflate](https://github.com/ebiggers/libdeflate),
  which supports ARM and whole-buffer decompression under the MIT license.
- The [mosdepth paper](https://doi.org/10.1093/bioinformatics/btx699)
  describes counting aligned blocks by changes at their endpoints and a
  prefix sum. REX already uses that approach in `WindowParts.swift`.
  Coverage summaries use a cumulative histogram or sort the actual counts
  when the maximum depth would make the histogram too large.
- [AIList](https://academic.oup.com/bioinformatics/article/35/23/4907/5509521)
  is a useful comparison for nested intervals. REX uses a tree over sorted
  blocks with a maximum end per node. Benchmark both on the same tracks
  before considering a replacement.
- [Roaring bitmaps](https://lemire.me/en/publication/arxiv14026407/) support
  compact set operations on integers. [CRoaring](https://github.com/RoaringBitmap/CRoaring)
  offers ARM NEON and a [choice of MIT or Apache 2.0](https://github.com/RoaringBitmap/CRoaring/blob/master/LICENSE).
  Consider it for repeated operations on large sets of row indices. Picking a
  single row already needs only two offsets. No additional library is used.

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

`rex zoombench <bam> <locus>`, now the zoom part of `rex perf`, zooms out
at a trackpad's pace, 60 steps a second growing 1.05 times each, through the
read of the view the app makes:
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
