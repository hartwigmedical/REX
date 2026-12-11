# Colleague feedback, first external review

Every item, with what was done. Nothing here is dropped silently.

## Structural, the closing point of the review

| # | Item | Outcome |
|---|---|---|
| 42/43 | "What reads does this operate on?" | One `ScopeBanner` states the reads in scope, same place and wording, in Export, Aggregate and the realign batch. Where the choice belongs to the panel it is made there |
| 11 | Gene and region were two inputs | One box. A locus wins when the text parses as one, otherwise a gene, otherwise it says why |
| 35 | Export "what to export" overcomplicated | One exclusive choice: view, command clicked, or a name list |
| 26 | Realign "what to send" unclear | Renamed to the pieces of each read, says what ticking several means. Duplicates moved next to the run button |
| 24 | Realignment configured in two places | Aligner and reference pickers are in the Read pane where it is run |
| 23 | Alignment settings in the wrong tab | Kept in Settings. See conflicts below |
| 22 | Settings "Sequence" unclear | Info button explains that it decides whether read sequence is stored at all |
| 39 | Grey explanatory text everywhere | Deleted where it restated its control, moved behind an info button where it did not |

## Broken, all fixed

| # | Item | Cause |
|---|---|---|
| 30 | Aggregate produced nothing | Opened the source without its index path or reference, then swallowed the error with `try?` |
| 32 | Export tag find did nothing | Same |
| 33 | Export failed on an IO error | Same, plus no way to choose a destination. There is a save panel now |
| 34 | samtools command named a missing file | The read name list is written |
| 36 | Coverage said "load a BAM with an index" | Ran once on appear and never again. Re-runs when a source loads |
| 28 | Tag colour rules did nothing | Rules were evaluated and the match recorded, but the renderer never read it back |
| 31 | Export ignored view settings | Duplicates option added, with a button to take these from the pileup |
| 44 | Would not build below macOS 26 | Deployment target lowered to 15 |
| - | `swift test` could not run | swift-testing was assumed present. It is a declared dependency now; 5 tests pass |

## Rendering

| # | Item | Outcome |
|---|---|---|
| 13 | Clip pink drowned the bases | Faint wash with a solid underline marking the clip |
| 14 | Clip bases matching the reference hidden | Setting: band only, mismatched bases, or every base |
| 18 | Clip mismatches needed a deeper zoom | Same threshold as every other mismatch |
| 17 | Clipped reads overlapped their neighbours | Rows pack on the drawn span, not the aligned one |
| 16 | Reference font small and spaced out | Scales with track height, no cell inset |
| 38 | The big coverage number was ambiguous | Reads "peak N x" |
| 3/5 | Arrows and overlaps flashed | Read extent came from whichever segments survived dirty-rect culling |

## Interaction

| # | Item | Outcome |
|---|---|---|
| 7 | No drag to zoom | Drag the ruler. Kept off the pileup so dragging a read still pans |
| 19/20 | Genes and reference could not be resized | Every boundary resizes whichever neighbour has a height; the stack has a closing edge |
| 21 | Track headers overflowed | The gutter drags wider |
| 2 | Dividers wobbled on hover | They grew 1pt to 3pt, which moved the layout. Width is fixed, highlight is an overlay |
| 10 | Text became permanently selected | The suggestion popover took focus on every keystroke; it opens only when there is something to show |
| 9 | Region was at the bottom | Moved to the toolbar beside navigation |
| 8 | Gene search failed silently | The track distinguishes no genes here from no data loaded, and a failed lookup explains itself |
| 25 | No way to choose the aligner | Picker in the Read pane |
| 27 | Mate section too thin | The mate's own record is fetched: end, span, MAPQ, strand, CIGAR, clips, AS, NM |

## Performance

| # | Item | Outcome |
|---|---|---|
| 1 | Opening a URL froze with no indicator | Opens in the background with the work shown |
| 6 | Clicking a read froze on a URL BAM | One record read, synchronously, on the main actor. Now background, and a later click supersedes an earlier one |
| 40 | Runner ran at a fixed speed | Elapsed time shown beside it past 1.5s |
| 4 | Window resize laggy | Helped by the culling and divider fixes. Not separately profiled |

## Conflicts and deferred, stated rather than quietly dropped

- **15, blue and green too similar.** Done, without changing the colours. Hue and saturation stay IGV's; only brightness moves, and only far enough to clear the background, so the palette is still IGV's and the letters separate.
- **23, alignment settings belong in Filter.** Done. Rows, soft clips, clip detail, duplicates, MAPQ 0, cursor line, colour by and view as pairs now sit with sorting, filtering and the colour rules. Settings keeps sequence storage, coordinates and paths.
- **29, an expression language for tag colour rules.** Done. Two expressions per rule: one deciding whether it applies, one producing the colour. Lexer, recursive descent parser and evaluator in `Expression.swift`, 12 tests.
- **37, coverage refresh moves the main view.** Not reproduced. Nothing in the refresh path navigates; a row click does. Needs steps.

## Added after the review

- A newly opened BAM lands on its first mapped read rather than the first base
  of contig one, which is telomeric N and looked empty.

## Kept as is

- 12 horizontal trackpad scroll
- 41 selection survives scrolling
