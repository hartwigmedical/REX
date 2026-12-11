# How it works

Each feature, shown on GIAB HG002. The pointer and captions show what to click
or type; everything else is exactly what REX draws. The GIFs are made by REX
itself from the scripts in [`tools/tour`](tools/tour), so after an interface
change they are regenerated rather than left to go stale:

```bash
./build.sh && tools/tour/record.sh
```

## Open and navigate

![Open and navigate](docs/how-it-works/01-open-and-navigate.gif)

A BAM opens on its first mapped read. One box takes a gene or a region.

## Zoom and pan

![Zoom and pan](docs/how-it-works/02-zoom-and-pan.gif)

Zoom keeps the base under the centre in place, reads keep their rows while
panning, and dragging across the ruler zooms to that range.

## Bases and soft clips

![Bases and soft clips](docs/how-it-works/03-bases-and-soft-clips.gif)

A soft clip shows as its sequence, its mismatches only, or a band. Every base
of every read can be shown too.

## Colour schemes

![Colour schemes](docs/how-it-works/04-colour-schemes.gif)

Strand, pair orientation, insert size and mapping quality, as IGV colours them,
then mates drawn on one row.

## Find a read

![Find a read](docs/how-it-works/05-find-a-read.gif)

A read name jumps to the read and pins it to the top with its mate. The read
pane shows the mate's own record, not just its position.

## Select and isolate

![Select and isolate](docs/how-it-works/06-select-and-isolate.gif)

Command click collects reads, one record at a time; with With mates and
supplementaries on, in the Selection panel, a pair lights up together.
Isolate greys out everything else.

## Multimappers and ghost reads

Parked on 2026-09-30: the multimap panel is out of the app for now, so this is
how it worked.

![Multimappers and ghost reads](docs/how-it-works/07-multimap-and-ghost-reads.gif)

The multimap panel lists every place a read could sit. Clicking one draws the
read there as a dotted ghost, in a row of its own, because it is not in the file.

## Two loci side by side

![Two loci side by side](docs/how-it-works/08-two-loci-side-by-side.gif)

A discordant pair: the read on chr1 and its mate on chr18, on one screen.

## Realign with bwa-mem2

![Realign with bwa-mem2](docs/how-it-works/09-realign-with-bwa-mem2.gif)

Realigning an ambiguous read lists everywhere it fits, in IGV's BLAT columns.

## Coverage

![Coverage](docs/how-it-works/10-coverage.gif)

Reads on every chromosome, counted from the index without decoding a record.

## Colour rules

![Colour rules](docs/how-it-works/11-colour-rules.gif)

A rule is two expressions: which reads it applies to, and what colour each gets.
Here MAPQ 0 is grey and NM is shaded from 2 upwards.

## Reference and tracks

![Reference and tracks](docs/how-it-works/12-reference-and-tracks.gif)

The reference flips to the other strand, tracks resize, and there is a dark
theme.
