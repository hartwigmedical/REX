# REX's BAM engine

REX reads local BAMs with its own engine rather than htslib's iterator, and
draws them off the main thread. It must never show a read differently: every
read and every row is what htslib-based REX showed, and every pixel too, but
for a shade at the edge of a shape where a view is drawn in bands. CRAM, remote
files and CSI indexes are still read by htslib, and `REX_ENGINE=htslib` reads
everything as REX used to.

## What changed, 2026-10-01

The engine started as REX Native, a separate build beside REX and REX PROD.
It is now how REX reads, and REX Native is gone: `./build.sh` and
`VARIANT=prod ./build.sh` both build with it.

- **Reading.** Blocks are read in one go and inflated across the cores with
  libdeflate; records are decoded byte for byte as htslib decodes them; a
  window is built from runs of records on every allowed core, and packed into
  rows while the later runs are still being decoded.
- **Drawing.** A view of 50,000 reads held the app for 3 seconds on every
  redraw, because NSBezierPath slows down with every point added to a big
  path. The same shapes are now built as Core Graphics paths and filled the
  same way, and a big view is drawn in the background, a band of rows to a
  core, and shown when done. The main thread only ever shows a finished
  picture.
- **Checked.** `rex truthset` holds every record and every window to htslib
  and to a transcription of PROD's window building; `PackingTests` holds the
  packing to trying each row in turn, under both engines; the `drawcheck`
  tour command holds the drawing to the old drawing, byte for byte, and
  `rendercheck` the pictures drawn in bands to the view drawing itself, to
  within one shade.

## The baseline from here

There is one REX: `./build.sh` builds it from the working tree, and REX PROD is
the same code at a release tag. The first PROD released with this engine and
the background drawing is the baseline every later optimisation is measured
against, with `rex perf`'s session on the same seeds, and held to the same checks:
`rex truthset --full`, `PackingTests`, and the `drawcheck` and `rendercheck`
tour commands. Results against older builds stay below for the record.

## What the engine does

1. Opens the BAM itself, read only, and checks it agrees with htslib on where
   the records start.
2. Reads the BAI itself and plans which chunks to read exactly as htslib's
   `hts_itr_query` does, step for step.
3. Reads the blocks a region needs in one go, and inflates them with
   libdeflate, the library htslib itself uses, across the cores it is allowed.
4. Decodes every record byte for byte as htslib's `bam_read1` does, into the
   same `bam1_t`, with the same checks and the same errors.
5. Builds the window on every allowed core: the region is cut into runs at
   places the index says a record starts, or where four records in a row
   parse as records, and each run is decoded and admitted on a thread of its
   own. Every run has to end exactly where the next begins; if one does not,
   the window is built one record at a time instead, so a wrong guess can only
   cost speed.
6. Keeps inflated blocks in a shared cache, a 24th of the Mac's memory between
   256 MB and 2 GB, so a pan or a return finds them ready, and after each
   fetch inflates the stretch either side in the background for the next pan.
   A window asked for again, as going back to a place asks, is kept whole.
7. Leaves CRAM, remote files and CSI indexes to htslib.

Window building is faster for both engines: CIGARs and bases are copied
whole, reads are appended to columns without Swift's copy-on-write check,
each read's drawn span and its share of the coverage are worked out on the
thread that decoded it, and read names are hashed four at a time. Packing
finds each read's row with a vector scan of sixteen rows at a time, or a tree
of minimums past 512 rows. Rows are packed outward from the line: the reads it
crosses take the top rows in the order sorted by, then the reads right of it
are packed from it rightwards and those left of it from it leftwards, each in
the first row free for it. Sorted by start, as REX starts, the reads the line
crosses come in that order, so under the native engine everything from the
line rightwards is packed as the runs come in, in order, from a calendar of
when each row comes free, and the reads left of it once every read is in, in
about 7 ms for a 447,000-read window, where putting the rows in order at the
line afterwards took 1 ms.
Reads are taken by where each is drawn from, its clips included, and one out
of that order, as a read clipped on its left often is, has the window packed
once every read is in: taken by the aligned start, reverse reads, their 3'
ends clipped on the left, sank to the bottom of the pile.
Every layout is the one trying each row in turn gives, row for row, which
`PackingTests` holds both engines to across every grouping, sort and pinning.
A read the filters leave out costs its flag checks and ten bytes, its
place, MAPQ and kind, kept so the Filter panel can count what each of its
choices hides in view; downsampling adds those it thins.

## Drawing

Each view's reads are drawn from a `ReadsPicture`, a snapshot of everything
they are drawn from, so they can be drawn on any thread. A window of 2,000
reads or more is drawn in the background, in bands of rows of about as many
reads each, a band to a core, each through a context set up as the view's own
is, and the view shows the bitmap when it is done; the main thread only ever
copies a finished picture. While a picture is on its way, a view that has only
moved shows the last one moved to match; anything else waits for its own. A
render of other reads, or of the margins of a view left behind, is stopped as
soon as the view moves on, so a new view never waits behind an old one.
Smaller windows, bitmaps of a view and printing are drawn in place, as before.

Two things made the drawing slow. NSBezierPath slows down with every point
added once a path holds many pieces, so gathering the reads' shapes in one
took seconds; they are gathered in a `CGMutablePath` instead, the same pieces
in the same order, and filled and stroked with NSBezierPath's own rules. And
making a colour for each read went through a lock AppKit shares across
threads; colours are now made once a draw for each kind of read.

Bands were first dropped for not being exact: Core Graphics fills a pixel
according to every shape in the path, so a band, holding fewer reads than the
whole, can come out a shade apart at the edge of a shape, and so can a path
that leaves out the reads off to the side of what is drawn. On 2026-10-01 the
user took at most one shade, a 255th of one channel, for the speed: no read
moves or changes colour, and `rendercheck` fails on any byte further apart.
Reads wholly off to the side are now passed over as well.

| View | Reads | Before, on the main thread | Main thread now | In one pass in the background | In bands |
|---|---|---|---|---|---|
| 5 kb | 3,422 | 23 ms | 10 ms, drawn in place | 6 ms | |
| 10 kb | 7,338 | | | | 1.6 ms |
| 30 kb | 22,299 | 548 ms | under 5 ms | 44 ms | 3.6 ms |
| 100 kb | 50,238 | 3,020 ms | 4 ms | 430 ms | 22 ms |
| 150 kb | 62,438 | | | 700 ms | 105 ms |

Timed by the `drawtime` and `rendertime` tour commands on the GIAB BAM, a
1,411 by 673 point view on a Retina display, M5 Pro; bands with 12 threads,
on a 1,356 by 673 point view. Of the 700 ms of one pass, 85% was Core
Graphics' antialiased rasteriser (`aa_render`), so cores were the lever.

### Holding it to itself

The `drawcheck` tour command draws each read view twice in place, with paths
and colours made as before and as now, and compares the two bitmaps byte for
byte, and reports whether any differ; `rendercheck` compares the background
render with the view drawing itself, counts the bytes a shade apart, and fails
on any further apart.

| Date | Views | Settings | Result |
|---|---|---|---|
| 2026-10-01 | 200 bp, 5, 30 and 100 kb of the GIAB BAM | every base, soft clips in full and as a band, colour by strand, pairs, grouped by strand, every 50th read selected | drawcheck and rendercheck identical in every view |
| 2026-10-01, bands | 300 bp, 10, 30, 100 and 150 kb, and 100 kb after a fast drag | every 50th read selected at 30 kb | drawcheck identical; rendercheck within one shade, 128 of 14.6 million bytes a shade apart at 30 kb and none in the other views |

## Threads

REX shares the Mac. A fetch someone is waiting on takes 12 threads, never more
than the cores less two; work nobody is waiting on, prefetching and whole-file
reads, takes half that at a lower priority.

A slice reads each block once, so its readers read in the background and add
nothing to the block cache, though they take what it holds. Adding them, a
2 Mb slice of HG002 filled the cache, 2 GB on a 48 GB Mac, pushing out the
blocks the views had read, and REX peaked at 3.5 GB where it now peaks at
1.3 GB; the slice takes as long and writes the same records.

| Setting | Threads |
|---|---|
| Default | 12, or the cores less two |
| `REX_NATIVE_THREADS=8` | 8 |
| `REX_NATIVE_THREADS=all`, or the `NativeMaximumPerformance` default | every core |
| `REX_NATIVE_CACHE_MB=1024` | block cache of 1 GB |

## Holding it to htslib

`rex truthset <bam> --full` compares the two engines on one BAM:

- the chunk list each plans, for every region;
- every record each returns for every region, field by field and byte by byte, in order;
- the window each builds, every stored field, under thirteen settings,
  downsampling among them, against a window built as PROD built it, with
  the engine's caches kept, emptied and used, on one thread and on every core;
- with `--full`, every record in the file, in file order.

It prints nothing about a read, only where a difference was found, and exits 1
on any.

### Results

| Date | BAM | Plans | Records | Windows | Whole file | Result |
|---|---|---|---|---|---|---|
| 2026-09-30 | HG002 GIAB, 70 GB | 200,000 regions | 80,485,155 records in 20,000 regions | 7,000 windows, 26,217,157 reads | 759,595,665 records | identical |
| 2026-10-01 | HG002 GIAB, 70 GB | 200,000 regions | 80,485,155 records in 20,000 regions | 3,900 windows, 13,382,395 reads, each built as PROD built it and six ways now, 19 thinned by downsampling | 759,595,665 records | identical |
| 2026-10-26 | HG002 GIAB, 70 GB | 20,000 regions | 9,923,836 records in 2,000 regions | 4,200 windows, 14,604,677 reads, each built as PROD built it and six ways now, 3 thinned by downsampling, the reads left out among the fields | 759,595,665 records | identical |
| 2026-11-05 | HG002 GIAB, 70 GB | 20,000 regions | 9,923,836 records in 2,000 regions | 4,200 windows, 14,604,677 reads, each built as PROD built it and six ways now, 3 thinned by downsampling, with a fetch saying its steps | 759,595,665 records | identical |
| 2026-11-09 | HG002 GIAB, 70 GB | 20,000 regions | 9,923,836 records in 2,000 regions | 4,200 windows, 14,604,677 reads, each built as PROD built it and six ways now, 3 thinned by downsampling, with Filter's checks of a read's length, fragment, fields and motif | 759,595,665 records | identical
| 2026-11-10 | HG002 GIAB, 70 GB | 20,000 regions | 9,923,836 records in 2,000 regions | 4,200 windows, 14,604,677 reads, each built as PROD built it and six ways now, 3 thinned by downsampling, with Where in samtools' words and qualities kept for it | 759,595,665 records | identical |
| 2026-11-20 | HG002 GIAB, 70 GB | 20,000 regions | 9,923,836 records in 2,000 regions | 4,200 windows, 14,604,677 reads, each built as PROD built it and six ways now, 3 thinned by downsampling, with an Ultima read's t0 kept where it has an indel, and the tags of a read with an indel kept for it | 759,595,665 records | identical |
| 2026-12-24 | HG002 GIAB, 70 GB | 20,000 regions | 9,923,836 records in 2,000 regions | 4,200 windows, 14,604,677 reads, each built as PROD built it and six ways now, 3 thinned by downsampling, with where each read's bases start counted in 64 bits | 759,595,665 records | identical |

## Measuring it

`tools/perf.py` is the one way to measure a change: [performance.md](performance.md)
says what it runs, where each run is kept and what fails one.

`rex perf`'s session takes one build through a seeded, person-like session:
jumps to new places at view sizes from 1 to 150 kb, pans, zooms and returns to
places seen before, 100 ms apart. Only actions that fetch are timed, and they
fetch as REX does, the view with a margin either side. The same seed gives any
build the same session, so PROD and this build can be run one after the other
on the same BAM. The file cache is warmed first by a session nobody times, so
neither is flattered by file pages the other left in memory. Its engines part
runs both engines of one build side by side, through fixed window sizes, first
read and again, and the same session.

### Results

Filled in by each run, newest last.

| Date | Build | BAM | Session | Fetches | p50 | p90 | p99 | max | Total |
|---|---|---|---|---|---|---|---|---|---|
| 2026-09-30 | Native, 12 threads, ran first | HG002 GIAB, 70 GB | seed 101 | 154 | 5.4 ms | 10.6 ms | 20.2 ms | 22.9 ms | 0.90 s |
| 2026-09-30 | PROD prod-2026-09-30.3, ran second | HG002 GIAB, 70 GB | seed 101 | 154 | 6.9 ms | 32.5 ms | 46.1 ms | 49.9 ms | 2.12 s |
| 2026-09-30 | PROD prod-2026-09-30.3, ran first | HG002 GIAB, 70 GB | seed 202 | 157 | 20.5 ms | 36.2 ms | 40.0 ms | 42.5 ms | 3.12 s |
| 2026-09-30 | Native, 12 threads, ran second | HG002 GIAB, 70 GB | seed 202 | 157 | 4.5 ms | 13.3 ms | 16.0 ms | 17.4 ms | 0.88 s |
| 2026-10-01 | REX, native engine, 12 threads, after a warming session | HG002 GIAB, 70 GB | seed 606 | 163 | 2.3 ms | 8.9 ms | 17.3 ms | 20.4 ms | 0.61 s |
| 2026-10-01 | PROD prod-2026-09-30.3, after it | HG002 GIAB, 70 GB | seed 606 | 163 | 9.6 ms | 29.1 ms | 38.9 ms | 40.0 ms | 2.00 s |
| 2026-10-01 | REX, native engine, 12 threads | HG002 GIAB, 70 GB | seed 707 | 146 | 2.1 ms | 11.4 ms | 16.7 ms | 18.5 ms | 0.53 s |
| 2026-10-01 | PROD prod-2026-09-30.3, after it | HG002 GIAB, 70 GB | seed 707 | 146 | 10.4 ms | 33.9 ms | 37.7 ms | 39.2 ms | 2.12 s |

Over both orders Native spent 1.78 s fetching against PROD's 5.24 s, 2.9 times
less, and its slowest fetch took 22.9 ms against 49.9 ms. By action, medians in
milliseconds, Native against PROD:

| Seed | Jump | Pan | Zoom out | Back |
|---|---|---|---|---|
| 101 | 7.5 against 6.3 | 2.9 against 24.2 | 5.4 against 20.9 | 1.4 against 3.5 |
| 202 | 7.1 against 17.1 | 5.6 against 29.2 | 2.7 against 11.7 | 2.2 against 16.2 |
| 606, 2026-10-01 | 5.2 against 4.3 | 3.1 against 20.5 | 3.4 against 17.8 | 0.1 against 3.3 |
| 707, 2026-10-01 | 3.2 against 6.7 | 3.2 against 19.8 | 1.4 against 9.7 | 0.2 against 10.5 |

On 2026-10-01, over both seeds, REX spent 1.14 s fetching against PROD's
4.12 s, 3.6 times less, and pans ran six times faster.

A jump to somewhere new is bound by inflating the blocks, about 43 ms of work
for a 250 kb window at 60x spread over the threads, so it gains least. Pans and
returns find their blocks already inflated, by the cache or by the prefetch
after the fetch before.

These time the fetch, which reads, decodes, filters, counts coverage and packs;
drawing is timed separately, above.

## End to end

`rex perf` writes the seeded session as a tour too, `session.tour`: every
change of view, the same pause apart, each run under `timed`, which times it
until the view has landed and every read view shows its whole picture, and
records the longest the main thread was held meanwhile. The same tour runs in
any build that has `timed`; for the last PROD it was patched into a copy of
prod-2026-09-30.3.

| Date | Build | Session | Changes of view | Until each picture is whole | Main thread held, in all | Median | 90th percentile | Slowest |
|---|---|---|---|---|---|---|---|---|
| 2026-10-01 | PROD prod-2026-09-30.3 | seed 606, 200 actions | 196 | 320.0 s | 207.3 s | 412 ms | 4,961 ms | 12,818 ms |
| 2026-10-01 | REX, one pass in the background | seed 606, 200 actions | 196 | 30.1 s | 3.1 s | 54 ms | 498 ms | 1,179 ms |
| 2026-10-01 | REX, in bands, stale renders stopped | seed 606, 200 actions | 196 | 9.6 s | 3.4 s | 40 ms | 64 ms | 214 ms |

In bands, REX takes 33 times less time than PROD to show every picture whole,
and holds the app 61 times less. By the size of the view, medians:

| View | Views | PROD | REX, one pass | REX, in bands |
|---|---|---|---|---|
| 1 kb | 16 | 48 ms | 41 ms | 32 ms |
| 5 kb | 19 | 72 ms | 51 ms | 42 ms |
| 10 kb | 25 | 123 ms | 57 ms | 40 ms |
| 30 kb | 28 | 560 ms | 80 ms | 34 ms |
| 75 kb | 9 | 4,242 ms | 160 ms | 33 ms |
| 100 kb | 19 | 2,968 ms | 202 ms | 46 ms |
| 150 kb | 21 | 7,238 ms | 709 ms | 148 ms |

A small view costs both about the same, what any change of view costs the
app around the reads; in bands, every size now costs about that, but for the
widest. A wide one is where PROD held the app for seconds.

## Against IGV

The same seeded session, 196 changes of view on the GIAB BAM, replayed
through IGV 2.19.7's batch port on the same Mac on 2026-10-02, one after the
other with REX. IGV ran from a folder of its own (`--igvDirectory`) with a
preferences file of its own (`--preferences`): downsampling off, as REX's is
by default, and reads shown up to 150 kb, as REX shows them, in a 1,600 by
1,000 window, with the same reference FASTA and no gene track. Each view was
timed from `goto` until a `snapshot` of it came back, which IGV takes only
once the view is loaded and painted; a second `snapshot` of the same view
times painting and writing the PNG alone, so IGV's figure is given both with
and without it.

| Build | Until each picture is whole | Median |
|---|---|---|
| REX, 2026-10-02 | 7.8 s | 40 ms |
| IGV 2.19.7 | 161.8 s, or 110.2 s less its own painting and PNG | 419 ms |
| PROD prod-2026-09-30.3 | 320.0 s | 412 ms |

By the size of the view, medians in milliseconds:

| View | Views | REX | IGV | IGV less painting | PROD |
|---|---|---|---|---|---|
| 1 kb | 16 | 36 | 91 | 35 | 48 |
| 5 kb | 19 | 41 | 170 | 86 | 72 |
| 10 kb | 25 | 40 | 250 | 140 | 123 |
| 30 kb | 28 | 41 | 627 | 427 | 560 |
| 75 kb | 9 | 28 | 2,953 | 1,665 | 4,242 |
| 100 kb | 19 | 34 | 2,040 | 1,437 | 2,968 |
| 150 kb | 21 | 85 | 1,631 | 1,111 | 7,238 |

REX shows the session whole 21 times sooner than IGV, 14 times sooner than
IGV's loading alone; IGV's time grows with the view, and REX's barely does.
IGV paints at one pixel a point here, and REX at two.

## What limits it

- **A change of view, whatever it shows**, costs the app 30 to 40 ms around
  the reads, about 7 of the 9.6 s of the session above. For 150 jumps to 1 kb
  views, 34 ms of a median 41 passes before the reads land, and in it the main
  thread is held about 22 ms at once: SwiftUI updating and laying out the
  whole browser, which reads the locus in its `tracks`, and Core Animation
  committing it; the fetch result waits for the main thread meanwhile.

- **A jump to somewhere new** is bound by inflating the blocks: libdeflate
  manages about 1 GB a second a core here, as fast as anything tried (the
  system zlib 0.94, Apple's Compression 0.61). A 200 kb window at 60x is about
  300 blocks.
- **The Mac after a pause.** After 100 ms idle, macOS runs a short burst on
  six cores at a reduced clock: 300 blocks take 7.5 ms rather than the 1.5 ms
  they take on a busy Mac. Thread counts, priorities and warm-up spins do not
  change it, so the only lever is less work.
- **Packing** is first fit, one read after another, about 11 ns a read; from
  the line rightwards it is done while the later runs are still decoding.
