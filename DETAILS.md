# REX in detail

The [README](README.md) keeps to the basics. This is the rest.

## Everything it does

| | |
|---|---|
| **BAM and CRAM** | Open several at once, local, `gs://` or signed https, stacked on one locus. |
| **Read search** | Find a read anywhere in the file and pin it to the top of the pile. |
| **Other BAMs** | With several BAMs open, the Read pane says where the read aligned in each of the others, each place clickable. |
| **What was clicked** | The Read pane gives the base clicked and its quality, or an insertion's bases each with its quality, with an Ultima read's tp and t0; an optional underline follows the pointer independently of record loading. |
| **Insertions** | Opened out across every track when asked, as IGV expands them: where several reads insert, a column as wide as the longest holds each read's inserted bases. |
| **Colours** | Change the strand colours under Colour by, and under the Display panel's More the base colours, up to four sets of them saved beside the Default, base background strength, and a fill of one of PowerPoint's patterns or an image of your own. Shade by fades every read as its MAPQ falls, whatever its colour, its range set on a strip of the MAPQs in view. Read height is Height under Display, Rows. |
| **Highlights** | An optional selected-base underline, in the menu beside Hover, and clip bands, under Display, More. |
| **Structural variants** | An SV caller's VCF, Esvee, GRIDSS or Manta, as events: in a track, in a table, and opened across the split when their ends are far apart. |
| **Junction evidence** | Reads grouped by what they say of a junction: split either way, gapped across it, discordant, spanning it. |
| **Fusions** | Isofox fusions in a table that sorts and filters, opened across the split, and fusions made up by hand to ask the BAMs about. |
| **Tracks** | Any TSV, CSV or BED of places on the genome laid out as a track by picking its columns, with a BAM open or none. |
| **Realign** | Ask bwa-mem2, bwa or minimap2 where a read, or just its clipped end, belongs; or run a read and its mate through BWA alone, as the DNA pipeline does, or BWA + TARS, as the RNA pipeline does. |
| **Bases side by side** | Right-click a read, Select Bases, drag across it, and lay those bases on the reference anywhere, say a clipped end on the other side of a fusion: mismatches outlined, matches counted. |
| **Filters and rules** | Filter by MAPQ, flags and insert size, and colour reads by any tag value or range, by insert size or by pair orientation. |
| **Export and slices** | Write a read subset as BAM+BAI or TSV, with the equivalent samtools command, or slice regions out of a remote BAM. |
| **Screenshots** | One click, with sample names, paths and read names blacked out as best REX can, so worth a look before sharing; right-click the camera, or hold ⌥, for one without. |
| **Annotation** | Ensembl gene models, each gene's MANE Select transcript with its MANE Plus Clinical one on a line below, IMGT's VDJ genes added from a right click, driver genes marked, and a VCF track. |
| **Sashimi** | The Coverage panel draws the spliced reads in view: their coverage, and each junction as an arc labelled with its reads, filtered by count and strand. |
| **Gene cards** | Click a gene for its IDs, cytoband and exons, and for where you clicked: exon or intron, c. and p. positions, codon and amino acid. |
| **Tabs** | Up to nine in REX's one window, each with its own BAMs of one genome build at its own locus: ⌥1 to ⌥9 go to one, ⌘W closes it. |
| **Sessions** | Every tab, its files, place, tracks and settings, saved as a session and opened again, here or on another Mac: File, Save Session, ⌘S. |
| **Keybindings** | Any menu command's key changed, or taken away, in Keybindings after Settings in the REX menu; ⌘L puts the keyboard in the region box. |

## What it does not do

| | |
|---|---|
| **Genomes** | Human 37 and 38 only, inferred from the header, one to a tab. No genome registry. |
| **Remote files** | Region queries only. Read name search, export and realignment need a local copy. |
| **CRAM export** | A CRAM subset is written as BAM, so it travels without its reference. |
| **Other tracks** | No BigWig, BigBed or TDF. |
| **VCF depth** | Positions, types and filter status, and SV events. No genotypes or sample fields. |
| **Editing** | Read only. It never writes to the file you opened. |
| **Whole genome views** | No karyotype or chromosome ideogram. |
| **Distribution** | Internal and arm64: a release on this repository, or built from source. |

## What's new, October 2026

- **REX reads BAMs with its own engine, and draws off the main thread.** The
  same reads, byte for byte, checked on a 70 GB BAM, drawn on every core. A
  seeded session of 196 jumps, pans and zooms shows every view whole in 9.6 s
  against the last PROD's 320 s, 33 times faster, and a 150 kb view that took
  PROD 7 seconds shows in about 0.15 s, without holding the app.
  [Below](#rexs-own-engine).
- **Nothing is written beside a BAM.** Read name indexes now live in
  `~/Library/Application Support/REX/Name Indexes`; Settings shows their size
  and deletes them.
- **Downsampling, if wanted.** The Filter panel can thin reads as IGV does, at
  most 100 starting in each 50 bases, always the same ones, with every thinned
  stretch marked and coverage still counting every read. Off by default.
- **Names and the middle.** Each BAM's tracks carry its whole name on the
  left, the column widening to fit, and the ruler names the base at the
  middle of the view.
- **A health square, top right.** Green when REX is idle and answering at once,
  orange while it works or just after it was held up, red when something
  failed. Hover for why, click for the problems.
- **Frames a second, beside it.** While the view moves or reads land, the
  frames REX drew over the last second; a dash while nothing moves.
- **A bucket's ping.** The log line of a read from a bucket or URL, and of a
  remote BAM's open, ends with how soon its host answers: a bare request to
  the host, timed to the first byte back on an open connection, with no
  object, signature or token sent.

## REX's own engine

REX reads local BAMs with its own engine rather than htslib's iterator, and
draws them off the main thread, so a zoomed-out view never holds up the app.

- **The same reads, byte for byte.** It plans from the BAI, walks the chunks
  and decodes each record exactly as htslib does. `rex truthset <bam> --full`
  holds it to htslib on any BAM: on the 70 GB GIAB BAM, 200,000 query plans,
  80 million records in 20,000 regions, 3,600 windows built PROD's way and six
  others, and all 760 million records in the file, every one identical.
- **The same picture.** Reads are drawn in the background, a band of rows to
  a core, and shown when done. Tour checks draw every view the old way and the
  new way, byte for byte identical, across colour schemes, bases, pairs,
  groups and selections, and hold the bands to the view drawing itself: a
  pixel at a shape's edge may come out one shade apart, never more, and no
  read moves or changes colour.
- **Faster.** Against the last PROD, on the GIAB BAM: a seeded session shows
  every view whole 33 times sooner, 9.6 s against 320 s, and holds the app 61
  times less; its fetches alone take 3.6 times less time. A 100 kb view of
  50,000 reads, which held the app for 3 seconds, is drawn in 22 ms off the
  main thread.
- **It shares the Mac.** It reads with 12 threads, never more than the cores
  less two; the bolt chip in the status bar gives it every core.

CRAM, remote files and CSI indexes are still read by htslib, and
`REX_ENGINE=htslib` reads everything as REX used to. See
[`docs/native-engine.md`](docs/native-engine.md) for the design and every
measurement.

## Command line

The app opens a BAM at a place, as IGV's command line does, for a terminal or
a script. It hands the view to REX, running or not, which opens it in a tab of
its own, and returns at once. A tab showing those BAMs, and no others, goes to
the place instead, without opening them again. Positions count from 1.

```bash
REX=/Applications/REX.app/Contents/MacOS/REX
$REX view tumour.bam normal.bam chr17:7,668,000-7,688,000
$REX view tumour.bam chr17:7675088 --sort base --shade-by mapq --mapq 1
$REX view tumour.bam TP53 --rule "mapq < 20 | orange" --group clips
$REX view -g hg38 -l chr17:7675038-7675138 -i tumour.bai tumour.bam   # as igv.sh
$REX view --help                 # every option
```

```python
subprocess.run(["/Applications/REX.app/Contents/MacOS/REX", "view", "tumour.bam",
                "chr17:7675088", "--sort", "base"], check=True)
```

`--sort base` at a position sorts on that base and pins a line there.
`--sort` also takes start, strand, clip, orientation, junction, mapq, insert
or a tag, as `tag:HP`; `--line`, `--group`, `--colour-by`, `--shade-by`, `--mapq`,
`--rule`, `--duplicates` and `--pairs` set the rest. Each changes only what it
names, in every tab, so a filter set in REX holds from one call to the next.

igv.sh's arguments work as they are. `-l` gives the locus, `-i` each file's
index in turn where it is not beside the file, and files and indexes can be
named with commas, as `a.bam,b.bam`. `-g hg38` or `hg19`, or GRCh38, 38,
GRCh37, b37 or 37, names the build: REX still picks the reference the reads'
contigs match, and Problems says so when they are on the other. `-g` with a
FASTA, its `.fai` beside it, makes that the reference. A signed URL is
refused, a file's or an index's: the view is handed over in a file, and its
signature is a credential.

The `rex` harness, built beside the app, is for working on REX:

```bash
rex refs      <bam>              # reference sequences
rex count     <bam> [region]     # matches samtools view -c
rex nameindex <bam>              # build the read name index, in REX's own folder
rex lookup    <bam> <readname>   # resolve a read to its alignments
rex bench     <dir>              # validate the test bench
rex selftest  <bam>              # invariant checks, no test framework
rex truthset  <bam> [--full]     # the native engine held to htslib
rex session1  <bam> [--seed S] [--tour file]   # time a person-like session; or write it as an app tour
```

The app builds the read name index itself in the background when a BAM is
opened, into `~/Library/Application Support/REX/Name Indexes`, never beside the
BAM; Settings shows how much they take, and deletes them. Without one, read
search only sees the current window.

## Where REX looks for data

REX carries Ensembl's genes for 37 and 38, each with its canonical transcript,
and the driver panel, from common-resources-public as `build.sh` found it. On
38 it carries each gene's MANE transcripts too, by NCBI's list in `Resources`,
which `tools/mane.sh` makes, and for both builds IMGT's IG and TR genes, from
CIDER's table in hmftools.

Nothing is hardcoded to one machine. Set a resource root once in Settings, or
point at each file directly. Environment variables override both:

| Variable | What |
|---|---|
| `REX_RESOURCE_ROOT` | Folder the conventional subdirectories hang off |
| `REX_REFERENCE` | Reference FASTA, needs a `.fai` beside it |
| `REX_ENSEMBL_DIR` | An `ensembl_data_cache` folder |
| `REX_DRIVER_PANEL` | A `DriverGenePanel` TSV |

## Privacy

No telemetry, ever. The only outbound traffic is a range request to a URL you
opened, and, when you ask for updates, GitHub asked for its newest release of
REX, with your own gh login. With another app in front, REX watches for
pinches, and nothing else, so one over its reads still zooms them. A signed URL is treated as a credential: never saved, never logged, shown
as host and object name only. A `gs://` path opens with your own gcloud login
(`gcloud auth login` once): REX asks gcloud for a token every few minutes and
hands it only to that bucket's host, from a file private to the running app
that is deleted when it quits. Tokens are never logged. Read name indexes are
kept in REX's own folder in your Library, private to your account; nothing is
ever written beside a BAM. A session names the files open and where, never a
signed URL.

## Building

Command Line Tools are enough to build, run and `swift test`; the test framework
is fetched as a package rather than taken from Xcode.

The app is built with the newest SDK installed, for the oldest macOS it
supports, and so is everything it bundles. Homebrew's own htslib and aligners
only run on the macOS they were built on, so `tools/build_deps.sh` builds pinned
releases of them for that oldest macOS, once, into `~/Library/Caches/REX/deps`.
The first `./build.sh` takes a few minutes over it. Homebrew's htslib is still
what `swift test` and the `rex` CLI link against.

A release updates itself from GitHub when asked: **Install Latest** in
Settings, Updates, finds the newest release with your own `gh` login
(`brew install gh`, then `gh auth login` once) and, when it is newer, fetches
it, checks it against GitHub's SHA-256 and its own signature, puts it in place
of the copy running, which is kept in `~/Library/Caches/REX/Updates/previous`,
and opens REX again with its tabs. **Check for Updates…** in the REX menu asks
before it installs. Releases are signed ad hoc and not notarised, so an update
installed this way is not checked by Gatekeeper. A development or PROD build is
updated from its source.

A REX PROD built with an update feed (`REX_UPDATE_FEED`, `REX_UPDATE_KEY`)
updates itself through [Sparkle](https://sparkle-project.org) instead: it asks once
whether to check automatically, and **Check for Updates…** in the REX menu
checks now. An update installs only when its signature matches the key the
app was built with. `tools/publish_update.sh`, run by a person after
`tools/release_prod.sh`, signs a release and writes the feed to upload.

`tools/make_test_bench.sh` builds twelve test scenarios against the real V38
reference. Read sequence is taken from the reference itself, so any mismatch
that is not deliberately seeded is a rendering bug. Read names are synthetic.

```bash
export REX_REFERENCE=/path/to/reference.fasta
./tools/make_test_bench.sh
.build/release/rex bench test_data/bench
```

See [`FUNCTIONAL_SPEC.md`](FUNCTIONAL_SPEC.md) for scope and sequencing.

Request flame graphs and repeatable performance checks: [benchmark guide](docs/performance.md).

## References and realignment

REX searches only configured reference paths and folders you choose. It does not search Documents automatically. References and aligner profiles are separate choices. A profile stores an aligner, parameters and reporting settings, shared by read and library realignment. BWA + TARS requires bwa-mem2.

Build Index stores aligner indexes in `~/Library/Application Support/REX/Alignment Indexes`, leaving the reference and its existing indexes untouched. Index checks follow symlinks.

## Clipping and unmapped mates

Clips includes soft and hard clipping. Hard-clipped bases are absent from the BAM and cannot be displayed. A double end mark indicates hard clipping or hidden clipped bases. Band only remains visible when clip highlighting is off.

Show unmapped mates, in the Filter panel and off to start with, draws the unmapped half of a half-mapped pair as a grey dashed bar where it was placed, its mate's position, in a row of its own, and shows it in the Read pane with its base calls; its bases are never laid against the reference. Copy Mate Sequence, on the card and in the Mate row, copies the bases as sequenced, reverse complemented back when the mate's 0x10 is set; its menu copies them as stored, or as FASTA or FASTQ as samtools writes them. A mate not placed beside its read is looked for through the first 2,000,000 unplaced records at most, and the pane says when it is not found. Selection, or Collect Everything in View for up to 2,000 reads, can collect unmapped mates into a reference-free sequence stack with offset and reverse-complement controls; Copy All as FASTA copies every mate in it. This does not assemble or align the sequences automatically.
