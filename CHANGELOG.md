# REX changelog

What each released tag changed, newest first. At each release, the issues closed since the last
one become that tag's release notes and its section here. Work not yet released is in the
repository's issues and on master.

## v0.5.3 (2026-12-24)

### Functional

- The log no longer names files, reads or places; the Problems panel still does
- Everything in view exports without the reads Filter hides
- Expressions compare a text tag as text, as `samtools view -e` does
- A gVCF's stretches with no variant are not drawn

### Feature

- REX Web, a prototype, shows REX's reads and panels in a browser; see `WebUI/README.md`

### Improvement

- VCFs are read whole, past 200,000 records, with every ALT shown
- The Realign panel says when it sends the first 2,000 reads of more
- Loading a reference no longer holds the window for a remote CRAM

### Bug

- An export could replace a BAM open in another tab
- An export to a full disk said it was written
- A redacted screenshot could leave a sample ID readable
- Export's samtools command showed a signed URL whole
- `:` or `,` in the SV or Fusions search ended REX
- A huge number in a rule or tag, an odd VCF field, a damaged IGV session, a wrong CIGAR colour in the settings file or a very deep view ended REX
- Every VCF call showed as PASS, and indels with the wrong length
- VCF cards showed REX's own key for the ID
- SV VCFs lost events and ends, listed CNVs as deletions and small calls as breakends
- Slices and exports could leave out one of a read's alignments
- Coverage could show another gene's exons
- Two BAMs with one file name were taken for one
- A realignment, a right-click or a click could go to another read or alignment
- Also in left out alignments that start together
- Read names were looked for in the first BAM only, and an unreadable BAM ended the search
- A new tab could show no reads
- An unaligned read was said not to be in the BAM
- A replaced BAM could be read by its old index, depths or read-name index
- Reload could keep a stuck reader, and Close Other Tabs the closed tabs' files
- Reference bases that failed to load were said to be on their way
- Some positions counted from 1 with Count from at 0
- Realignment hits across an intron showed too few mismatches
- Tags with an empty value were left out of the Read pane and the table export
- A click on a read that could not be read again said nothing

### Nice to have

- Switching off With mates says how many reads it drops
- Zoom In, Zoom Out and Split in the View menu work with no BAM open
- A mistyped colour in a colour rule is told how to name one
- A copied BWA result names the aligner that ran
- Driver genes with lower case letters are offered first
- Coverage's last axis label sits right at larger interface sizes
- Panels make their copy text only when it is copied
- `rex aligners` takes the folders to look in
- The checks of `rex selftest` and `swift test` can all fail
- Every file REX writes is checked against the BAMs open, and saved sessions stay out of the repository

## v0.5.2 (2026-12-23)

### Functional

- `rex perf` replaces eight timing commands, such as benchmark, speed and zoombench

### Improvement

- Views with many reads load a quarter to a third faster, every read still shown

### Bug

- Sort by Base Here ignored soft-clipped bases
- Hover and click found clipped bases away from their drawing, or while Clips was Hidden

## v0.5.1 (2026-12-16)

### Functional

- Requests and fixes for REX are tracked in GitHub issues

### Improvement

- Deep views, and large BED and VCF tracks, draw faster
- With no BAM to set the build, REX uses the FASTA chosen last, not GRCh38's
- A reference mismatch warning names the FASTA, and any contig whose length differs

### Bug

- A requester-pays BAM kept failing after Billing was set, until REX restarted
- Check for Updates and Install Latest needed gh, though the repository is public
- An IGV session with one locus, opened into a split tab, kept the split
- SETUP.md, the install steps and the manual said the repository was private

### Nice to have

- The README GIF holds on REX for 3 s before it starts

## v0.5.0 (2026-12-11)

### Functional

- Requester-pays buckets bill the project in Settings, Google Cloud, Billing, else gcloud's own
- BWA + TARS downloads its index from the DVC buckets named in Settings, Google Cloud, DVC
- Load Genome from URL opens with its box empty and offers no preset genome folders

### Feature

- The Realign card's Min score places short soft clips; Use mate aligns the read with its mate
- An onboarding window shows REX around on first launch; File, Re-run Onboarding shows it again
- A user manual, docs/manual/index.html, also as REX-Manual.pdf
- REX.zip holds the manual and Install REX.pdf beside REX.app

### Improvement

- An empty window shows where to drop files, the three ways to open one, and their keys

### Bug

- Zoomed out, rows had holes, and a shallow stretch beside a deep one looked empty
- Zooming out near a contig's start lost width; the zoom slider's left end now shows the whole contig

### Nice to have

- REX's code and docs no longer name Hartwig's own buckets or projects

## v0.4.11 (2026-12-09)

### Functional

- Realign now uses the pipeline's indexes, downloaded once in Settings → Pipeline indexes
- Reopening an overwritten BAM adds a new track; the old one keeps its reads

### Feature

- Hover's card shows the quality of inserted bases

### Improvement

- Insert size now shows beside MAPQ in the Read pane and Hover's card

### Bug

- Tests failed at Interface sizes other than 100%

## v0.4.10 (2026-11-25)

### Bug

- REX's sessions lost tracks and lines in IGV 2.16; IGV's lost regions and several loci in REX

## v0.4.9 (2026-11-20)

### Feature

- Ultima reads mark each insertion and deletion by its quality, blue at Q0 to red at Q40
- On Ultima reads, Hover's card gives tp and t0 beside Q; quality strips gain a t0 lane

## v0.4.8 (2026-11-20)

### Bug

- BAMs and CRAMs in requester-pays buckets did not open; now billed to a project chosen by the bucket's region
- Older-format IGV sessions, as portals write, did not open; Problems names any file without a path
- Zooming out past 150 kb and back in read every read again, taking up to 40 s

## v0.4.7 (2026-11-18)

### Functional

- Theme is picked in Settings, Interface, not the toolbar; ⌘⇧D still goes round them
- The toolbar's activity tick is gone; the health square still says what is running
- The copy region button sits just left of the region box

### Feature

- A zoom slider at the toolbar's right, its grey knob showing the view's width
- A slow read stops with Stop on its card, or Escape, going back to the last view
- A copy button beside each BAM's name copies its gs://, s3:// or local path
- Every insertion site, a lone read's too, has a mark under the depth histogram's bars

### Improvement

- Region boxes read slips such as chr17;7674001 and chr 17:7674001; read names lose stray spaces

### Bug

- Many reads at once, as a fast zoom out on deep reads made, could hang REX for good
- Zooming out lagged, every step reading to its end; the view is now read once it rests

## v0.4.6 (2026-11-11)

### Functional

- Filter is laid out anew: chips show what hides reads; each kind of read, Split and Mate elsewhere new, has Show, Hide or Only
- Where and colour rules take samtools view -e expressions, such as [NM] > 2; REX's older words still work
- Save Session writes an IGV session .xml, which IGV opens too; a .rexsession still opens

### Feature

- Open Session opens IGV sessions, IGV desktop's .xml and IGV-Web's .json, with their tracks and loci
- s3:// is read wherever gs:// is, with an AWS profile picked in Settings, SSO and private endpoints too
- Filter's Only takes an insert size's upper end, a read length and a motif in IUPAC letters
- Single keys open panels, F Filter, D Display, H Hover, their letters bold; Escape leaves a text box for them
- Keybindings lists the single keys, to give any another key or turn them all off
- A chromosome bar above the ruler shows its bands and the view; click or drag on it to go there
- The depth histogram has dashed lines at round depths, labelled such as 20×

### Improvement

- Coverage shows out to a whole chromosome, estimated from the index
- The (i) by Where and the colour rules lists every word, and the tags of the reads in view
- The Read pane shows Pair, R1 or R2, and Orientation, such as F1R2

### Bug

- A word Where did not know, such as a typo, hid every read without saying so
- Export of Command clicked reads wrote only those still in view
- Codons on a remote reference stalled the window while its bases loaded

### Nice to have

- Colour by Consensus colours Redux's duplex and simplex reads apart
- Hover's card marks the hovered base with an arrow in the base-quality strip
- The status line says a reference is in use once it loads, not Loading

## v0.4.5 (2026-11-05)

### Functional

- Settings' aligner index folder is now only where REX builds indexes; existing ones are picked by their files

### Feature

- Pick an aligner index by any of its files, or its FASTA, in Settings or Align Read
- BWA runs bwa when only a bwa index is there
- Depth under Display, Bases sets the share that colours a depth column, 20% as IGV

### Improvement

- Every wait says what REX is doing: reading reads, placing them in rows, the aligner's index, TARS
- An info button by Strand and Fragment strand shows which colour each read takes

## v0.4.4 (2026-11-04)

### Functional

- BWA and BWA + TARS are separate Read pane buttons; the dialog no longer switches

### Feature

- An aligner index folder, set under Settings, Paths, holds the indexes REX finds and builds
- CIGARs are written in their operations' colours everywhere; Display, More, CIGAR picks the colours
- Colour by and Sort by Fragment strand: both mates take R1's strand
- The insertion cut-off, 2 reads and 5% of the depth, is set under Display, Insertions
- Load Genome from URL offers a second GRCh37 folder

### Improvement

- Settings lists aligner indexes with sizes, and each aligner's index for the reference in use
- The Align Read dialog names the reference, index and sidecar used, and offers Build Index
- The Filter panel counts the reads in view, per kind of read; MAPQ can be typed

### Bug

- BWA + TARS failed on GRCh37 BAMs, finding no contig sidecar or one TARS could not read
- The SV panel's Colour chip and a Realign run changed Colour by in every tab
- In an opened insertion column, Hover's card showed for reads without inserted bases there
- A soft clip ran on through an opened insertion column

## v0.4.3 (2026-10-28)

### Functional

- Shade by keeps a read's hue: MAPQ 0 is the palest shade of the read's own colour
- Duplicates shown are drawn as any read; a colour rule on duplicate marks them
- Colour by None draws every read grey, supplementaries too

### Improvement

- A BAM's line says when mismatches show only zoomed in, over 200,000 reads in view
- The coverage track's tooltip and a gene card name the cut-offs they colour and list by

### Bug

- R2 was drawn a shade lighter than R1, so a pair of one MAPQ looked like two

## v0.4.1 (2026-10-28)

### Feature

- File, Load Genome from URL opens a gs:// or signed-URL reference, remembered for its build, and offers Hartwig's GRCh37 and GRCh38
- The Fusions table and a fusion's card show each end's junction type, as JUNC UP and JUNC DOWN

### Improvement

- Every word REX shows selects and copies; an Unmapped Mates row copies from its right-click menu

### Bug

- ⌘C copied nothing from the Read pane's cards, the SAM line, tables and logs
- Pin read, a read name search and Go to Mate pinned the read only in a split's left half
- Supplementary was greyed out on a read whose mate is split; it now goes to the mate's supplementary
- A supplementary showed an Insert size, and its read's mate as its own
- A fusion's card said Unpin read before its read was pinned
- Text cut short to fit grew over the buttons beside it when clicked; a fusion card's read name now shows whole
- Go To in a popped-out read stepped through the supplementaries of the read in the pane

## v0.4.0 (2026-10-26)

### Functional

- DIS, the Display panel, holds Rows, Colour, Bases and More; Filter keeps which reads show
- Shade by, a menu beside Colour by, fades any colour by MAPQ, or lets low MAPQ stand out
- Filter, sort, colours and drawing hold in every tab; REX view changes only what it names
- Read Pane Follows the Pointer, Depth Counts, Pointer Line and Mark the Selected Base sit beside Hover
- Show unmapped mates is off by default

### Feature

- Shade by's range is set on a strip of the MAPQs in view, each MAPQ its own shade, up to 255
- View, Reload (⌘R) reads the view again when REX is stuck
- The Coverage panel shows one gene in view at a time, with its depth over its span

### Improvement

- Clips is one menu; Height offers IGV's sizes and a one-point stepper

### Bug

- Reverse reads clipped on their left sank to the bottom, and Sort by start put forward reads first
- Clipped bases disappeared when zoomed out over more than 200,000 reads
- A read's point jutted past its end over its clip

### Nice to have

- Hover's card gives the base's place as Location

## v0.3.11 (2026-10-23)

### Functional

- REX view goes to the tab already showing its BAMs, rather than opening them again

### Feature

- REX view takes igv.sh's arguments as they are: -g, -l, -i, and files with commas

## v0.3.10 (2026-10-21)

### Functional

- Colour rules are expressions alone: NM picks reads with the tag, !NM those without; syntax under (i)
- MAPQ 0 reads draw as the palest filled shade, not hollow boxes
- The REX menu has no Services menu, so no Ask Claude

### Feature

- Hover, beside Split, shows the read under the pointer in a card, as IGV's popup does

### Bug

- A pinch drifted and shook the view, and did nothing with another app in front

### Nice to have

- The ruler's lines start under their chips; two short lines mark the centre base
- REX --help shows how to use REX view

## v0.3.9 (2026-10-21)

### Improvement

- Install Latest, in Settings → Updates, finds the newest release and installs it in one click

## v0.3.8 (2026-10-21)

### Functional

- Shade reads by MAPQ is on by default: low MAPQ reads grey and fade, its range set under it
- Zoom In and Zoom Out keep the base under the pointer, or a pinned line, in place

### Feature

- `REX view` opens BAMs at a locus, sorted, coloured and filtered, from a terminal or a script
- Settings → Updates installs the newest release from GitHub and reopens your tabs

### Improvement

- Colour rule conditions read as signs, =, ≠, >, ≥, < and ≤, with > and < new

### Bug

- An unreadable colour rule expression coloured nearly every read, and mismatches never matched; #rrggbb works now
- Typing in a colour rule's box read the whole view again at every character
- ⌘V in the region box replaced what had just been typed

### Nice to have

- The rail lights the panel under the pointer and names it at once

## v0.3.7 (2026-10-21)

### Functional

- Sort by Base Here and Pin a Line Here head the reads' menu; double-click pins nothing
- Double-click does nothing outside text; Even Up and Reset Height are on the dividers' right-click menus

### Improvement

- The SV panel opens at once with a large VCF: 0.13 s, not 0.9 s, for 23,532 SVs
- Panels, cards and sheets share one look, in the theme's colours, Matrix too

### Bug

- With positions from 0, regions typed in the region box, Compare, Slice a BAM or Open URL landed a base off
- Escape did not close Open URL, Saved Locations, Slice a BAM or Align Read
- Return in Saved Locations closed the sheet and lost what was typed
- A strip laid on the reference slid off its bases when a side panel opened or the window resized
- In the Sashimi card, junctions leaving the view ran off the plot and could lose their counts
- At 115% and 130%, the SV and fusion tables, the chromosome chart and cards cut text off
- On macOS 13 the Unmapped Mates window ignored a change of base colours

## v0.3.4 (2026-10-19)

### Functional

- ⌘O opens only BAMs and CRAMs, those without an index greyed out; Open Track, ⌥⌘O, opens the rest
- A paste into the region box replaces its text; Settings, Region box, turns this off
- Unmapped mates open in a window of their own from Selection, not from the rail

### Feature

- Align Sequence aligns pasted bases with bwa-mem2, bwa or minimap2: place, MAPQ, CIGAR and NM
- Arrange unmapped mates by dragging across and up and down; right-click to reverse complement
- Keybindings, in the REX menu, changes any menu command's key
- Go to Region, ⌘L, puts the cursor in the region box
- Sort Again, ⇧⌘R, sorts the rows again where the line is now

### Improvement

- Errors hide signed URLs and name a CRAM's index as .crai

### Bug

- Use .bai cut off a signed URL's signature, so a remote CRAM's index was refused

## v0.3.3 (2026-10-16)

### Features

- New Colours pane with strand/base colours, four saved base palettes, 48 pattern fills and custom image textures.
- Numeric read height (4–40 points), retaining the original 13-point default; interface sizing at 100%, 115% or 130%.
- Independent reference and aligner choices, reusable aligner profiles, and aligner indexes built on request in private REX storage.
- Unmapped mates shown grey beside their mapped mate, with their own row and Read pane card. Collect selected mates or up to 2,000 mates from the current view into a reference-free sequence stack; copy sequences, FASTA or FASTQ.
- Request flame graphs and benchmark baselines; warm window rebuilds measured 17–36% faster.

### Fixes

- Stop automatic searches through home and Documents; search configured and chosen reference folders.
- Find gcloud in PATH and common user SDK locations, with an executable chooser and preserved Python environment.
- Mask screenshot logs, diagnostics, sample labels and read names directly in the captured window, with OCR as a fallback.
- Include visible clips in command-click selection; show hard/hidden clipping at read ends and keep Band only visible without highlighting.
- Replace the hovered-base box with an optional responsive underline and clarify base-quality controls.
- Inspect the exact clicked record; show mate-loading state and ignore stale results. Limit unplaced-tail mate searches and cancel when another read is selected.
- Keep remote Selection rows stable while names load, and validate index symlinks using their target sizes.
- Make the rail arrow expand/collapse panel names, improve sort-by-base ordering and controls, and make MAPQ fading consistent across read bodies, bases and clips.
- Pin/remove cursor lines by double-click; move peak depth out of the middle of the view into the coverage label.

### Validation

- All 269 tests pass; the self-contained macOS app builds successfully.
- Native BAM reads, query plans and windows match htslib, including all 759,595,665 records in the GIAB HG002 file.
- Small and large drawing checks are identical; banded rendering stays within one shade. Unmapped halves, clipping, patterns, interface scaling and numeric-height session restoration are included.

Manual checks remain for authenticated remote requests, full-size aligner index builds and macOS 13. The known limitation for repeated unplaced-tail searches on BAMs with no placed reads remains tracked in #10.

## v0.3.2 (2026-10-14)

### Features

- Open an indexed reference FASTA, VCF/BCF, BED, TSV/CSV table or Isofox fusions without a BAM.
- Navigate and split independent tracks, and save and restore their sessions.
- Track files register their contigs. Reference and VCF contig lengths identify the genome build when available.

### Bugs

- FASTA files opened through the file picker or drag and drop load as references.
- Fusion and structural-variant panels are available before opening a BAM.
- BAM-free sessions restore their saved region, reference and split view.
- Later tracks extend the navigable contig ranges without moving the current view.
- VCF and BED tracks recognise equivalent contig names, including mitochondrial aliases.
- Empty VCF files use their declared contigs and genome build.
- Closing the last BAM leaves remaining annotations navigable.
- Empty tabs stay empty when saved and restored, and show No files in their subtitle.

### Functional

- Split views refresh reference bases and genes without requiring reads.
- Reference-only tabs show the reference's contigs and permit region navigation.
- Fusion breakends open across the split without waiting for BAM support counts.
- Tab titles and file-opening prompts describe independent files and tracks.
- A FASTA still requires its existing .fai index. Existing alignment filters and downsampling behaviour are unchanged.

Validation: all 232 tests pass, including five BAM-free integration tests covering reference
navigation, split views, tables, fusions, VCF contigs and session restoration.

## v0.3.1 (2026-10-13)

Covers v0.3.0 as well, which was tagged but not published.

### Features

- About REX and Copy details show the base release version for development builds.
- The gene track shows MANE Select transcripts and MANE Plus Clinical transcripts on separate rows.
- Expand VDJ Genes adds the IMGT genes used by CIDER.
- Realign offers BWA alone or BWA + TARS.
- Settings lets you choose the aligner and samtools executables.
- The Coverage panel includes a sashimi plot with junction counts and strand filtering.
- BED, VCF and table tracks open without a BAM.
- Reference letters grow with the strip height and available base width.

### Bugs

- BED comments and track/browser directives no longer break the column layout.
- Compressed BED files and signed BED URLs retain zero-based coordinates.
- Invalid table coordinates are skipped without integer overflow.
- VCF queries exclude variants touching the outside of the view and avoid rescanning whole contigs on redraw.
- Gene lines follow the displayed transcript rather than the entire gene span.
- Base-level drags keep up with the pointer; small pointer wobbles still count as clicks.
- Slow sideways swipes move the view consistently and preserve their direction during coasting.
- BWA + TARS explains how to install samtools when it is missing.
- New-Mac setup covers Command Line Tools installation and adding Homebrew to PATH.

### Functional

- With downsampling off, every read passing the filters is retained. The former 300,000-read cutoff no longer removes later reads from deep regions or their per-base counts.
- Sideways swipes pan coverage, reference, genes, variants and table tracks as well as reads.
- The region box displays the current view and edits in place: Return navigates and Escape restores it.
- Opened insertions show bold coloured bases, gaps in reads without an insertion, and a break in the gene line across the column.
- The busy runner stays still under Reduce Motion while elapsed time continues.
- REX includes its GPLv3 licence in LICENSE and the README.

Validation: all 227 tests pass. The native engine matches htslib across 3,900 windows and all
759,595,665 records of the public GIAB HG002 benchmark.

## v0.3.0 (2026-10-13)

Tagged, not published. Its changes are in v0.3.1.

## v0.2.0 (2026-10-12)

The first numbered release. Changes since prod-2026-10-09.

### Functional

- Releases are numbered from v0.2.0; About REX shows the version, build date and commit
- Shade by base quality is off by default
- Soft clips draw like the rest of the read, mismatches as SNVs; Soft clip highlight is optional
- A BAM row's X closes the whole BAM; option-click removes one row
- Insert size limits are settings, 150 and 1,000 bp by default; a mate on another chromosome takes that chromosome's colour; same-strand pairs get their own colour
- The Trace panel is gone; with several BAMs open, the Read pane shows where the read aligns in each

### Feature

- Expand insertions opens insertion columns across all tracks; a purple mark on the depth histogram opens or closes one site; a read's menu expands its own insertion
- Hovering the depth histogram shows base, insertion and deletion counts by strand (Depth counts on hover, on by default)
- The depth histogram colours a column by allele where a non-reference base passes 20%
- Zoomed in, the gene track shows amino acids and outlines missense changes in driver genes
- Clicking an insertion shows its bases and qualities, with tp and t0 on Ultima reads
- The Read pane shows the base and quality at the click; the clicked base is boxed and the box follows along the read
- The Read pane can follow the pointer
- Pick the reference FASTA from a folder, listed by build; one is remembered per build
- Shade reads by MAPQ
- Sort rows by any tag
- Downsampling depth is a setting, 1,000× by default
- Export adds SEQ, QUAL, read length and R1/R2, and Ultima tp and t0
- Copy base qualities as ASCII, and Ultima tp and t0
- Settings for the coverage thresholds (1, 10, 20, 30×; exons 20×) and the low-quality line (Q20)

### Improvement

- Bucket BAMs open in about 3 s, not 12 to 73 s
- Mismatches stay visible zoomed out
- The Read pane has MAPQ, strand and CIGAR in a card at the top, and the Mate buttons together at the top
- Quality bars run 5′ to 3′, scaled to each BAM's top quality, with mismatches dotted
- The pointer line frames the base under it and names it on the ruler
- The gene card shows the reads' codon and amino acid where they change a codon
- Reads, ruler and centre strip zoom and take clicks while REX is in the background

### Bug

- Closing a new tab crashed REX
- GRCh37 and hg19 BAMs get a reference of their own build; a BAM of another build than the tab's is refused
- Reverse reads showed white triangles where they overlapped
- macOS restored a second window over the same tabs
- A gene name such as tp53 did not load in a new tab or in Open URL
- Selected reads showed as unnamed
- An index dropped with its BAM was offered as a table
- Files REX was launched with waited for the next tab
- Sort by start position left the rows as packed
- Hovering or clicking a soft clip did not find its read
- Go to Mate and Open Mate Beside did not pin the pair; they now lift it to the top rows
- Gene, variant and feature cards opened far from the click

### Nice to have

- The reference shows soft-masked bases in lowercase
- Copy the region in view, samtools style
- The Sequence card names a base as Base N of M from 5′
- Depth colouring weighs each call by its quality

## Before v0.2.0

PROD builds were tagged by date, prod-2026-10-01 to prod-2026-10-09. Their notes are on the
[GitHub releases page](https://github.com/hartwigmedical/REX/releases).
