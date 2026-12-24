# REX web UI

TypeScript UI, Canvas reads, and desktop REX's own native GBCore engine. Requires macOS, or Linux for a shared server, with Node 22+, Swift, htslib and libdeflate. This is a prototype; it does not yet replace desktop REX.

## Run

From the repository root:

```sh
swift build -c release --product rex
cd WebUI
npm ci
npm run build
npm start
```

The server prints its address with a token, for example `http://127.0.0.1:5173/?token=…`. Open that address: the page keeps the token for that tab and origin, port included, sends it with each request, and takes it out of the address bar. The page alone, without the token, gets no access to the engine, so another user of the machine cannot read files through it, and a second server on another port neither replaces the token nor receives it. A new tab needs the printed address again. Copies of files chosen in the browser are removed when the server stops. For a debug build:

```sh
node server.mjs --engine ../.build/debug/rex
```

Use a file path to open a large local BAM without copying it. The engine finds an adjacent `.bam.bai`, `.bai`, `.bam.csi` or `.csi`. For browser file selection, select the BAM and index together, or choose a folder and then the BAM. Only the chosen alignment and matching index are copied. A browser cannot read adjacent files that were not selected. Copies are temporary and disappear when the server stops; reopen those files after restarting.

## Package

`tools/package_web.sh <version> <folder>` packs REX Web for a Mac with Node 22 or later and nothing else, Apple silicon and macOS 13 or later: the engine built against htslib for macOS 13, its libraries and the aligners beside it, the page, its server and `start.sh`, zipped as `REX-Web.zip`. It is built from a commit alone. Unzipped, `./start.sh` prints the address to open.

## Reference

For this first version the reference is fixed: HMF's GRCh38 at the address SETUP.md downloads it from, with its index at a separate address. A BAM whose contigs agree with it by length, named `chr1` or `1`, reads its bases and mismatches from it; any other GRCh37 or GRCh38 BAM reads them from HMF's reference of its own build, at the same host, and a BAM that agrees with neither shows reads without bases. Only the intervals in view are read, in 256 kb blocks kept by the engine, so panning about a locus reads it once. Streaming sends the byte ranges read, and so the loci viewed, to that host.

`REX_WEB_REFERENCE` (and `REX_WEB_REFERENCE_INDEX` when the index is not beside it) puts a copy elsewhere in its place, which is faster and works offline. Started with `--custom-genomes` (or `REX_WEB_CUSTOM_GENOMES=1`), the server lets Load Genome (⇧⌘G) put a FASTA of the person's own, with its `.fai` beside it, in place of the reference, as desktop REX's Load Genome does; without it the command says the reference is fixed. A CRAM decodes with the reference only when it is such a copy with its index beside it; htslib does not find a separately located index for CRAM decoding.

## Movement

As desktop REX: the view is fetched with a margin of its own width, between 2 and 50 kb, either side, and a pan or zoom inside that draws without asking the engine; leaving it fetches the next window while the last one stays on screen. Reads show below 150 kb. Rows hold still: a read keeps its row across pans, zooms and refetches, and new reads take free spans; changing a filter or sort repacks, as does showing or hiding Clips under a sort by base.

Zoomed out past the reads already read, those show at once at the new scale, blank beyond them, and the view is read once: 150 ms after a pinch, the wheel or a drag along the toolbar's zoom last moves, when Safari says a pinch's fingers lift or the zoom is let go, and at once for a button or a key. A newer read of a view stops the one under way: the page aborts its request, and the server takes it from the queue or writes the engine a stop line, which the engine reads on a thread of its own while it reads the BAM. The Stop on the loading card, or Escape, does the same, and the view goes back to the last it showed with every read in it.

A sideways swipe or Shift + wheel pans, carrying part bases from one event to the next; a gesture keeps the way it set off in. Up and down scrolls the reads, or zooms when the status bar says Wheel zooms; ⌘ held does the other. Pinch zooms about the base under the fingers, to no narrower than 40 bases. The toolbar's zoom, at its right, zooms out and in with its buttons and to any width along its track, from the whole chromosome to 40 bp, its knob saying the view's width; on a window too narrow for the track, its buttons stay. A drag pans once it has moved 3 points; shorter, it is a click. ⌘O, ⇧⌘O, ⌥⌘O, ⌘L, ⌘[, ⌘], ⌘=, ⌘-, ⌘S, ⇧⌘K and ⇧⌘D do what they do on the desktop, where the browser lets a page have them.

## Engine and transport

`rex web-engine` reads one JSON request a line and writes a JSON header line and a payload for each reply. A line `{"method": "stop", "target": id}`, under an id of its own, stops that request if it is under way, which then answers the error `Stopped`; the stop line itself gets no reply. A window's payload is binary columns (`Sources/rex/WebWindowEncoder.swift` documents the layout): reads, segments, the bases to draw on each read, coverage and the reference across the window. The engine works out which bases differ from the reference, in aligned blocks and in soft clips as Inside a clip says, so no base string crosses to the browser. The server passes payloads through without parsing them and the browser reads the columns in place.

## macOS wrapper

```sh
swift build --product REXWebApp
.build/debug/REXWebApp --root "$PWD"
```

The development wrapper needs Node installed and the release `rex` engine built, or `REX_ENGINE` set to another engine binary. It asks the server for port 5174, so the page keeps one origin and its saved settings, and takes another port when that one is in use. File → Open Alignment opens paths directly; File → Open Terminal, the page's own Open Terminal or Shift pressed twice docks desktop REX's terminal under the tabs, the login shell in a folder chosen once (the page can ask for it to be shown, never what it runs); the page's file pickers, prompts, confirmations and downloads (sessions, screenshots, timings) go through native panels. New Tab (⌘T, or the page's own New Tab) opens a tab in the window's macOS tab bar, Close Tab is ⌘W, Close Window ⇧⌘W and ⌥1–9 go to a tab, as in desktop REX. `REXWebApp --check` works those, the page's confirm, prompt and alert, and the terminal, in a window behind the person's own with a throwaway web store, and prints what each did as JSON. UI code is shared with Safari/Chrome. Packaging Node, engines, resources, signing and updating remain future work.

## Shared server

`--hosted` serves many people from one machine with no login. That holds because the server grants nobody anything:
each person's session has engines of its own, which read buckets only with the Google access token that person gives
in Settings, Google Cloud, https addresses only from Google's storage hosts, and the server's own disk only under the
folders given with `--allow`, for shared resources such as a reference, never patient data.

```sh
REX_ENGINE=$PWD/../.build/release/rex REX_WEB_REFERENCE=/data/reference/GRCh38.fa \
  node server.mjs --hosted --bind 0.0.0.0 --port 5173 \
  --allowed-host rex.example.internal --allow /data/reference
```

- Put https in front of it: people paste their tokens into the page.
- A session is an unguessable token the page asks for and keeps per tab. Its engines use every core unless
  `--engine-threads` says otherwise; its folder holds its exports, each downloaded once and then deleted, and its
  read-name indexes. It ends after `--idle-minutes` (30) without a request, with its engines, token and folder; at most
  `--max-sessions` (40) are open at once.
- Refused: uploads, paths outside `--allow`, http addresses and https outside the storage hosts (`REX_WEB_URL_HOSTS`
  changes them), choosing programs or resource folders, Show in Finder, building aligner indexes and update checks.
- The server's own credentials (`GOOGLE_APPLICATION_CREDENTIALS`, `CLOUDSDK_*`, `GCS_OAUTH_TOKEN`) are kept from its
  engines, which never run gcloud. The VM's own service account should hold no storage roles all the same.
- A requester-pays bucket's reads are billed, with the person's token, to the project they name under Settings, Google
  Cloud, Billing, as desktop REX bills them. With none, Cloud Storage refuses its reads, and REX says to name one.
- Measured on an 18-core Mac with the public GIAB HG002 BAM, 20 people panning at once: a 20 kb window of about 5,000
  reads in 38 ms at the median and 51 ms at p95, about 150 MB an engine. Buckets add their network time.
- On Linux it runs from the image `Dockerfile` builds; `deploy/` holds the VM's settings, unit, https front and the
  scripts that build the image and create the VM. `deploy/README.md` has the steps beside another app on its VM.

## Links

Another page can open REX Web at a place: this page's address with `#view=` and a REX session of one tab, its JSON in
base64url. One that compares two runs writes one for a difference, its OLD and NEW BAMs at the variant:

```json
{"version": 1, "tabs": [{"bams": [{"path": "gs://bucket/old-run/sample/sample.bam", "label": "OLD"},
                                  {"path": "gs://bucket/new-run/sample/sample.bam", "label": "NEW"}],
                         "locus": {"contig": "chr7", "start": 140753235, "end": 140753436},
                         "markers": [{"contig": "chr7", "position": 140753335}]}]}
```

- `bams` are gs:// objects only, each with an optional `index` named apart and a `label` that names its track in place
  of the file name. `locus` is where the view stands and `compare` a split's other half, counted from 0 with the end
  left out, as a .rexsession counts; `markers` pin lines on bases. Nothing else a session holds is taken from a link.
- `compar` names the COMPAR row a link came from: `category`, `mismatchType`, `key`, an optional `gene`, and
  `fields`, each `{name, old, new, differs}`, as plain text. Its card heads the Read panel, which opens on arrival, with
  OLD and NEW side by side and the fields COMPAR finds different in the warning colour; a field without `differs`
  differs when its OLD and NEW read differently. The card stays while the link's BAMs are open.
- A link with one line sorts its reads by the base on it, as Sort by Base Here does, so the reads with the variant
  are on top.
- The first link in a tab lists what it opens, and on a shared server asks for the Google token its session does not
  have yet; later ones open at once. A link naming the BAMs already open only moves the view, so stepping from one
  difference to the next reopens nothing.
- Open links in one named tab, `<a href="https://rex.example.org/#view=…" target="rex">`, so each reaches the same
  page, session and token rather than a new tab.
- In Python: `base64.urlsafe_b64encode(json.dumps(session).encode()).decode().rstrip("=")`.

## Regression and performance checks

```sh
python3 WebUI/tests/create-fixture.py /private/tmp/rex-web-fixture
cd WebUI
REX_WEB_FIXTURE=/private/tmp/rex-web-fixture/synthetic.bam REX_ENGINE=../.build/release/rex npm test
REX_WEB_REFERENCE=/private/tmp/rex-web-fixture/synthetic.fa npm run benchmark -- --bam /private/tmp/rex-web-fixture/synthetic.bam --locus chr1:1001-4000 --out /private/tmp/rex-web-baseline.json --engine ../.build/release/rex
```

The generator requires samtools. The engine tests lock the reference to the fixture's own FASTA, so they never reach the network. They check window counts against samtools, repeatable columns, read identity, sort and group titles, the reference choice, every marked base against mismatches worked out independently from `samtools view` and the FASTA, and stable rows across zooms, pans and row pages. Request IDs and timing values are not compared. Baseline checks fail on output changes, or median timing increases above both the relative threshold (20%) and absolute threshold (2 ms), configurable with `--tolerance` and `--minimum-ms`.

The benchmark produces JSON results, `.native.speedscope.json` for native request flame graphs, and `.transport.trace.json` for transport timings. Settings → Record Next Request saves a native flame graph; Save Browser Timings includes Canvas work. Measurements: [BENCHMARKS.md](BENCHMARKS.md).

## Current coverage

The web version has desktop REX's views and panels: reads, coverage, reference, genes and variant and table tracks in one view or a split; the Read, Filter, Display, Fusions, Structural variants, Tracks, Coverage, Selection, Realign, Export and Settings panels, the colours under Display's More, and the desktop's parked Trace, Multimap, Homology and Aggregate behind Settings → Parked panels; sessions in the desktop's `.rexsession` format; keybindings; Select Bases; Insertions opened out; Hover's card at the pointer and the pointer's settings in its menu; Shade by on its strip of the MAPQs in view; one look in every tab of the same server; the Light, Dark and Matrix themes; Load Genome where the server allows it; Check for Updates where the server names a release feed (`REX_UPDATE_FEED` or `--update-feed`); and, in the macOS wrapper, the docked terminal. Each does what the desktop's does, as `FUNCTIONAL_SPEC.md` at the repository root describes.

Not built, by decision: a terminal in a plain browser, which would put a shell behind the page's HTTP API; the terminal is the wrapper's. Tabs are the browser's own, or in the macOS wrapper the window's tab bar: New Tab opens another on the same server. A Windows engine build, browser-only WebAssembly, and packing Node, the engines and resources into the macOS wrapper are not done.
