# REX tasks

What is under way, what waits, and what is done since the last release.

- **A** breaks, crashes, loses work or shows a sample's name
- **B** wrong, slow or confusing
- **C** worth doing
- **D** nice to have

Done goes into the next release notes and its tag's section of CHANGELOG.md, then leaves this
file. To check holds what a person still has to try by hand before the work in Now is committed.

## Now

### Under way

- **C** An IGV session with one locus, opened into a tab split in two, shows one locus, where the split stays

### Built, not yet committed

## To check

- Packing and the zoom slider on a real deep BAM, such as a viral contig: zoomed out over a deep stretch, a shallow one beside it shows its reads in the top rows; no holes at 8 kb; Sort by strand and Group by keep the rows full; a pinch about the line keeps the reads where they were; the slider dragged to its left end from views near either end of the contig shows all of it

- Onboarding: a first launch on a Mac with no REX settings shows it once and an existing install does not; File, Re-run Onboarding; the card and its pages on a Retina screen

- Manual: the PDF read through; read through in Safari and Chrome and on a phone; each statement against the app as released, Min score and Use mate shipping with it; the Download link for someone with access

- Realign card: a 20 to 30 bp soft clip on a real BAM placed at Min score 20 and unplaced at 30; Use mate on a read in a repeat, against the BWA dialog; Use mate greyed out for a clip; too few pairs in view saying so

- Locked realign: a real download end to end, which only a person's own login can make: GRCh38 BWA's 7.7 GB and BWA + TARS's 24 GB, one stopped half way and started again, then a read through each; GRCh37; on macOS 13

- Insertion qualities: Hover's card on a 1 bp and a long insertion in a real Illumina, SBX and Ultima BAM, against samtools; a read with no qualities; dark and Matrix; Interface size 130%; on macOS 13

- IGV 2.16: a session REX saved with a VCF, a BED and a line, opened in IGV 2.16 and 2.19, the sequence, genes, tracks and region there and none twice; one IGV 2.16 saved with regions and two loci opened in REX; the portal's .xml that opens in the tester's IGV 2.16

- Ultima marks: a real Ultima BAM, local and remote, from 40 bp out to where the marks stop; ticks and bars against the base qualities and t0 in the card; a supplementary with no tp or t0 keeping plain marks; Hover's card on a base, an insertion and a deletion; the t0 lane in the card and the Read pane on a reverse read; dark and Matrix; on macOS 13

- Zoom back in: a deep BAM zoomed out past 150 kb and back in with ⌘=, the slider, a pinch and a sweep of the ruler, the reads back at once; a Filter change while zoomed out reading them again; the right half of a split; REX's memory while zoomed out on a deep BAM
- Requester pays: a CRAM in a requester-pays bucket opening with Settings, Google Cloud, Billing set, the Log naming that project, and with it empty on gcloud's own; Billing set after a requester-pays BAM failed to open, then that BAM opening without a restart; a bucket that bills no one opening as fast as before; two BAMs of one requester-pays bucket opened at once from a session
- Settings, Google Cloud: Billing and DVC typed and kept after a restart; BWA + TARS's Download with DVC empty asking for the buckets, then with them named downloading; the card at Interface size 130%, dark and Matrix; on macOS 13
- Old IGV sessions: the portal's `<Global>` .xml with its BAM's URL in it opening the reads, by Open Session, a drop and Finder; one without, Problems naming the file
- Zoom out: a pinch out and back in on a remote BAM and a deep RNA BAM, the reads already read drawn at every step and the rest read once as the fingers lift; fingers resting without lifting; the wheel with Wheel zooms on, read 150 ms after it stops; ⌘− clicked fast; the Stop on the card and Escape on the reads mid-read, the view going back; both halves of a split; a remote reference's bases coming back once it rests; on macOS 13
- Toolbar: no theme button or activity tick, a window at 1440 pt and 130%; Settings, Interface, Theme going to Dark and Matrix and back, kept after a restart; ⌘⇧D; the health square amber while a name index builds
- Typing slips: chr17;7674001-7676000 and chr 17:7674001 in the region box and a split's box; a range copied from a web page and from Excel; a read name pasted with a trailing space or newline into the read box
- Zoom slider: a drag on the pill and a click along the track, the view following and read once let go; the pill's width as the view changes; ⌘= and ⌘− moving it; its darker stretch on chr1 and chrM; a narrow window keeping its buttons; Interface size 130%; dark and Matrix; on macOS 13
- Copy path: the button beside a local BAM's name, a gs:// one's and a signed URL's, pasted into Terminal; on the coverage and the reads rows; a screenshot blacking out the name beside it

- Faint insertion marks: a deep BAM at 2,000 bp, the faint marks not crowding the histogram; the strip under the bars at 2,000 bp and the bars back down to the foot past it; a coverage track under 32 points, with no strip; ONT or PacBio reads, with an insertion every few bases; a faint mark under a depth line; a click on a faint mark opening its column and a second closing it; either end of an open column's mark closing it, a lone read's insertion a base beside it; on macOS 13
- Depth lines: a deep RNA BAM's labels in thousands; the coverage track dragged short, no line, and tall, four at most; an insertion's mark over a line; on macOS 13
- IGV sessions: one saved by IGV desktop with several tracks, one from IGV-Web, one saved on Windows; a real portal's .xml, its signed URLs or gs:// paths, a CRAM in it, opened twice going back to its tab, a session saved after it keeping the names
- Session .xml: one REX saved opened in IGV on Windows or Linux and in IGV-Web (IGV 2.19.7 on the Mac opens it, names, BED and locus, checked 2026-11-10); Open With REX on an .xml in Finder; an old .rexsession opened and saved with ⌘S asking for an .xml
- Filter's kinds: Only on two kinds at once on a deep BAM; Split's count appearing once Split is set; Hide on Mate elsewhere across a split view; the chips' × after a session is opened
- Filter: Where on a remote BAM and a deep RNA BAM while panning; a few of your own samtools view -e expressions giving samtools' count; the (i)'s tags on an Ultima and an RNA BAM; insert ≤ on a cfDNA BAM; a motif on a reverse read checked against samtools; Reset counting each
- Colour by Consensus on a real Redux duplex BAM and an fgbio one; the key in dark and Matrix
- Single keys: typing in the region box, the read box, a rule's box and the terminal sends nothing to the panels; with a sheet up; the bold letters on macOS 13
- Escape: in the read box, Where, a rule's box, Filter's numbers and a split half's box, then a single key; vim in the terminal still getting it; a Japanese input method composing; a sheet's box closing the sheet; on macOS 13
- Keybindings: Single keys off and a key changed, the rail's bold letters following, kept after a restart; two panels on one key flagged; the window at Interface size 130% and on macOS 13
- Chromosome bar: a GRCh37 BAM named 1, 2, 3; chrM and an alt contig; a click and a drag on it; Matrix and dark
- Wide coverage: a whole chromosome on a remote BAM, the first time and again; a CRAM showing none; dark and Matrix
- s3://: a private bucket's BAM with an SSO profile, and after its login lapses; the profile changed in Settings; Load Genome from URL on an s3:// folder; a CRAM
- Private S3 endpoint: the profile's endpoint_url taken when Settings has none; Settings, AWS with SSO and keys profiles, and Check on a private folder
- Hover's card arrow: an inserted run, over a mismatch's dot, at either end of the strip; none on a deletion
- Read pane: Pair and Orientation on a single read, a supplementary, a pair split across contigs, and in a narrow pane
- Export of selected reads: picked one by one and with their mates, some panned out of view, from a remote BAM, and with two BAMs open
- Waits: a remote BAM's reads over the network, a deep RNA window placing its reads, a remote reference's bases, a BAM opened from a bucket, Align Read with bwa-mem2 and with TARS, the activity list and the health square on hover
- Picked indexes: a bwa index under another FASTA's name, picked by its .bwt and by its FASTA, on a GRCh38 BAM with BWA; a bwa-mem2 index of the RNA genome picked for BWA + TARS; Forget; a picked index moved away
- Depth: a column with a rare change coloured once Depth is lowered, Reset putting back 20, a second tab taking it
- Insertions: Hover's card in an open column on reads with and without inserted bases, on a remote BAM too; the cut-off's boxes under Marks and Opened out, a one-read site at 1, Reset putting back 2 and 5%, a second tab taking it, kept after a restart; a soft-clipped read across an open column on an Ultima BAM
- CIGAR colours: the SAM line, SA and XA tags, other alignments, Align Sequence's hits, Realign's and TARS's results; dark and Matrix; a double click taking the whole CIGAR, and ⌘C copying it plain
- Shades: R1 and R2 of one MAPQ alike on the BAM they were seen on; MAPQ 0 the palest of its strand's colour; duplicates shown solid; Colour by None all grey, supplementaries too; under each Colour by, in dark and Matrix
- Cut-offs said: a deep RNA BAM zoomed out past 200,000 reads, its gutter line saying mismatches zoomed in only; the coverage track name's tooltip; a gene card on a coding base, with and without a change in the reads
- Aligner indexes: an index folder on another drive holding a bwa-mem2 index under its FASTA's name; Build in Settings and in the Align Read dialog writing there; Delete of one REX built; Use REX's Own; BWA and BWA + TARS from the Read pane on a DNA and an RNA BAM; macOS 13
- Fragment strand: Colour by and Sort by on a stranded RNA BAM, a gene on each strand in one colour per gene; pairs with an unplaced mate; the strand colours changed under it; dark and Matrix
- BWA + TARS on a GRCh37 RNA BAM, local and remote, with the sidecar only beside the genome and with no resource folder set; on a GRCh38 BAM as before; the message saying what it looks for when no sidecar is there
- Copy with REX in front: drag across the Alignment card, ⌘C, ⌘V into the region box and into another app; a double click takes one value, not the rest of the card; the SAM line, the Problems log, a gene card and Coverage; a panel's plain labels and notes, the track names and the status line; ⌘A then ⌘C in a card; a name cut short, such as a long BAM's in the track names or a Loaded file, clicked and dragged, staying in its place
- Clicks with text selectable: every chip, toggle, menu and button in Filter, Display, Settings, Export and the sheets; SV and Fusions headers sort; a base colour set applies on a click; the Coverage chart's chromosome names; also on macOS 13
- Supplementary on the SeraCare RNA BAM's ETV6-NTRK3 read: R2's Mate's supplementary under Go To and Open Beside; the NTRK3 piece's Mate of R1: R2 card, with no Insert size; the Hover card on the piece
- Fusions on a real fusions.tsv and pass_fusions.tsv: JUNC UP and JUNC DOWN filled, sorted, Show Only on them, hidden and shown again; the card's junction on each end; Pin read as a fusion opens, Unpin read once pinned, across the split on a remote BAM; the read name whole, a drag and a double click on it; Go to Mate with a split open
- Load Genome from URL: the sheet opening with its box empty; the v37 reference bucket folder with a GRCh37 BAM, local and remote; a gs:// FASTA by name; a signed https URL with its .fai's own; a folder with no .fai; signed out of gcloud; REX restarted with the gs:// one remembered for a new BAM of its build; a CRAM decoding against it; a session saved and opened with it; panning, a split and jumps between chromosomes, the reads never waiting long on the bases

- A tab's own colour: the SV panel's Colour on and off with a second tab open, a Realign run with two tabs and its results cleared, a new tab from one coloured by Group, Colour by changed in the other tab meanwhile
- Filter: counts on a deep RNA BAM while panning, the pan smooth and the counts landing once the view rests; two BAMs and a split; MAPQ typed to 255 on a STAR BAM; insert ≥ and Downsample's depth typed; Reset; light, dark, Matrix and macOS 13; at 130% tour captures cut the chips' rounded ends flat, Display's chips too, so check them on screen
- Hover: the card at the pointer on reads, local and remote, near each edge of the window and the screen, following along a read, gone off the reads and when Hover goes off; a narrow window shows its icon
- Pinch on a trackpad: smooth, the base under the fingers still, zooming in and out, near 40 bp too, on large views and in both halves of a split; a sideways drift while pinching does not pan; with REX not in front, pinch and the wheel still zoom
- Pinch with another app in front, on the same screen and the other, over each half of a split; the app in front does not zoom too
- Rule boxes: a when and a colour expression typed at full speed with REX in front keep the keyboard; Return takes them at once; a rule removed while its box is typed in; NM, !NM, && and ||; a rule from an older session shows as its expression; the card's (i)
- Display: Rows, Colour, Bases and More, its Reset and Filter's, each leaving the other's alone, in light, dark and Matrix, Interface size 130% and on macOS 13; Height's sizes and its stepper, Clips' four choices, the strand colours under Colour by
- One look: a filter, a sort and a colour rule set in one tab show in another and in a new one; REX view to the same BAMs and to others keeps them, and changes only what it names; a session saved with tabs of different filters opens with the front tab's
- One look with several tabs open on remote BAMs: a filter, sort or colour rule change reads every tab again, and the tab in front still comes back quickly
- Shade by on a region with MAPQ 0 to 60 reads, over each Colour by and a colour rule, in light, dark and Matrix; low standing out; the strip's sliders, and its end typed to 255 on a STAR BAM; a session from before Shade by
- Hover menu: its chevron and Hover's right click, each item on and off, Mark the Selected Base on a selected read; Display's Reset leaves them be
- Clips zoomed out on a deep RNA BAM, more than 200,000 reads in view, at 1 kb and 10 kb: Every base and Mismatched bases show, and scrolling stays smooth
- Read points: forward and reverse reads clipped on either end, clips shown and hidden, a selected read's outline, Bases set to All at letter zoom
- Reload: ⌘R on a slow remote BAM mid-fetch and on a local one; its key in Keybindings
- Hover's Location on a base, a clipped base, a deletion and an insertion
- Coverage's gene card: one gene, several with the menu, a gene running past both edges of the view, a view between genes, two BAMs, a split
- Zoom: ⌘= and ⌘− with the pointer on the reads and on the coverage, off the tracks with a line pinned and with none, over each half of a split; the toolbar's and a half's own buttons
- Rail: each panel lights and names itself at once with the rail folded, none named with it widened, greyed panels, Interface size 130%
- Paste: click into the region box then ⌘V, type then ⌘V, ⌘L then ⌘V, a split half's box, the setting off
- REX view from Terminal and from Python, with REX running and not: a gene, a position with --sort base, a gs:// BAM, a signed URL refused, nine tabs open; a script's igv.sh line run with REX in its place, -i on a gs:// BAM, the same BAMs again going to their tab with REX in the background
- Updates: Install Latest and Check for Updates with gh signed in, signed out and not installed; Install Latest on v0.3.8 in Applications takes it to the newest release, its tabs back after; PROD and development builds say why they do not install
- Read height: fresh preferences show 13; 19 survives pan, zoom, resize, a session reopened and a restart, with hit testing, outlines and letters in step; an old session with expanded, collapsed or squished rows opens
- Colours: each strand and base colour, texture and strength survives a restart, in light and dark, at several zooms, on both strands, low quality, duplicates, selections and clips; textures stay put while scrolling
- Clips: every mix of Clips, Inside a clip, clip highlight and Bases, on soft, hard and mixed clips and both strands; hidden clipping stays recognisable
- Selected base: the underline keeps up along a read on a slow remote BAM and matches the base
- Base quality: the Read pane chart and counts follow the threshold, apart from Shade by base quality
- Unmapped mates: ends sharing name and position, a mate in the unmapped tail, two mapped mates, a missing mate, quick clicks while loading, Show unmapped mates on and off
- Selection pane on a slow remote BAM: names resolve without rows jumping or stale names; a failed lookup; one name in two sources
- References: a fresh start never searches Documents; a chosen folder is searched; bwa, bwa-mem2 and minimap2 with missing, valid, symlinked and incomplete indexes
- Build Index on a small throwaway FASTA leaves nothing beside it; a failed build is not reused, a retry works, a changed source invalidates
- Realignment: one read, the library and BWA + TARS each use the selected profile and show its parameters before running
- gcloud: launched from Finder, a minimal PATH, a user SDK, a path with spaces and a chosen executable; a real gs:// BAM; missing executable, failed login and unreadable object errors; no credentials logged
- Screenshots: sample IDs and read names in collapsed and expanded logs, errors, truncated labels, scrolled panels, terminal, Selection, TARS and Unmapped mates; two windows, resized, at Retina scale; the plain screenshot still on offer
- Rail arrow: both directions, with a panel open and closed, after resizing
- Textures: Add Image with a PNG, JPEG and HEIC, Remove This Image from its right-click menu, the texture kept after a restart; patterns at 1x on an external monitor
- Base colour sets: Save as New, rename, Update, remove, four at most, the Default row marked when in use
- Lines: right-click Pin a Line Here and Remove This Line on the reads, the ruler, coverage and the tracks, a real right click and a control click; a double click pins nothing
- Dividers: right-click Even Up on the split and Reset Height on a track divider, the drags as before; a click on an SV or fusion column header sorts at once; also on macOS 13
- Sort by base at a SNV and a deletion against IGV's order; sorting again after the line moves; the sort's button in Display and the SV panel
- Shade by Mapping quality and None in a region with low MAPQ reads, with clips and bases on
- Grey unmapped halves on a real half-mapped pair, local and remote, clicking one, selecting one, Show unmapped mates off and on
- Unmapped mate card: each copy format against samtools fasta and fastq on a real half-mapped pair, a mate in the unplaced tail of a remote BAM, clicking another read while it searches
- Collect Everything in View on a remote BAM and on two BAMs, the cap at 2,000, Copy All as FASTA
- Interface size: 115% and 130% on an external monitor, every panel and sheet for text cut off or overlapping, back to 100%
- Align Sequence: a read that maps once, its reverse complement, a chimera split across two chromosomes and a sequence that maps nowhere, with each aligner; Build Index from the sheet
- Unmapped Mates window: reads from several BAMs, drag across and up and down, reverse complement, Clear, two windows, Interface size 130%
- Keybindings: record a key, Escape, Delete, a clash, a key macOS keeps, Reset All, the new key in its menu straight away, also on macOS 13
- Go to Region and paste in the region box, with the setting off and on, in a split view
- ⌘O in a folder of BAMs and CRAMs with and without indexes; Open Track with a FASTA, VCF, BED and table
- Open URL with a signed CRAM and its own signed .crai URL, a signed BAM, an unsigned URL and gs://
- On macOS 13 in the Ventura VM, with real remote requests and full-size aligner indexes
- Sheets: Escape in Align Read, Align a Sequence and Make a Track, Return in each sheet, and every sheet in dark
- Matrix: the Read, Selection, Realign, Problems and Display panels, the rail's badges and the log's; the activity popover and the gene, variant and feature cards keep the system's colours
- SV panel with a large VCF: a fast scroll both ways with a real trackpad and a mouse wheel, a sort or filter while scrolled down, a row far down clicked
- Strip on the reference: a split opened and closed keeps it on its bases
- Positions from 0: the Compare box, Slice a BAM's regions and Open URL's Open at
- Unmapped Mates window on macOS 13: a change of base colours reaches its rows; the SV table fills as it scrolls
- Sashimi card on an RNA view zoomed in on one exon: junctions leaving each edge with ‹ and › counts, none drawn across the top

## Parked

- **C** TARS steps for a read: the Read pane's BWA + TARS run shows each decision TARS made and lets the person steer it, from a decision trace and overrides added to TARS; scoped 2026-12-11, waiting on who it is for and whether TARS may change
- **B** The BWA dialog aligns a read with its mate as a pair bwa scores up: today it passes -p without -I, and one pair tells bwa no insert size, so it pairs nothing; take -I from the pairs in view, as the Realign card does
- **B** Bucket BAMs are read by REX's own engine: each view's blocks fetched as bounded ranges, all at once over one HTTP/2 connection, held to the version opened and retried, where htslib reads one open-ended range at a time and pulls about 4.5 MB a pan
- **C** REX is public on GitHub: nothing of Hartwig's own in what GitHub holds, its older commits, the webui branch, tags, release notes and zips included; signed and notarised, third-party notices in the app, gene data and TARS from public sources, CI on master, and Hartwig's sign-off
- **B** On a BAM with no placed reads, a second search of the unplaced tail on a reused reader finds nothing, as htslib's "*" query does not seek back
- **B** The tests run in parallel can still crash now and then in macOS's input method service behind a text box, as twice on 2026-11-22

From the testers on 2026-10-28, in the order to build it:

- **B** Fade low-quality bases fades a mismatch's cell as far as its letter, where a Q5 base's cell kept 60% of its colour, so zoomed out the fade hardly showed
- **C** A read's MAPQ shade leaves its mismatched and clipped bases at full strength; only base quality fades them
- **C** Fade low-quality bases takes the qualities it is palest at and whole at, Q5 and Q20 at first, as Shade by MAPQ does
- **C** The reference shows its bases out to twice as wide a view, from a point a base, as the reads show mismatches
- **D** Fades and shades mix colours in OKLab, so each step looks as far from the next whatever the base colours
- **C** After Sort by, a read away from the line rises to the highest row free for it, the order at the line kept

From the tester's list, in the order to build it:

- **C** An Ultima insertion is marked by the lowest quality or t0 among its bases, and a deletion by the qualities along the homopolymer after it and the t0 of the bases beside it
- **D** Ultima bases shade by the lower of their quality and t0
- **D** SBX reads shade their simplex stretches, when asked, and show their per-base YC tag
- **C** Insert size limits can be worked out from each library's own reads, as IGV does, where fixed ones miscolour cfDNA and FFPE
- **D** The Coverage panel sets each 1 kb's GC content beside its depth, the width a setting

Others:

- **C** Arrow keys pan the view, with Pan items in the View menu
- **C** A pinch zooms over every track, not only the reads
- **C** The rail, side panel and split dividers keep up with the pointer, and the rail takes a flick, as the track dividers do
- **C** Removing a pinned line or a track can be undone
- **D** A two-finger double tap zooms in, as smart zoom does
- **D** A sideways swipe over the ruler and the strip above it pans too
- **B** A slice, of regions or of selected reads, opens in a new tab as soon as it is cut and indexed
- **B** Releases open without Open Anyway; parked until Hartwig has an Apple developer account to sign and notarise with
- **B** Grouping by junction evidence works on a fusion as on an SV; on a fusion every read is "the rest"
- **C** Slicing a deep remote BAM is quick
- **C** A BAM on the box streams over SSH; a potential, parked until measured against gs://, which fetching a region's chunks in parallel may speed up as much
- **C** Updates are signed with REX's own key, through Sparkle or checked by the GitHub updater, beyond GitHub's digest and the ad hoc signature; parked until Hartwig has a key, after which anyone on prod-2026-10-09 installs the first release built with it by hand
- **B** Every read of a BAM in the background, Hover's card, name lookups, depth estimates and tag surveys too, runs on GCD threads, as the reads of the view now do, never on Swift's cooperative pool
- **D** The Multimap, Homology and Aggregate panels come back
- **D** The fusions table shows how each join's two pieces meet
- **C** The SV card shows what a walkthrough with the testers finds is still missing

### What IGV has and REX does not, in the order to build it

1. **C** A junction track under each BAM's coverage draws every spliced read's junction as an arc, by strand and depth
2. **C** Reads colour by the strand of the first of their pair, the view stranded RNA-seq is read in
3. **C** The gene track shows every transcript of a gene when asked, not only the canonical one
4. **C** Regions of interest shade intervals down every track, listed in a navigator that steps through them and reads and writes BED
5. **C** Several loci, or a gene list, show side by side, beyond the split's two
6. **C** A list of regions or SVs saves a picture of each into a folder, for review in bulk
7. **C** Other tools open REX at a BAM and a locus through a rex:// link
8. **C** An arc track draws BEDPE junctions, such as LINX's and Esvee's SVs, between their two ends
9. **C** A copy-number track draws PURPLE's segments
10. **C** A track can be renamed, so a picture or a session says Tumour where it showed a sample's file
11. **C** The reference track translates its bases in three or six frames, with the mitochondrial code on chrM
12. **C** Reads group by any tag typed in, read group, sample, mate's chromosome and the base at the line, and sort by read group, sample and mate's chromosome
13. **C** A tag colours its reads one colour a value, as HP or CB, without rules being written
14. **C** The expected pair orientation is a setting, FR, RF or FF, for mate-pair libraries
15. **C** Large indels carry their length, and indels under a set size can be hidden
16. **C** A key steps to the next or previous feature of a track: a variant, an exon or a row
17. **C** The locus box finds a feature or variant by its name or ID in any track open
18. **C** GFF3 and GTF files show as gene models, as Isofox's novel transcripts would
19. **C** Reads filter by read group or sample, and QC-failed reads can be hidden
20. **D** Quick consensus mode hides mismatches under an allele fraction, for noisy long reads
21. **D** A read's supplementary pieces, or a molecule's reads by BX or MI tag, draw joined on one row
22. **D** Reads clipped beyond a set length, and reads whose mate did not map, are marked
23. **D** Reads colour by their base modifications from MM and ML tags, and bisulfite reads by context
24. **D** One setting suits the view to long reads, and PacBio reads colour by their kinetics
25. **D** Several BAMs' coverage overlays in one track, as tumour on normal
26. **D** A sample sheet adds coloured attributes to each BAM, which tracks sort, group and filter by
27. **D** Tracks take their own colour, font and range, and fit the window together
28. **D** MAF mutation files, GWAS results and expression tables open as tracks
29. **D** Public annotation for the build opens from a menu: ClinVar, dbSNP, RepeatMasker, segmental duplications and mappability
30. **D** BED, GFF and TSV files with a tabix index load by region rather than whole
31. **D** BAMs open from htsget servers, from S3 with credentials, and from shared Drive or Dropbox links
32. **D** A CRAM opens without a local FASTA, its sequence fetched from a reference server by checksum
33. **D** A view saves as SVG, for figures
34. **D** A region's reference or consensus sequence copies, and a track's features export
35. **D** A motif finder marks a sequence, regex or IUPAC pattern on both strands as a track
36. **D** REX makes a coverage file for a BAM, and sorts and indexes one, as igvtools does
37. **D** A static HTML page of chosen variants with their reads can be passed round for review, as igv-reports makes

Signal tracks (bigWig, TDF), VCF genotypes, other genomes and a whole-genome view stay out, as
FUNCTIONAL_SPEC.md excludes them, and so does IGV's online BLAT: a read never leaves the Mac.

## Done since v0.4.11

- **B** Reads fill the rows from the top wherever there is coverage, at every zoom: rows are packed outward from the line, where putting them in order there after packing left holes and emptied shallow stretches zoomed out
- **B** The zoom slider's left end shows the whole contig: zooming out near a contig's start cut the view there, so from 73 kb on a 172 kb contig it reached 92%, each drag after part of the rest; its last points now hold the ends
- **C** Load a Genome by URL opens with its box empty and offers none of Hartwig's own genomes, whose buckets are not public
- **C** A requester-pays bucket's reads are billed to the project in Settings, Google Cloud, Billing, else gcloud's own, and a new choice bills the buckets in use at once
- **C** BWA + TARS downloads its index from the DVC buckets named in Settings, Google Cloud, DVC, none built in, and asks for them while none are named
- **C** REX's code, tests and docs name none of Hartwig's own buckets, projects or partners' systems
- **C** The Read pane's Realign card places short soft clips and can use the mate: Min score, bwa's -T, 20 unless changed, and Use mate, which aligns the read as part of its pair
- **C** An empty window shows REX's mark over Read EXaminer, a place to drop files that lights up as they are dragged over and lists the three ways to open one with their keys, Reopen Last Session, and Hartwig Medical Foundation
- **C** An onboarding window shows REX around the first time it starts on a Mac, in five pages, and File, Re-run Onboarding shows it again
- **C** A user manual, docs/manual/index.html: every area of REX in 17 short sections, with REX's own screenshots on GIAB HG002, REX's own mark, the empty window and onboarding, a labelled window, and search, in COMPAR GUI's look; REX-Manual.pdf beside it, printed from it
- **C** REX.zip holds the manual and Install REX.pdf, how to install REX by Finder or by Terminal, beside REX.app
