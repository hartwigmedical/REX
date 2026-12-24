# Development measurements

Local macOS arm64 (6 performance and 12 efficiency cores), release engine. Synthetic BAMs, and the public GIAB HG002 BAM where named. Timings depend on the machine and cache state; they cannot be deterministic.

## Engine and transport

Deep fixture (`create-fixture.py --pairs 10000 --span 2000`), seed 104729, five regions, 20 iterations, a page of 240 rows, mismatches marked against the fixture's FASTA. Medians across the five regions.

| Transport | Native fetch, rebuild | Full request, rebuild | Full request, cached | Response |
|---|---:|---:|---:|---:|
| JSON (before) | 0.906 ms | 12.96 ms | 11.39 ms | 831 KB |
| Binary columns | 0.7–1.5 ms | 4.1–5.6 ms | 1.6–2.0 ms | 333–454 KB |

The JSON replies held every base of every read and were parsed and serialised again in Node; the binary reply holds only the bases that are drawn and passes through Node unread.

GIAB HG002 at chr17:7725000, one view's window including its margins, all rows, bases marked against a local V38 FASTA; medians of ten, in two rounds, each engine first in one (2026-12-24). "Before" is REX Web as it stood at desktop v0.5.1.

| View | Window | Reads | Read | New window, before | New window, now | Asked again, before | Asked again, now | Bytes |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 200 bp | 4.2 kb | 990 | 0.2 ms | 1.2–1.3 ms | 1.1 ms | 0.9 ms | 0.8 ms | 0.11 MB |
| 20 kb | 60 kb | 13,164 | 1.1–1.3 ms | 6.8–7.1 ms | 4.0–4.1 ms | 3.3–4.1 ms | 2.0–2.1 ms | 1.23 MB |
| 150 kb | 250 kb | 55,469 | 2.9–3.0 ms | 27–28 ms | 14 ms | 16 ms | 6.7–6.9 ms | 5.15 MB |

"Read" is the engine's own fetch, now; the rest is keeping rows stable across windows (`WebReadLayout`, 4.4 ms of the 250 kb window's 14, from 6.5) and writing the columns (4.7 ms, from 14). Counting every call for the coverage colours runs beside them on other cores.

Through the page's server, 250 kb windows round trip in 17.8 ms, from 31.0 (`npm run benchmark`, five windows round chr17:7600001-7850000, a page of 240 rows). Desktop v0.5.2's engine alone brought that to 29.1 ms. Most of the rest is the writing: for each read it had retained the window's arrays and the reference, one count for every core to contend for. Without that it goes nearly as many times faster as it has cores, up to eight: 33 ms on one, 17 on two, 8.4 on four, 4.7 on eight, 3.7 on sixteen.

In the browser, at 149 kb, the widest view that shows reads, the page waits 22 ms for its window, from 36, and has it drawn 66 ms after Enter in the locus box, from 80: medians over eight places in the GIAB BAM, five rounds turn about, in headless Chrome at 1500 × 1000 and 2× scale, the pictures the same to the pixel. What is left is the page's own, as it was: a frame to wait for at each end, taking in the reply, and a draw of 9 ms.

## Drawing and movement

Headless Chrome, 1440 × 900 at 2× scale, a 30x synthetic BAM over 1 Mb of chr17 (real V38 sequence, fabricated reads), reference from a local copy. A frame is the main thread's work for every canvas in it; Chrome rasterises on its own threads. The fetch times are from before the writing above was made faster.

| View | Frame while panning, median | p95 | Fetches during a 1,080-pixel swipe |
|---|---:|---:|---:|
| 10 kb | 1.7–2.3 ms | 2.5–3.2 ms | 0 |
| 30 kb | 3.0 ms | 4.2–4.6 ms | 1 (30–32 ms) |
| 100 kb | 5.3–5.8 ms | 6.2–6.5 ms | 1 (36 ms) |
| 150 kb | 6.9–7.0 ms | 7.4–7.7 ms | 2 (47–49 ms) |

Pinch zoom at 10 kb: 1.5–1.7 ms a frame; dragging: 0.7 ms a frame. Medians vary by about 10% from run to run. A fetch never holds a frame: the last window stays on screen, moved, until the next one lands. Measured after the desktop's panels were ported: each mark's colours are now worked out once a frame per shade, which more than paid for the focus, verdict and insertion-column checks each read now passes; 10 kb frames carry the gene and track rows' drawing.

Desktop REX draws a view in bands of rows across cores and shows the last picture moved while the next is drawn. Its published band times on the GIAB BAM (docs/native-engine.md): 10 kb 1.6 ms, 30 kb 3.6 ms, 100 kb 22 ms, 150 kb 105 ms. These are different BAMs and machines; the comparison is of order, not a parity claim.

Each Path2D closePath call in Chrome is slower the more pieces the path holds, which made a 150 kb frame take a second; read tips are left open, as a fill closes them.

## Reproduce

```sh
python3 WebUI/tests/create-fixture.py /private/tmp/rex-webui-deep-fixture --pairs 10000 --span 2000
cd WebUI
REX_WEB_REFERENCE=/private/tmp/rex-webui-deep-fixture/synthetic.fa npm run benchmark -- --bam /private/tmp/rex-webui-deep-fixture/synthetic.bam --locus chr1:1001-4000 --out /private/tmp/rex-web-deep.json --engine ../.build/release/rex --iterations 20
```

Browser frame times come from `window.rex.timings()`, the same entries Settings → Save Browser Timings writes.
