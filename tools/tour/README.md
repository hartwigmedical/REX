# Tours

Scripts that drive REX through a feature and snapshot its window, producing the
GIFs in [`HOW_IT_WORKS.md`](../../HOW_IT_WORKS.md). Regenerate them after a UI
change rather than recording by hand:

```bash
./build.sh
tools/tour/record.sh                                   # every tour
tools/tour/record.sh tools/tour/03-bases-and-soft-clips.tour   # just one
TOUR_LAUNCH=direct tools/tour/record.sh   # run the binary, not through open
```

Each tour opens its own REX window, without taking focus, and closes it when
done. Frames are written under `.build/tour-frames/`, GIFs to
`docs/how-it-works/`. Needs `ffmpeg`.

A tour calls the same model methods the controls do and captures the window's
own views, so a frame is exactly what the app draws. It needs no screen
recording permission and sends no synthetic input.

Tours for parked features wait in `parked/`, which `record.sh` leaves out.

## Data

The tours use GIAB HG002, which is public: `test_data/HG002_SV_V38.redux.bam`
and two slices of it that `make_slices.sh` rebuilds from it. None of these are
in the repository.

## Script format

One command per line. `#` starts a comment. Positions are 1-based, as shown in
the app, and may contain commas. Every command waits for REX to be idle before
the next one, so a frame never catches a fetch half done.

| Command | Does |
|---|---|
| `size <w> <h>` | Window content size in points |
| `open <bam>` | Open a BAM, relative to the repo root |
| `goto <gene or region>` | What typing in the locus box does |
| `frame [seconds]` | Capture a frame and hold it that long |
| `sleep <seconds>` | Wait without capturing |
| `zoom <factor> <steps> [hold]` | Zoom about the centre, a frame per step |
| `pan <bases> <steps> [hold]` | Pan, a frame per step |
| `range <from> <to>` | What dragging across the ruler does |
| `search <read>` | What typing in the read box does |
| `pick <n>` | Choose the nth suggestion under a box, as a click on it does |
| `contextmenu <target>` | List the menu a right click there opens into `measurements.txt` |
| `menupick <item> @ <target>` | Choose that item of the menu a right click there opens, as a click on it does |
| `sheet <openurl\|genomeurl\|locations\|slice>` | Open the dialog the File menu does |
| `sheetcheck [shown\|none]` | Writes whether a sheet is up to `measurements.txt`; given a state, is a problem if it differs |
| `about` | Open About REX, write its picture to `about.png` and its lines to `measurements.txt` |
| `onboarding [page]` | Open the onboarding window at a page, from 1, and write its picture to `onboarding-<page>.png` |
| `removetrack <row> [row]` | A row's X, counting rows from 1 at the top; with `row`, its option-click, which removes that row alone |
| `inspect <read> [at\|after <position>]` | What clicking a read does; given a position, the click lands on the read's base there, or with `after` on its insertion after it, and `state` says what the Read pane shows of it |
| `alsoin [<count>]` | Waits for the read open in the Read pane to be looked for in the other BAMs, and writes where it aligned in each to `measurements.txt`. Given a count, is a problem if the other BAMs hold a different number of its alignments |
| `select <read>` | What command clicking a read does |
| `select every <n>` | Select every nth read of the first BAM, by place, so a check can outline many without naming any |
| `isolate on\|off` | Grey out everything but the selection |
| `clear [selection\|ghost\|focus]` | Clear one, or all three |
| `ghost <read> <contig> <pos> <cigar> <+\|->` | Draw a candidate placement |
| `beside <region>\|mate\|close` | Open a second locus |
| `realign` | Run the aligner on the inspected read |
| `librarybatch <fasta> <tool> [full]` | Run the Realign panel's Realign over the reads in view against that reference with that aligner, whole reads too with `full`; its time and status go in `measurements.txt` |
| `rule <when> \| <colour>` | Add an expression colour rule |
| `panel <name>\|none` | Open a side panel: `read`, `multimap`, `coverage`, `filter`, `display`, `export` ... |
| `scroll bottom\|top\|<fraction>\|to <target>` | Scroll the open side panel, or bring a control to its top |
| `scroll reads bottom\|top\|<fraction>` | Scroll the reads of the first view |
| `height <sequence\|genes> <points> [steps]` | Resize a track |
| `set colour <strand\|fragment\|orientation\|insert\|group\|none>` | The Display panel's Colour by; `mapq`, from before Shade by, is strand shaded by MAPQ |
| `set shade <none\|mapq\|mapq-low>` | The Display panel's Shade by: Mapping quality, as REX starts, or low standing out |
| `set group <junction\|clips\|strand\|orientation\|none>` | Group the reads, as the SV panel's Group does |
| `set sort <start\|strand\|fragment\|clip\|orientation\|junction\|base\|mapq\|insert\|tag:XX>` | Put the rows in order at the line; `tag:HP` by the HP tag |
| `set pairs <on\|off>` | View as pairs |
| `set displaymore <on\|off>` | The Display panel's More open: textures, base colours and the clip band |
| `set basehighlight <on\|off>` | Mark the Selected Base, in the menu beside Hover: the optional selected-base underline |
| `set cliphighlight <on\|off>` | Highlight clips, under the Display panel's More: the band behind clipped bases |
| `set basequality <on\|off>` | The Display panel's Fade low-quality bases |
| `set interface <100\|115\|130>` | Settings, Interface size |
| `set unmapped <on\|off>` | The Filter panel's Unmapped mates: the unmapped halves of half-mapped pairs, drawn grey beside their mates |
| `set kind <duplicates\|secondary\|supplementary\|unmapped\|clipped\|split\|elsewhere> <show\|hide\|only>` | A kind of read in the Filter panel's Kinds of read: shown, hidden, or the only ones shown |
| `set insertions <expand\|collapse>` | The Display panel's Insertions, Opened out or Marks |
| `set hoverpane <on\|off>` | Read Pane Follows the Pointer, in the menu beside Hover; `hover` then opens the read under it |
| `set mapq <n>` | The Filter panel's MAPQ, at least, by its slider or typed to 255 |
| `set mapqzero <on\|off>` | MAPQ at least 0, or 1 when off, as the Filter panel's MAPQ 0 reads did before its MAPQ took a typed value |
| `set hovercard <on\|off>` | Hover, beside Split: a card at the pointer for the read it rests on; `hover` then shows it |
| `set mapqrange <low>-<high>` | Shade by's range: palest at or below the first, the read's own colour from the second |
| `set mapqtop <n>` | Where Shade by's range strip ends: 60 for BWA's MAPQs, 255 for STAR's |
| `set insertsize <n>` | The Filter panel's insert ≥, 0 for off |
| `set insertmax <n>` | The Filter panel's insert ≤, 0 for off |
| `set lengthmin <n>`, `set lengthmax <n>` | The Filter panel's length ≥ and ≤, 0 for off |
| `set where <expression>\|off` | The Filter panel's Where, an expression of any length in samtools' words, as `set where sclen > 0 \|\| exists([SA])` |
| `set motif <letters>\|off [anywhere\|start\|end]` | The Filter panel's Motif and where in the read it is |
| `panelkey <letter>` | What that key alone does in REX's window: F the Filter panel, D Display, H Hover |
| `set singlekeys on\|off` | Keybindings' Single keys switch: off, no letter opens a panel and the names lose their bold letters |
| `savesession <path>` | What Save Session As does, to that file |
| `opensession <path>` | What File, Open Session does with it: a session REX saved, an .xml or a .rexsession, in place of the tabs, waiting until every tab is as it was saved; or IGV's own .xml, such as a portal's, as a tab of its own, waiting until its files open |
| `sessioncheck` | Saves the tabs as a session's .xml, opens it in their place, and writes to `measurements.txt` every field that came back otherwise, or that they came back the same |
| `realclick <target> [cmd] [shift] [option]` | A click sent as mouse events with those keys held, as a ⌘-click on a read is |
| `focus <target> [quiet]` | Makes the window key and gives the text box under the target the keyboard. It takes the keyboard from whoever is at the Mac, so is for a VM or an idle one. With `quiet`, the box takes the keys `key` sends and REX stays behind whatever is in front, so it can run while someone types elsewhere |
| `boxclick <target>` | A click in the text box under the target, its release queued first, as AppKit's own tracking of a click in text reads it. Leaves the keyboard where it is |
| `boxtext <target>` | Writes what the text box under the target says, and what of it is selected while it is typed in |
| `key <down\|up\|escape\|return\|shift> [times]`, `key text <characters>` | Keys pressed, as events through REX's own queue to the window with the keyboard, a sheet when one is up, where a watch on the keys sees them; to one that is not key, after a quiet focus, REX's own watch sees each first, so `key escape` leaves a box and a single key opens its panel. `key shift 2` is Shift pressed twice |
| `key copy\|cut\|selectall`, `key paste <text>` | ⌘C, ⌘X, ⌘A or ⌘V, `text` put on the clipboard first: through the app to a key window, as a person's key; to one that is not, after a quiet focus, offered to the window's views and then Edit, whose item goes along the responder chain from the window's first responder. Writes which responder took it, what the clipboard then holds and what the text with the keyboard says to `measurements.txt`, and puts the clipboard back as it was |
| `terminal open\|close` | What File, Open Terminal and the close mark on the terminal along the bottom of the window do. A close hides it and leaves the shell running |
| `terminal type <text>` | A line typed into the terminal, then return |
| `terminal ask` | With no folder saved, writes to `measurements.txt` whether opening the terminal asked for one, then cancels the dialog |
| `terminal check [<folder>]` | Writes whether the terminal is shown, its shell's process ID and the folder the shell is in to `measurements.txt`. Given a folder, waits up to 5 s for the shell to be there, and is a problem if it never is |
| `terminal shows <folder>` | Waits up to 5 s for the terminal to show that folder's full path, as `pwd` prints it, and is a problem if it never does |
| `terminal focused` | Writes whether the terminal has the keyboard to `measurements.txt`, and is a problem if it does not |
| `terminal hidden` | Writes whether the terminal is hidden to `measurements.txt`, and is a problem if it is shown |
| `terminal gone` | Waits up to 5 s for the terminal to hide and its shell to end, as typing `exit` does, and is a problem if they never do |
| `orbs [<state>...]` | Writes which thinking orbs, `working`, `searching`, `solving` or `connecting`, have been on screen since REX started to `measurements.txt`, and is a problem for any named that never was |
| `resources none` | The resource root at an empty folder of the tour's own, no reference, genes or driver panel picked and no root guessed, as on a Mac REX has never run on |
| `resources fixture` | Writes a stand-in reference, a FASTA whose `.fai` says GRCh38, three folders down in a folder of the tour's own, and looks for a reference there as Choose Folder on the empty window does |
| `resources find <folder>` | Looks for a reference in that folder, as Choose Folder on the empty window does |
| `resources use <fasta>` | Loads that FASTA as the reference, as choosing it from the status bar does; a gs:// FASTA or folder as Load Genome from URL does |
| `resources check [<reference>\|none] [shown\|hidden]` | Writes the reference in use, the tab's genome build, whether the empty window's reference card shows, where the genes and driver panel come from and, with a BAM open, the reference bases in view or why there are none to `measurements.txt`. Given a reference's file name or a card state, is a problem if either differs |
| `resources genes` | Writes how many genes and driver genes are loaded to `measurements.txt` |
| `suggestions` | Writes whether a box's list of suggestions is up, what it holds and which ↑ and ↓ have reached to `measurements.txt` |
| `state` | Writes the locus, the tab in front and how many there are, how many BAMs it has, any REX window past the first, the split, how many reads are selected and lit, the Read pane's read and what was clicked on it, any insertion columns in view and the open panel to `measurements.txt` |
| `openurl <url> <index url>` | What Open URL does, waited for until the BAM is open |
| `genomeurl <url>` | What Load Genome from URL does, a gs:// or s3:// FASTA or folder or a URL, waited for until the reference is in |
| `set clips <all\|mismatches\|band\|off>` | What a soft clip shows |
| `set bases <off\|mismatches\|all>` | Which read bases are drawn |
| `set rows <4–40>` | Row height |
| `set strand <forward\|reverse>` | Reference strand |
| `set theme <light\|dark\|matrix>` | Theme |
| `set coordinates <0\|1>` | Positions counted from 0 or from 1, as Settings sets them |
| `set awsendpoint <url\|none>` | The S3 endpoint s3:// is read through, as Settings, AWS sets it; `none` for AWS's own |
| `set export <bam\|tsv>` | What the Export panel writes |
| `set exportfolder <path>` | Where exports go: a folder of the tour's own, so nothing lands where the person keeps things |
| `set exportscope <view\|selection\|names>` | The Export panel's What to export: everything in view, the command clicked reads, or a list of names |
| `set terminalfolder <path>` | The folder the terminal opens in, as if chosen the first time |
| `dismiss` | Hide the problem banner |

### Checking how reads are drawn

These write to `measurements.txt` in the tour's output folder and say nothing
about any read, only whether bytes differ and where.

| Command | Does |
|---|---|
| `drawcheck` | Draws each read view in place twice, with paths and colours made as PROD made them and as now, and compares the bitmaps byte for byte |
| `rendercheck` | Draws each read view in the background, in bands, as the screen shows it, and compares it with the view drawing itself: fails on any byte more than one shade apart |
| `drawtime [n]` | Times a bitmap of each read view, n times |
| `rendertime [n]` | Times a background render of each read view, n times |
| `memory <label>` | Writes the app's memory, now and at its peak, as Activity Monitor counts it |
| `pickbases <from> <to> [hold]` | What Select Bases and a drag across a read do: the topmost read covering both positions gives its bases to a strip; with `hold`, the drag is not let go |
| `redactedshot` | What the screenshot button saves, names covered, written beside the frames instead of to Downloads |
| `clickraw <target>` | A press and release with no help taking the first click, as a window not in front gets them |
| `pickercheck` | Opens File, Open BAM or CRAM and records whether it came up as a sheet, and in which appearance, then puts it away |
| `hdrag <points> <steps> <target>` | A real sideways drag, as mouse events, from a target such as `coverage <position>` or `gene <position>` |
| `menu <title>` | Lists that menu's items with their keys in `measurements.txt` |
| `setkey <command> <key\|none>` | Gives a command of `KeyCommand.all` that key, written as the menus write it, `⇧⌘L`, or none, as Keybindings does, and brings the menus up to date with it; or a single key of `KeyCommand.alone`, `setkey displayPanel G` |
| `keybindings` | Opens Keybindings, writes its picture to `keybindings.png`, and each command's key and whether single keys are on to `measurements.txt` |
| `tab new\|<number>\|close <number>` | What ⌘T, ⌥ and the tab's number, or the tab's X does; `closeTab:<number>` is the X itself, for `realclick` |
| `stripto <left\|right> <position>` | Drags the newest strip of bases onto that view's reference, its first base at the position, as dropping it there does |
| `strip` | Writes where the newest strip of bases sits to `measurements.txt`: the base under its first cell, and how many of its bases the reference under it shares |
| `timed <label> <command>` | Runs the command and times it until the view has landed and every read view shows its whole picture, with the longest the main thread was held and when the reads landed |
| `panshown <bases> <steps>` | Pans a step at a time with no wait, as a drag does, and after each step records how much of each read view shows reads, as the screen shows it |

Run both checks over small and large views after any change to how reads
are drawn; both must say identical.

### Showing what is being done

These draw over the frame, never in the app. The pointer is the system arrow,
moved to a control's real on-screen frame.

| Command | Does |
|---|---|
| `caption <text>\|off` | A caption along the bottom, until changed |
| `point <target>` | Glide the pointer to a target |
| `click [cmd]` | A click ripple at the pointer, with a `⌘` badge for `cmd` |
| `highlight <target>\|off` | Outline a control |
| `press [target]` / `release` | Hold the button; with a target, the pointer stays on it as it moves |
| `pointer off` | Hide the pointer |
| `type <locus\|read> <text>` | Type into a toolbar box, a few characters at a time |
| `enter` | Submit what was typed |
| `sweep <from> <to>` | Drag across the ruler, then zoom to that range |
| `during <command>` | Run a command, then take a frame every half second until the app is idle, to show a loading state |
| `tap <target>` | Click the control under a target, so its own action runs. An AppKit button is clicked directly, since one in a window that is not key never acts on mouse events; a control SwiftUI draws itself gets a press and a release |
| `fusion <file> [<row>]` | Open an Isofox fusions.tsv or pass_fusions.tsv and show one of its fusions, as the Fusions panel does; each BAM's count of fragments with a read at both breakends goes in `measurements.txt` |
| `tars [bwa] [<T> <h>]` | Run the inspected read through bwa-mem2 and TARS, or bwa-mem2 alone with `bwa`, as the read pane's button does, or with bwa-mem2's -T and -h given, as the dialog's Run Again does; the outcome goes in `measurements.txt` the records in `bwa-tars.sam`, and the dialog's Copy All text in `bwa-tars.txt` |
| `quit` | What ⌘Q does, with any sheet ended first |
| `variants <vcf>` | Open a VCF as a track, as File, Open Track does |
| `sv <type> <chr:pos>` | Open the first structural variant of that type there, as a click in the SV table does |
| `table <file> [add]` | Read a table into the Tracks panel; with `add`, add it as a track as its guessed layout has it |
| `feature <n>` | Click the nth feature in view of the last track made from a table |
| `newfusion <chr:pos> <1\|-1> <chr:pos> <1\|-1>` | Make up a fusion, as the Fusions panel's New does |
| `slice <region;region> <output> [stop]` | Cut those regions out of the first BAM, as File, Slice a BAM does, with its dialog showing; with `stop`, stopped as it starts |
| `hold <target> [<seconds>s]` | Press and keep still, as mouse events, for 3.4 s unless given, as in `hold pos 1200 5s` |
| `doubleclick <target>` | Two clicks, as mouse events |
| `hover <target>` | Rest the pointer there, as the view under it would see it, to show the guide line and its position |
| `count` | Writes how many reads each read view holds over the view, and how many of those are MAPQ 0, to `measurements.txt`, to hold the Filter panel to `samtools view -c` |
| `slide <points> <target>` | A press on the slider under the target and a drag that many points right, its drag and release queued first for AppKit's own tracking of a slider, as the MAPQ slider gets a person's |
| `card` | Writes whether Hover's card is up to `measurements.txt`, and its picture beside the frames as `card.png` |
| `pinchpath <factor> <steps> <target>` | A pinch's steps from the target, as the reads view works them out and the model takes them, and how far the base first under the pointer strays on screen, in points |
| `zoomkey in\|out` | What Zoom In and Zoom Out do from the keys or the View menu: about the base under the pointer after a `hover` there, else a line pinned in view, else the centre |
| `view <file>... [locus] [options]` | What `REX view` asks, with its options, written as the command writes it from the tour's root and opened as macOS hands it over; writes whether the request was then removed, and the tab, to `measurements.txt` |
| `problems` | Writes what the Problems panel of the tab in front lists, newest first, to `measurements.txt` |
| `pool` | Writes how many readers the pool has opened and how many times it lent one again to `measurements.txt`: over a network each opened is a header, and an index unless a copy is kept |
| `textdrag <target> <x> <y> <x> <y>` | A real drag across text, as mouse events, from and to fractions of the target's width and height from its top left, such as `textdrag readFields 0 0.03 0.7 0.17`. Writes which view took the press to `measurements.txt` |
| `textclick <target> <x> <y> [clicks]` | A click on text, or that many in a row, as mouse events, at fractions of the target's width and height from its top left. Writes which view took the press, and its selection, to `measurements.txt` |
| `selection` | Writes what Copy takes from each text holding a selection, and as which types, to `measurements.txt`, read off the text so the clipboard is left alone. A frame takes keyboard focus away, so the text is found by its selection |
| `realpan <points> <steps> <target>` | A real drag sideways from the target, as mouse events, that many points right (negative is left). Writes `measurements.txt`: the bases the view moved, the bases the pointer crossed, and whether a read was open after it, as a click opens one |
| `swipe <across> <up> <events> [wheel] <target>` | Scroll events to the view under the target, as a trackpad sends them, in points from a began to an ended, or with `wheel` as a mouse wheel does, in lines. Writes `measurements.txt`: the bases the view moved, and whether it zoomed |
| `drag <target> <points> [steps]` | A real drag, as mouse events, that many points down (negative is up). Writes `measurements.txt`: how far the target strayed from the pointer at each step, and which other targets of its kind moved |

A target is a control marked with `.tourTarget(name)` in the code:
`open`, `theme`, `rail:<panel>`, `field:Gene or region`, `field:Read`,
`split`, `hover`, `strand`, `divider:<track>`, `clipDetail`, `colourBy`, `pairs`,
`addRule`, `ruleWhen`, `ruleColourExpression`, `ruleColour`, `filterReset`, `filterSummary`, `mapqSlider`, `mapqBox`,
`showDuplicates`, `showUnmapped`, `insertSize`, `downsample`, `downsampleDepth`, `mapqShadeLow`,
`mapqShadeHigh`, `installLatest`, `installUpdate`, `bases`, `besideMate`, `runRealign`, `isolate`,
`multimapRow`, `readMapping`, `readFields`, `qualityStrip`, `samLine`, `tars`, `goToSupplementary`, `besideSupplementary`,
`traceText`, `colourKey`, `fusionRead` and `fusionPin` on the fusion's card, `close:variants <n>`,
`close:table <n>` and `close:fusions` for the crosses on a panel's loaded files, and in a split view `view1:zoomin`, `view1:zoomout`,
`view2:zoomin`, `view2:zoomout`, `view2:swap`, `view2:close`. `name[i/n]` is the i-th of n equal rows inside it, such as one
option of a radio group. `read <name> [right|at <position>|after <position>]`, with `after` in the
column open for the insertion after that base, `pos <position>`,
`ruler <position>`, `centre <position>`, `sequence <position>`, `variant <position>`, `insertionbox <position>` (the mark at the foot of
the first depth histogram over the insertion after it) and
`features <position>` point into the canvas, the ruler, the strip above it,
and the first variant and table tracks.

Every tour also watches the main thread. A pause over a quarter of a second
goes in `measurements.txt` with the command it happened during, and one over
a second is sampled while it is still stuck, into `stall-N.txt`, since that
is the only moment the stack says why. The tour's own time on the main
thread is taken off every wait, here and in `timed`'s held time: drawing the
whole window into a frame, every read in place, and writing it. What has
changed is still drawn first as the screen draws it, and that counts.

`set texture <none|pattern>` sets the read texture for drawing checks, a PowerPoint pattern's name with `-` for its spaces, as `set texture light-downward-diagonal`; `set textureimage <path>` uses an image, kept in a folder of the tour's own. Older tours can still use `expanded`, `collapsed` and `squished` row heights.
