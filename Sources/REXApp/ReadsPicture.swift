import AppKit
import os
import GBCore

/// Everything the reads are drawn from, taken from their view on the main
/// thread, so they can be drawn on any thread: by the view itself, or by a
/// render in the background that the view then shows. The drawing is the
/// view's own, moved here unchanged.
struct ReadsPicture: @unchecked Sendable {
    let data: AlignmentWindow
    /// What is on screen: the window can hold a wider interval.
    let shown: Locus
    let settings: ViewSettings
    let reference: [UInt8]?
    let ghost: BrowserModel.GhostAlignment?
    let width: CGFloat
    let backingScale: CGFloat
    var columns: [InsertionColumn] = []
    /// Where the first row starts.
    let inset: CGFloat
    /// The letters for bases, made on the main thread.
    let letters: LetterMasks
    /// The bigger letters an opened insertion's bases are drawn in, as big as
    /// a base's cell allows, as IGV draws them; the read letters when nil.
    var insertionLetters: LetterMasks?
    /// Whether the groups' names are drawn with the rest. A picture drawn in
    /// the background leaves them for the view to draw on top, on the main
    /// thread, since laying out text on several threads at once crashed.
    var labelsHere = true
    /// How far into its first base the view starts, after a pinch.
    var shift: Double = 0

    /// Draws the reads that fall in `dirtyRect`, in the view's coordinates,
    /// over a background already filled. False when `stopped` said to stop
    /// before it was done.
    @discardableResult
    func draw(in dirtyRect: NSRect, stopped: (() -> Bool)? = nil) -> Bool {
        let shownStart = shown.start
        let inset = self.inset
        let scale = Scale(locus: shown, width: width, backingScale: backingScale, columns: columns, shift: shift)
        let columnWidths = Dictionary(scale.columns.map { ($0.position, $0.width) }, uniquingKeysWith: max)
        let cell = CGFloat(1 / scale.basesPerPoint)
        let columnGapPath = ReadPath()
        let rowHeight = settings.rowHeight.points
        let barHeight = max(2, rowHeight - 3)
        // From a point a base: a run of coloured bases reads before a letter
        // fits, and the tester asked for them sooner than two.
        let showBases = settings.baseDisplay != .off && data.loadsSequence
            && scale.basesPerPoint < 1
        let farMismatches = settings.baseDisplay != .off && data.loadsSequence && !showBases
            && data.count <= Self.farMismatchReads

        // Rects are collected per colour and filled in one pass per colour, which
        // keeps the draw call count independent of the read count.
        var fills: [NSColor: ReadPath] = [:]
        var baseFills: [NSColor: ReadPath] = [:]
        let deletionPath = ReadPath()
        let skipPath = ReadPath()
        let insertionPath = ReadPath()
        let connectorPath = ReadPath()
        let selectionPath = ReadPath()
        let ghostTwinPath = ReadPath()
        let clipMarks = ReadPath()
        /// Unmapped halves of half-mapped pairs: a faint grey bar each, outlined
        /// in dashes, as they have no alignment to draw.
        let unmappedPath = ReadPath()
        var mismatchLetters: [(NSPoint, UInt8, NSColor)] = []
        var insertedLetters: [(NSPoint, UInt8, NSColor)] = []
        let readColours = ReadColours(), baseColours = ReadColours()

        func path(_ colour: NSColor, _ table: inout [NSColor: ReadPath]) -> ReadPath {
            if let existing = table[colour] { return existing }
            let created = ReadPath()
            table[colour] = created
            return created
        }

        // An Ultima read's insertions and deletions are marked by how sure the
        // read is of them, once a base is wide enough to place a mark along: a
        // tick along a deletion, left at Q0 to right at Q40, and a bar up an
        // insertion, bottom to top, each blue at Q0 to red at Q40.
        let marksIndelQuality = data.loadsSequence && cell >= 3
        var indelMarks: [Int: ReadPath] = [:]
        let indelMarkEdges = ReadPath()
        func indelMark(_ quality: Int) -> ReadPath {
            let key = min(IndelQuality.top, max(0, quality))
            if let existing = indelMarks[key] { return existing }
            let created = ReadPath()
            indelMarks[key] = created
            return created
        }
        func markDeletion(from left: CGFloat, to right: CGFloat, y: CGFloat, quality: Int) {
            let width = right - left, tick = min(3, max(1, width - 2))
            let x = left + 1 + max(0, width - 2 - tick) * CGFloat(IndelQuality.fraction(quality))
            indelMark(quality).appendRect(scale.pixelRect(from: x, to: x + tick, y: y - 1, height: barHeight + 2))
        }
        func markInsertion(at x: CGFloat, y: CGFloat, quality: Int) {
            let width = min(8, max(4, cell * 0.8)), height = max(2, min(3.5, barHeight * 0.35))
            let top = y - 1 + (barHeight + 2 - height) * CGFloat(1 - IndelQuality.fraction(quality))
            // Edged in the background's colour, to stand apart from the I under it.
            indelMarkEdges.appendRect(scale.pixelRect(from: x - width / 2 - 1, to: x + width / 2 + 1,
                                                      y: top - 1, height: height + 2))
            indelMark(quality).appendRect(scale.pixelRect(from: x - width / 2, to: x + width / 2, y: top, height: height))
        }

        var segments: [AlignmentWindow.Segment] = []
        let ghostHash = ghost.flatMap { $0.readName.isEmpty ? nil : NameHash.of($0.readName) }
        // Include neighbours for rounded row edges and keep the exact pixel test below.
        let firstRow = Int(floor((dirtyRect.minY - inset) / rowHeight)) - 2
        let lastRow = Int(ceil((dirtyRect.maxY - inset) / rowHeight)) + 1
        for (offset, index) in data.readIndices(inRows: firstRow...lastRow).enumerated() {
            if offset & 4095 == 0, let stopped, stopped() { return false }
            let i = Int(index)
            if settings.onlyInterestingRealignments {
                guard let verdict = settings.realignmentVerdicts[data.nameHash[i]],
                      verdict.isInteresting else { continue }
            }

            let y = (CGFloat(data.row[i]) * rowHeight + inset).rounded()
            if y > dirtyRect.maxY || y + rowHeight < dirtyRect.minY { continue }

            if settings.viewAsPairs, data.sharesRowWithMate(i), let mate = data.mateAhead(i) {
                let from = scale.x(Int(data.end[i]))
                let to = scale.x(Int(mate))
                if to > from, to >= dirtyRect.minX - 20, from <= dirtyRect.maxX + 20 {
                    connectorPath.appendRect(NSRect(x: from, y: y + barHeight / 2 - 0.5,
                                                    width: to - from, height: 1))
                }
            }
            // A read wholly off to the side of what is drawn adds nothing to
            // it but the line to its mate, so nothing more of it is worked out.
            let reachLeft = scale.x(Int(settings.showSoftClips ? data.drawnFrom[i] : data.start[i]))
            let reachRight = scale.x(Int(settings.showSoftClips ? data.drawnTo[i] : data.end[i]))
            if reachRight < dirtyRect.minX - 20 || reachLeft > dirtyRect.maxX + 20 { continue }
            if data.isUnmapped(i) {
                let bar = scale.pixelRect(from: scale.x(Int(data.start[i])), to: scale.right(Int(data.end[i]) - 1),
                                          y: y, height: barHeight)
                unmappedPath.appendRect(bar)
                if settings.selectionGrabsMates ? settings.selected.contains(data.nameHash[i])
                    : settings.selectedRecords.contains(data.recordKey(i)) {
                    selectionPath.appendRect(bar)
                }
                continue
            }

            let dimmed = settings.focusMode == .isolate
                && !settings.highlighted.isEmpty
                && !settings.highlighted.contains(data.nameHash[i])

            let highlighted = settings.focusMode == .highlight && settings.highlighted.contains(data.nameHash[i])
            func workedOut() -> NSColor {
                // A duplicate shown is drawn as any read: drawn faint, it read
                // as a lower MAPQ, which is what a read's shade says.
                var colour = colourFor(data, i)
                if dimmed { colour = colour.withAlphaComponent(colour.alphaComponent * 0.15) }
                if highlighted {
                    colour = colour.blended(withFraction: 0.45, of: Theme.highlight) ?? colour
                }
                return colour
            }
            // Worked out once for every read of a kind, not once a read.
            let colour = colourKind(data, i).map { kind in
                readColours.colour(kind << 3 | (dimmed ? 2 : 0) | (highlighted ? 1 : 0), workedOut)
            } ?? workedOut()

            let selected = settings.selectionGrabsMates ? settings.selected.contains(data.nameHash[i])
                : settings.selectedRecords.contains(data.recordKey(i))
            // A read's bases fade with it when reads are shaded by MAPQ.
            let fade = settings.shadesByMappingQuality ? 256 | mappingQualityLevel(data.mapq[i]) : 0
            data.segments(i, includeSoftClips: settings.showSoftClips, into: &segments)
            let marksIndels = marksIndelQuality && data.keepsT0(i)
            // The read's next base, for the deletion before it.
            var afterQuery = 0
            // Taken from the alignment itself, not from whichever segments
            // survived culling, so a partial repaint draws the same shape a
            // full one does.
            let bodyLeft = scale.x(Int(data.start[i]))
            let bodyRight = scale.right(Int(data.end[i]) - 1)
            // The end the read points to is cut to a point within its last
            // aligned stretch, so the read keeps its length and its colour,
            // and a clip shown on that end carries the read on with none: a
            // point jutting past the end covered the clip's first bases and
            // read as a thing apart from the read.
            let pointsRight = !data.isReverse(i)
            let leading = Int(data.start[i] - data.drawnFrom[i])
            let trailing = Int(data.drawnTo[i] - data.end[i])
            let clippedAhead = settings.showSoftClips && (pointsRight ? trailing : leading) > 0
            let pointedEnd = clippedAhead ? nil
                : pointsRight ? segments.last(where: Self.isAligned) : segments.first(where: Self.isAligned)
            let tip = pointedEnd.flatMap { end in
                Self.tip(left: scale.x(end.referenceStart), right: scale.right(end.referenceEnd - 1),
                         height: barHeight, pointsRight: pointsRight)
            }

            let clips = data.clippedEnds(i)
            let hardLeft = clips.leading > leading
            let hardRight = clips.trailing > trailing
            if hardLeft || !settings.showSoftClips && clips.leading > 0 {
                clipMarks.appendRect(NSRect(x: bodyLeft - 2, y: y, width: 2, height: barHeight))
                clipMarks.appendRect(NSRect(x: bodyLeft - 5, y: y + 2, width: 1, height: max(2, barHeight - 4)))
            }
            if hardRight || !settings.showSoftClips && clips.trailing > 0 {
                clipMarks.appendRect(NSRect(x: bodyRight + 1, y: y, width: 2, height: barHeight))
                clipMarks.appendRect(NSRect(x: bodyRight + 5, y: y + 2, width: 1, height: max(2, barHeight - 4)))
            }

            for segment in segments {
                let operation = segment.operation
                let nextBase = afterQuery
                if segment.queryStart >= 0, segment.queryLength > 0 { afterQuery = segment.queryStart + segment.queryLength }
                let x0 = scale.x(segment.referenceStart)
                let x1 = segment.referenceEnd > segment.referenceStart ? scale.right(segment.referenceEnd - 1) : x0
                if x1 < dirtyRect.minX - 20 || x0 > dirtyRect.maxX + 20 { continue }

                if operation == .insertion, let span = columnWidths[segment.referenceStart] {
                    // Each inserted base is its letter alone, in its colour, as
                    // IGV draws an opened insertion, or its colour where no
                    // letter fits; the rest of the column is left blank.
                    let left = scale.right(segment.referenceStart - 1)
                    let shown = min(segment.queryLength, span)
                    for offset in 0..<shown {
                        let rect = scale.pixelRect(from: left + CGFloat(offset) * cell, to: left + CGFloat(offset + 1) * cell,
                                                   y: y, height: barHeight)
                        guard data.loadsSequence, settings.baseDisplay != .off else { insertionPath.appendRect(rect); continue }
                        drawBase(data.base(i, queryOffset: segment.queryStart + offset),
                                 quality: data.quality(i, queryOffset: segment.queryStart + offset), in: rect,
                                 dimmed: dimmed, fade: fade, showLetter: scale.showsLetters && barHeight >= 9,
                                 colours: baseColours, into: &baseFills, letters: &insertedLetters, path: path,
                                 style: .letterOnly)
                    }
                    if segment.queryLength > span {
                        insertionPath.appendRect(scale.pixelRect(from: x0 - 1, to: x0 + 1, y: y, height: barHeight))
                    }
                } else if operation == .insertion {
                    // Insertions have no reference width, so they are drawn as a
                    // tick between the flanking blocks, as tall as the read.
                    insertionPath.appendRect(scale.pixelRect(from: x0 - 1, to: x0 + 1, y: y, height: barHeight))
                    if marksIndels, let quality = IndelQuality.insertion((0..<segment.queryLength).lazy.map {
                        data.quality(i, queryOffset: segment.queryStart + $0)
                    }) {
                        markInsertion(at: x0, y: y, quality: quality)
                    }
                } else if operation == .referenceSkip {
                    skipPath.appendRect(scale.pixelRect(from: x0, to: x1,
                                                        y: y + barHeight / 2 - 1, height: 2))
                } else if operation.isGap {
                    deletionPath.appendRect(scale.pixelRect(from: x0, to: x1,
                                                            y: y + barHeight / 2 - 0.5, height: 1))
                    if marksIndels, operation == .deletion,
                       let quality = IndelQuality.deletion(quality: data.quality(i, queryOffset: nextBase),
                                                           t0: data.t0(i, queryOffset: nextBase)) {
                        markDeletion(from: x0, to: x1, y: y, quality: quality)
                    }
                } else if operation == .softClip {
                    if selected {
                        selectionPath.appendRect(scale.pixelRect(from: x0, to: x1, y: y, height: barHeight))
                    }
                    // A thin band marks the clip, rather than a saturated
                    // block: the band has to sit under the bases without
                    // swallowing them. Its bases show at every zoom, however
                    // many reads there are, because a clip is usually the
                    // reason for looking in the first place: with the other
                    // mismatches, they went once a base was narrower than a
                    // point among more than 200,000 reads.
                    let drawsClipBases = settings.baseDisplay != .off && data.loadsSequence && reference != nil
                        && settings.clipDetail != .band
                    let highlight = settings.highlights.softClips ? settings.highlights.softClipColour.nsColor : nil
                    // IGV draws a soft clip as its bases and nothing else: no
                    // band, no underline. The coloured run against the empty
                    // row is what marks it. A band is drawn only when the
                    // bases cannot be, which is the one case IGV never hits
                    // because it stops showing clips at that zoom.
                    if highlight == nil {
                        path(settings.clipDetail == .band ? Theme.dimText.withAlphaComponent(0.45 * colour.alphaComponent) : colour,
                             &fills)
                            .appendRect(scale.pixelRect(from: x0, to: x1, y: y, height: barHeight))
                    } else if let highlight, !drawsClipBases {
                        path(highlight.withAlphaComponent(dimmed ? 0.14 : 0.42), &fills)
                            .appendRect(scale.pixelRect(from: x0, to: x1,
                                                        y: y, height: barHeight))
                    } else if let highlight, settings.clipDetail == .mismatches {
                        // Only the mismatches are drawn, so without a faint
                        // band under them they floated off the read.
                        path(highlight.withAlphaComponent(dimmed ? 0.07 : 0.2), &fills)
                            .appendRect(scale.pixelRect(from: x0, to: x1,
                                                        y: y, height: barHeight))
                    }
                    // Blank where an insertion's column is open, as the read's
                    // aligned bases leave it: a clip inserts nothing there, and
                    // its band ran on through the column.
                    for column in scale.columns
                    where segment.referenceStart < column.position && column.position < segment.referenceEnd {
                        let gapLeft = scale.right(column.position - 1), gapRight = scale.x(column.position)
                        columnGapPath.appendRect(scale.pixelRect(from: gapLeft, to: gapRight, y: y, height: barHeight))
                    }
                    if drawsClipBases, let reference {
                        drawBases(data, i, segment: segment, scale: scale, y: y,
                                  barHeight: barHeight, reference: reference,
                                  referenceStart: shownStart,
                                  dimmed: dimmed, fade: fade,
                                  forceAll: settings.clipDetail == .all,
                                  mismatchesOnly: settings.clipDetail != .all && !showBases,
                                  colours: baseColours,
                                  into: &baseFills,
                                  letters: &mismatchLetters, path: path)
                    }
                } else {
                    let pointed = segment.referenceStart == pointedEnd?.referenceStart ? tip : nil
                    path(colour, &fills).appendRect(
                        scale.pixelRect(from: x0, to: x1, y: y, height: barHeight), within: pointed)
                    // Blank where a read inserts nothing, as in IGV.
                    for column in scale.columns
                    where segment.referenceStart < column.position && column.position < segment.referenceEnd {
                        let gapLeft = scale.right(column.position - 1), gapRight = scale.x(column.position)
                        columnGapPath.appendRect(scale.pixelRect(from: gapLeft, to: gapRight, y: y, height: barHeight))
                    }

                    if showBases || farMismatches, let reference, segment.queryStart >= 0 {
                        drawBases(data, i, segment: segment, scale: scale, y: y,
                                  barHeight: barHeight, reference: reference,
                                  referenceStart: shownStart,
                                  dimmed: dimmed, fade: fade, forceAll: false, mismatchesOnly: !showBases,
                                  colours: baseColours, into: &baseFills,
                                  letters: &mismatchLetters, path: path, tip: pointed)
                    }
                }
            }

            if bodyRight > bodyLeft {
                if let ghostHash, ghostHash == data.nameHash[i] {
                    ghostTwinPath.appendReadOutline(leftEdge: bodyLeft, rightEdge: bodyRight,
                                                    y: y, height: barHeight, tip: tip)
                }
                if selected {
                    // The body goes into the fill path in pieces, which is
                    // fine to fill and wrong to stroke. The outline is built
                    // as one closed shape, point and all.
                    selectionPath.appendReadOutline(leftEdge: bodyLeft, rightEdge: bodyRight,
                                                    y: y, height: barHeight, tip: tip)
                }
            }
        }

        if let stopped, stopped() { return false }
        Theme.connector.setFill(); connectorPath.fill()
        Theme.referenceSkip.setFill(); skipPath.fill()
        Theme.deletion.setFill(); deletionPath.fill()
        // In a fixed order: a dictionary's own order changes from one draw to
        // the next, so where reads overlapped, the one on top flickered.
        for (colour, shape) in Self.orderedFills(fills) {
            colour.setFill(); shape.fill()
            shape.texture(settings.readColours.texture)
        }
        if !unmappedPath.isEmpty {
            Theme.defaultRead.withAlphaComponent(0.3).setFill()
            unmappedPath.fill()
            Theme.dimText.withAlphaComponent(0.6).setStroke()
            unmappedPath.stroke(lineWidth: 1, dash: [3, 2])
        }
        Theme.background.setFill(); columnGapPath.fill()
        for (colour, shape) in Self.orderedFills(baseFills) { colour.setFill(); shape.fill() }
        Theme.insertion.setFill(); insertionPath.fill()
        if !indelMarks.isEmpty {
            Theme.background.setFill(); indelMarkEdges.fill()
            for (quality, shape) in indelMarks.sorted(by: { $0.key < $1.key }) {
                Theme.indelQuality(quality).setFill(); shape.fill()
            }
        }
        Theme.dimText.setFill(); clipMarks.fill()
        if !ghostTwinPath.isEmpty {
            Theme.selection.setStroke()
            ghostTwinPath.stroke(lineWidth: 1.5, dash: [3, 2])
        }

        // Drawn as a wash plus a hairline, both in the accent colour, so a
        // selected read reads as picked out rather than boxed in.
        Theme.selection.withAlphaComponent(0.22).setFill()
        selectionPath.fill()
        Theme.selection.setStroke()
        selectionPath.stroke(lineWidth: 1)
        drawMismatchLetters(mismatchLetters, rowHeight: barHeight)
        drawMismatchLetters(insertedLetters, rowHeight: barHeight, masks: insertionLetters)
        drawGroups(data, inset: inset, rowHeight: rowHeight, in: dirtyRect, labels: labelsHere)

        // Stretches downsampling thinned, marked along the top as IGV marks them.
        if !data.thinned.isEmpty {
            Theme.text.withAlphaComponent(0.55).setFill()
            for stretch in data.thinned {
                let mark = scale.pixelRect(from: scale.x(stretch.start), to: scale.x(stretch.end), y: 1, height: 3)
                if mark.intersects(dirtyRect) { mark.fill() }
            }
        }
        return true
    }

    /// Faint fills first, so the solid ones sit on top, then by colour.
    private static func orderedFills(_ fills: [NSColor: ReadPath]) -> [(NSColor, ReadPath)] {
        guard fills.count > 1 else { return fills.map { ($0.key, $0.value) } }
        // AppKit colour conversion can lock across bands. Convert once per ink.
        func rank(_ colour: NSColor) -> [CGFloat] {
            guard let rgb = colour.usingColorSpace(.sRGB) else { return [] }
            return [rgb.alphaComponent, rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        }
        return fills.map { ($0.key, $0.value, rank($0.key)) }
            .sorted { $0.2.lexicographicallyPrecedes($1.2) }.map { ($0.0, $0.1) }
    }

    /// Each group's name, with its count, in the row kept above it, and a strip
    /// of its colour down the left of its rows, so the blocks read apart.
    func drawGroups(_ data: AlignmentWindow, inset: CGFloat, rowHeight: CGFloat, in dirtyRect: NSRect,
                    labels: Bool = true) {
        for group in data.groups {
            let colour = Theme.group(group.index)
            let label = NSRect(x: 0, y: CGFloat(group.firstRow - 1) * rowHeight + inset,
                               width: width, height: rowHeight)
            let block = NSRect(x: 0, y: CGFloat(group.firstRow) * rowHeight + inset,
                               width: 3, height: CGFloat(group.rows) * rowHeight)
            guard label.union(block).intersects(dirtyRect) else { continue }
            colour.withAlphaComponent(0.12).setFill()
            label.fill()
            colour.setFill()
            block.fill()
            // Too thin a row for words keeps the band alone.
            guard labels, rowHeight >= 8 else { continue }
            let text = "\(group.name) · \(group.reads)" as NSString
            let font = Fonts.system(min(9, rowHeight - 2), .semibold, fitted: true)
            let height = text.size(withAttributes: [.font: font]).height
            text.draw(at: NSPoint(x: 8, y: label.midY - height / 2),
                      withAttributes: [.font: font, .foregroundColor: colour])
        }
    }

    /// `referenceStart` is where the reference slice begins, which is the
    /// view rather than the fetched window. Indexing it from the window's own
    /// start silently put every lookup out of range, so no base and no clip
    /// was ever drawn.
    func drawBases(_ data: AlignmentWindow, _ i: Int,
                           segment: AlignmentWindow.Segment, scale: Scale,
                           y: CGFloat, barHeight: CGFloat, reference: [UInt8],
                           referenceStart: Int,
                           dimmed: Bool, fade: Int = 0, forceAll: Bool, mismatchesOnly: Bool = false,
                           colours: ReadColours,
                           into table: inout [NSColor: ReadPath],
                           letters: inout [(NSPoint, UInt8, NSColor)],
                           path: (NSColor, inout [NSColor: ReadPath]) -> ReadPath,
                           tip: Tip? = nil) {
        // A letter needs both a wide enough column and a tall enough row to be
        // legible; below either threshold the coloured block says it better.
        let showLetter = scale.showsLetters && barHeight >= 9
            && 1 / scale.basesPerPoint >= min(15, max(8, barHeight - 2)) * 0.65

        let first = max(segment.referenceStart, referenceStart)
        let last = min(segment.referenceEnd, referenceStart + reference.count)
        guard first < last else { return }
        for referencePosition in first..<last {
            let offset = referencePosition - segment.referenceStart
            let index = referencePosition - referenceStart

            let call = data.base(i, queryOffset: segment.queryStart + offset)
            // Soft-masked reference is lowercase while read bases are not,
            // so the case is folded. Comparing raw bytes marked every base in
            // a repeat region as a mismatch.
            let matches = (call | 0x20) == (reference[index] | 0x20)
            if (mismatchesOnly || !forceAll && settings.baseDisplay != .all) && matches { continue }

            let rect = scale.pixelRect(from: scale.x(referencePosition),
                                       to: scale.right(referencePosition),
                                       y: y, height: barHeight)
            drawBase(call, quality: data.quality(i, queryOffset: segment.queryStart + offset), in: rect,
                     dimmed: dimmed, fade: fade, showLetter: showLetter, colours: colours, into: &table, letters: &letters,
                     path: path, tip: tip)
        }
    }

    /// A base's cell, cut to the read's point where it reaches into one, so
    /// a base at the end keeps the read pointed.
    func drawBase(_ call: UInt8, quality: UInt8?, in rect: NSRect, dimmed: Bool, fade: Int = 0, showLetter: Bool,
                  colours: ReadColours,
                  into table: inout [NSColor: ReadPath],
                  letters: inout [(NSPoint, UInt8, NSColor)],
                  path: (NSColor, inout [NSColor: ReadPath]) -> ReadPath,
                  style: ViewSettings.MismatchStyle? = nil, tip: Tip? = nil) {
        // Each base's colours worked out once a draw, not once a base,
        // for each of sixteen steps of its quality.
        let bucket = settings.shadeByQuality ? Self.qualityStep(quality) : 15
        let letter = Int(call) << 7 | bucket << 3 | (dimmed ? 4 : 0) | fade << 16
        // Many bases share one path. A hit needs neither colour conversion
        // nor a lookup by NSColor. The in-place comparison bypasses this cache.
        let blockOnly = !showLetter || (style ?? settings.mismatchStyle) == .backgroundOnly
        if blockOnly, !ReadColours.legacy, let shape = colours.blocks[letter] {
            shape.appendRect(rect, within: tip)
            return
        }
        // As solid as its read, when reads are shaded by MAPQ.
        let readAlpha = fade == 0 ? 1 : Self.mappingQualityAlpha(fade & 255)
        func faded(_ colour: NSColor) -> NSColor {
            readAlpha < 1 ? colour.withAlphaComponent(colour.alphaComponent * readAlpha) : colour
        }
        let colour = colours.colour(letter) {
            var colour = settings.readColours.base(call)
            if dimmed {
                colour = colour.withAlphaComponent(0.15)
            } else if bucket < 15 {
                colour = colour.withAlphaComponent(Self.qualityAlpha(bucket))
            }
            return faded(colour)
        }
        // A stored closure here retained the entire picture for every base.
        func tinted() -> NSColor {
            faded(colour.blended(withFraction: 1 - settings.readColours.baseTint, of: Theme.background) ?? colour)
        }

        // Below the legibility threshold there is no choice to make: a
        // letter nobody can read is worse than a block.
        //
        // Whether the base matches decided only whether to draw it at
        // all, higher up. It must not also decide how: keying the block
        // off it meant a soft clip drew its matching bases as saturated
        // blocks and its mismatching ones as tinted cells with letters,
        // so a clip came out as a bar chart rather than a sequence.
        if blockOnly {
            let shape = path(dimmed ? colour.withAlphaComponent(0.15) : tinted(), &table)
            if !ReadColours.legacy { colours.blocks[letter] = shape }
            shape.appendRect(rect, within: tip)
        } else if (style ?? settings.mismatchStyle) == .both {
            // Tinted cell behind the letter, so the call stays readable.
            path(colours.colour(letter | 2, tinted), &table)
                .appendRect(rect, within: tip)
            letters.append((NSPoint(x: rect.midX, y: rect.midY), call, (Theme.mode == .light ? NSColor.black : NSColor.white).withAlphaComponent(colour.alphaComponent)))
        } else {
            letters.append((NSPoint(x: rect.midX, y: rect.midY), call, colour))
        }
    }

    /// A read's pointed end: where the point starts, at the read's full
    /// height, and its apex, at the end of the read's alignment.
    struct Tip {
        let base: CGFloat
        let apex: CGFloat
    }

    /// The point at the end of an aligned stretch from `left` to `right`: as
    /// long as half the bar is high and never more than half the stretch, so
    /// it reads as a direction rather than a ragged edge; nil with no room.
    static func tip(left: CGFloat, right: CGFloat, height: CGFloat, pointsRight: Bool) -> Tip? {
        let length = min(height * 0.55, (right - left) * 0.5)
        guard length >= 2 else { return nil }
        return pointsRight ? Tip(base: right - length, apex: right) : Tip(base: left + length, apex: left)
    }

    /// What a read's body is drawn from: its aligned stretches, not its
    /// clips, insertions, deletions or skips.
    static func isAligned(_ segment: AlignmentWindow.Segment) -> Bool {
        segment.operation != .softClip && segment.operation != .insertion && !segment.operation.isGap
    }

    static let farMismatchReads = 200_000

    /// A base's quality as one of sixteen steps of IGV's ramp: 0 below Q5,
    /// 15 from Q20 or with no quality, and each quality between a step.
    static func qualityStep(_ quality: UInt8?) -> Int {
        guard let quality, quality < 20 else { return 15 }
        return quality < 5 ? 0 : Int(quality) - 5
    }

    /// How opaque a base at that step is: a tenth at 0, whole at 15.
    static func qualityAlpha(_ step: Int) -> CGFloat {
        step >= 15 ? 1 : 0.1 + 0.9 * CGFloat(step) / 15
    }

    /// Colour rules follow IGV: grey by default, with each colour-by mode
    /// reproducing IGV's own palette for that mode.
    func colourFor(_ data: AlignmentWindow, _ i: Int) -> NSColor {
        var colour = ruleColour(data, i) ?? schemeColour(data, i)
        // Whatever coloured it, a read's MAPQ shades it, as IGV shades an
        // alignment once it is coloured: a read placed anywhere at all never
        // looks as sure as one placed once.
        if settings.shadesByMappingQuality {
            colour = Self.mappingQualityShaded(colour, level: mappingQualityLevel(data.mapq[i]))
        }
        return colour
    }

    /// The colour a colour rule gives the read, when one picks it.
    private func ruleColour(_ data: AlignmentWindow, _ i: Int) -> NSColor? {
        // A tag rule is an explicit instruction about this read, so it beats
        // the general colour scheme. The rules were being evaluated and the
        // match recorded, but nothing ever read it back.
        // A colour expression computes a colour for this read specifically,
        // so it wins over the rule's own fixed one.
        if let computed = data.expressionColour(for: i) {
            return NSColor(srgbRed: computed.red, green: computed.green,
                           blue: computed.blue, alpha: 1)
        }
        if let matched = data.rule(for: i), matched < data.ruleColours.count {
            let rgb = data.ruleColours[matched]
            return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        }
        return nil
    }

    /// The read's colour as Colour by gives it, R1 and R2 alike: R2 a shade
    /// lighter read as a lower MAPQ, which is what a read's shade says.
    private func schemeColour(_ data: AlignmentWindow, _ i: Int) -> NSColor {
        var colour: NSColor
        switch settings.colourBy {
        case .none:
            // Every read, a supplementary too: drawn blue, it passed for a reverse read.
            colour = Theme.defaultRead
        case .group:
            let group = data.groupOf.indices.contains(i) ? Int(data.groupOf[i]) : -1
            colour = group >= 0 ? Theme.group(group) : Theme.defaultRead
        case .strand:
            colour = data.isReverse(i) ? settings.readColours.reverse.nsColor : settings.readColours.forward.nsColor
        case .fragmentStrand:
            colour = data.isReverseFragment(i) ? settings.readColours.reverse.nsColor : settings.readColours.forward.nsColor
        case .realignment:
            if let verdict = settings.realignmentVerdicts[data.nameHash[i]] {
                colour = Theme.verdict(verdict)
            } else {
                colour = Theme.defaultRead.withAlphaComponent(0.5)
            }
        case .insertSize:
            colour = insertSizeColour(data, i) ?? Theme.defaultRead
        case .pairOrientation:
            colour = orientationColour(data, i) ?? Theme.defaultRead
        case .consensus:
            colour = [Theme.defaultRead, Theme.simplex, Theme.duplex][Self.consensusKind(data, i)]
        }
        return colour
    }

    /// Not a consensus read, 0; one from a single strand's copies, 1; or from
    /// both strands', 2: by Redux's UT tag, DUAL or SINGLE, else by fgbio's
    /// aD and bD, the copies of each strand behind it.
    static func consensusKind(_ data: AlignmentWindow, _ i: Int) -> Int {
        if let kind = data.tagText["UT"].flatMap({ $0.indices.contains(i) ? $0[i] : nil }) {
            if kind == "DUAL" { return 2 }
            if kind == "SINGLE" { return 1 }
        }
        func copies(_ tag: String) -> Double {
            guard let values = data.tagNumber[tag], values.indices.contains(i), !values[i].isNaN else { return 0 }
            return values[i]
        }
        let a = copies("aD"), b = copies("bD")
        return a > 0 && b > 0 ? 2 : a > 0 || b > 0 ? 1 : 0
    }

    func mappingQualityLevel(_ mapq: UInt8) -> Int {
        Self.mappingQualityLevel(Int(mapq), shade: settings.mappingQualityShade,
                                 lowStandsOut: settings.shadeBy == .mappingQualityLow)
    }

    /// Where a read's MAPQ sits in the shading, 0 to 255: 0 at or below the
    /// low end set under Shade by, MAPQ 0 among them, 255 from its high end,
    /// the read's own colour, and a straight gradient between, so two reads of
    /// different MAPQ in the range never share a shade. In 15 steps, MAPQ 0, 1
    /// and 2 were one colour, 3 to 6 the next. A read is always filled: MAPQ
    /// 0 drawn as an outline, as IGV draws it, read as a box, not a read.
    /// With low standing out it runs the other way, as IGV's Mapping quality
    /// low does.
    static func mappingQualityLevel(_ mapq: Int, shade: MappingQualityShade, lowStandsOut: Bool) -> Int {
        let level: Int
        if shade.high > shade.low {
            let fraction = Double(mapq - shade.low) / Double(shade.high - shade.low)
            level = Int((min(1, max(0, fraction)) * 255).rounded())
        } else {
            level = mapq >= shade.high ? 255 : 0
        }
        return lowStandsOut ? 255 - level : level
    }

    /// How solid a read is at a level: a third at its palest, so it is still
    /// plainly there, and whole at 255. Faded from a sixth, the palest reads
    /// all but vanished.
    static func mappingQualityAlpha(_ level: Int) -> CGFloat {
        0.33 + 0.67 * CGFloat(min(255, max(0, level))) / 255
    }

    /// A read's colour at a level: its own at 255, and below it paler, its
    /// hue kept, so MAPQ 0 is the palest shade of the read's own colour and
    /// its strand still shows; greyed to a fifth of its hue, it read as grey.
    /// Mixed with the background, not see-through: reads never overlap, so it
    /// looks the same, and a see-through read's edges came out as much as 52
    /// shades apart drawn in bands and drawn whole.
    static func mappingQualityShaded(_ colour: NSColor, level: Int) -> NSColor {
        guard level < 255, let rgb = colour.usingColorSpace(.sRGB),
              let ground = Theme.background.usingColorSpace(.sRGB) else { return colour }
        let strength = rgb.alphaComponent * mappingQualityAlpha(level)
        func shade(_ channel: CGFloat, over under: CGFloat) -> CGFloat {
            under + (channel - under) * strength
        }
        return NSColor(srgbRed: shade(rgb.redComponent, over: ground.redComponent),
                       green: shade(rgb.greenComponent, over: ground.greenComponent),
                       blue: shade(rgb.blueComponent, over: ground.blueComponent), alpha: 1)
    }

    /// What colourFor gives a read turns on these and nothing else: the
    /// same number for every read that takes the same colour, so it can be
    /// worked out once for all of them, or nil for a colour computed for this
    /// read alone.
    func colourKind(_ data: AlignmentWindow, _ i: Int) -> Int? {
        if data.expressionColour(for: i) != nil { return nil }
        let shade = settings.shadesByMappingQuality ? 256 | mappingQualityLevel(data.mapq[i]) : 0
        if let matched = data.rule(for: i), matched < data.ruleColours.count { return (-1 - matched) << 10 | shade }
        let scheme: Int
        switch settings.colourBy {
        case .none:
            scheme = 0
        case .group:
            scheme = (data.groupOf.indices.contains(i) ? Int(data.groupOf[i]) : -1) + 1
        case .strand:
            scheme = data.isReverse(i) ? 1 : 0
        case .fragmentStrand:
            scheme = data.isReverseFragment(i) ? 1 : 0
        case .realignment:
            scheme = settings.realignmentVerdicts[data.nameHash[i]]
                .flatMap { BatchRealigner.Verdict.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        case .insertSize:
            scheme = insertSizeKind(data, i)
        case .pairOrientation:
            scheme = orientationKind(data, i)
        case .consensus:
            scheme = Self.consensusKind(data, i)
        }
        return scheme << 10 | shade
    }

    /// IGV: small inserts dark blue, large inserts red; a mate on another
    /// chromosome in that chromosome's colour, and an inversion's pair teal.
    func insertSizeColour(_ data: AlignmentWindow, _ i: Int) -> NSColor? {
        switch insertSizeKind(data, i) {
        case 1: Theme.smallInsert
        case 2: Theme.largeInsert
        case 3: Theme.inversion
        case let kind where kind > 100: Theme.chromosome(kind - 100)
        default: nil
        }
    }

    /// None, small, large or an inversion, or 100 and the mate's chromosome.
    private func insertSizeKind(_ data: AlignmentWindow, _ i: Int) -> Int {
        guard data.isPaired(i), data.hasMappedMate(i) else { return 0 }
        if data.mateTid[i] != data.tidOfWindow {
            let tid = Int(data.mateTid[i])
            let chromosome = settings.chromosomeOfTid.indices.contains(tid) ? Int(settings.chromosomeOfTid[tid]) : 0
            return chromosome > 0 ? 100 + chromosome : 2
        }
        if data.isReverse(i) == data.isMateReverse(i) { return 3 }
        let size = abs(Int(data.insertSize[i]))
        if size == 0 { return 0 }
        if size < settings.insertLimits.small { return 1 }
        if size > settings.insertLimits.large { return 2 }
        return 0
    }

    /// IGV: RL green, RR blue, LL teal, and the expected FR left grey.
    func orientationColour(_ data: AlignmentWindow, _ i: Int) -> NSColor? {
        switch orientationKind(data, i) {
        case 1: Theme.orientationRR
        case 2: Theme.orientationLL
        case 3: Theme.orientationRL
        default: nil
        }
    }

    /// Expected, RR, LL or RL, as the pair-orientation groups tell it, so a
    /// colour and a group never disagree. A mate on another contig faces no
    /// way here, as in IGV: the insert size colouring shows those.
    private func orientationKind(_ data: AlignmentWindow, _ i: Int) -> Int {
        switch data.pairFacing(i) {
        case .outward: 3
        case .sameStrand: data.isReverse(i) ? 1 : 2
        case .inward, .mateElsewhere, .unpaired: 0
        }
    }

    /// Mismatch letters, drawn last so they sit above every fill.
    /// The groups' names alone, for a view to draw over a picture drawn in
    /// the background without them. On the main thread only.
    func drawGroupLabels(in dirtyRect: NSRect) {
        let rowHeight = settings.rowHeight.points
        guard rowHeight >= 8 else { return }
        for group in data.groups {
            let label = NSRect(x: 0, y: CGFloat(group.firstRow - 1) * rowHeight + inset, width: width, height: rowHeight)
            guard label.intersects(dirtyRect) else { continue }
            let text = "\(group.name) · \(group.reads)" as NSString
            let font = Fonts.system(min(9, rowHeight - 2), .semibold, fitted: true)
            let height = text.size(withAttributes: [.font: font]).height
            text.draw(at: NSPoint(x: 8, y: label.midY - height / 2),
                      withAttributes: [.font: font, .foregroundColor: Theme.group(group.index)])
        }
    }

    func drawMismatchLetters(_ letters: [(NSPoint, UInt8, NSColor)],
                                     rowHeight: CGFloat, masks: LetterMasks? = nil) {
        guard !letters.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let masks = masks ?? self.letters
        var inks: [ObjectIdentifier: CGColor] = [:]
        for (centre, call, colour) in letters {
            let ink = inks[ObjectIdentifier(colour)] ?? colour.cgColor
            inks[ObjectIdentifier(colour)] = ink
            masks.draw(call, centredAt: centre, colour: ink, in: context)
        }
    }

}

extension PathPieces {
    /// A rect less whatever of it lies outside a read's point, where it
    /// reaches into one: the read's last aligned stretch is cut to its point
    /// this way, and so is each base's cell there, so a base at the end
    /// keeps the read pointed.
    func appendRect(_ rect: NSRect, within tip: ReadsPicture.Tip?) {
        guard let tip else { appendRect(rect); return }
        let low = min(tip.base, tip.apex), high = max(tip.base, tip.apex)
        guard rect.maxX > low, rect.minX < high else { appendRect(rect); return }
        // Short of the point, the whole rect.
        if tip.apex > tip.base, rect.minX < tip.base {
            appendRect(NSRect(x: rect.minX, y: rect.minY, width: tip.base - rect.minX, height: rect.height))
        } else if tip.apex < tip.base, rect.maxX > tip.base {
            appendRect(NSRect(x: tip.base, y: rect.minY, width: rect.maxX - tip.base, height: rect.height))
        }
        // Within it, as tall as the point is at each side.
        let from = max(rect.minX, low), to = min(rect.maxX, high)
        guard to > from else { return }
        func half(_ x: CGFloat) -> CGFloat { rect.height / 2 * abs(tip.apex - x) / abs(tip.apex - tip.base) }
        move(to: NSPoint(x: from, y: rect.midY - half(from)))
        line(to: NSPoint(x: to, y: rect.midY - half(to)))
        line(to: NSPoint(x: to, y: rect.midY + half(to)))
        line(to: NSPoint(x: from, y: rect.midY + half(from)))
        close()
    }

    /// The read's whole silhouette as one closed path, its point within it.
    ///
    /// Used for the selection outline, where a stroke has to trace the shape
    /// the read is drawn as rather than any one piece of it.
    func appendReadOutline(leftEdge: CGFloat, rightEdge: CGFloat, y: CGFloat, height: CGFloat,
                           tip: ReadsPicture.Tip?) {
        guard let tip else {
            appendRect(NSRect(x: leftEdge, y: y, width: rightEdge - leftEdge, height: height))
            return
        }
        let middle = y + height / 2
        let bottom = y + height
        let back = tip.apex > tip.base ? leftEdge : rightEdge
        move(to: NSPoint(x: back, y: y))
        line(to: NSPoint(x: tip.base, y: y))
        line(to: NSPoint(x: tip.apex, y: middle))
        line(to: NSPoint(x: tip.base, y: bottom))
        line(to: NSPoint(x: back, y: bottom))
        close()
    }
}

/// Colours made once a draw and kept by kind. Making one blends or converts
/// it under a lock AppKit shares across threads, which a colour made for
/// every read turned into the bands' queue.
/// `legacy` makes every colour afresh, as before, for a check to hold the two
/// to each other.
final class ReadColours {
    nonisolated(unsafe) static var legacy = false
    private var made: [Int: NSColor] = [:]
    var blocks: [Int: ReadPath] = [:]

    func colour(_ kind: Int, _ make: () -> NSColor) -> NSColor {
        if Self.legacy { return make() }
        if let known = made[kind] { return known }
        let colour = make()
        made[kind] = colour
        return colour
    }
}

/// Draws a picture of the reads off the main thread into one bitmap, for the
/// view to show once it is done.
///
/// The bitmap is cut into bands of rows, drawn at once on several cores, each
/// through a context set up as the view's own is, flipped and at the screen's
/// scale. A pixel can come out one shade from the view drawing itself, never
/// more: Core Graphics fills a pixel by what else is in the path, its bounds
/// among it, and a band holds fewer reads than the whole. Every read lands
/// where it does in place, in the same colour; `rendercheck` holds the two
/// to one another.
enum ReadsRenderer {
    /// Drawing in the background, and the size of window it starts at:
    /// below it a draw takes a couple of milliseconds, and is done in place.
    nonisolated(unsafe) static var enabled = true
    static let backgroundFrom = 2_000

    /// Runs `body` with every read view drawing in place: for a picture of
    /// the window, which has to show the reads whole even while a render is
    /// on its way.
    @MainActor
    static func inPlace<T>(_ body: () -> T) -> T {
        let was = enabled
        enabled = false
        defer { enabled = was }
        return body()
    }

    /// `rect`, in view points with whole pixels at its edges, at `scale`
    /// pixels a point, over `background`, in `space`, on up to `threads`
    /// cores. Nil when `stopped` said to stop first.
    static func render(_ picture: ReadsPicture, rect: NSRect, scale: CGFloat, space: CGColorSpace,
                       background: NSColor, threads: Int = NativeThreads.interactive,
                       stopped: (@Sendable () -> Bool)? = nil) -> CGImage? {
        let width = Int((rect.width * scale).rounded()), height = Int((rect.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        // Each band draws into its own rows of the bitmap.
        nonisolated(unsafe) let bytes = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * height, alignment: 64)
        // The groups' names are left to the view, drawn over this on the main thread.
        var unlabelled = picture
        unlabelled.labelsHere = false
        let picture = unlabelled
        let bands = Self.bands(of: picture, rect: rect, scale: scale, height: height, count: threads)
        let drawn = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: bands.count) { index in
            let rows = bands[index]
            guard let context = CGContext(data: bytes + rows.lowerBound * bytesPerRow, width: width,
                                          height: rows.count, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // The band's own pixel rows, in view points, y down.
            let top = rect.minY + CGFloat(rows.lowerBound) / scale
            context.translateBy(x: 0, y: CGFloat(rows.count))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -rect.minX, y: -top)
            let band = NSRect(x: rect.minX, y: top, width: rect.width, height: CGFloat(rows.count) / scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            background.setFill()
            band.fill()
            // The rows either side are drawn too, cut off at the band's edge,
            // so whatever crosses from one band into the next is drawn in both.
            let reach = picture.settings.rowHeight.points
            if picture.draw(in: band.insetBy(dx: 0, dy: -reach), stopped: stopped) {
                drawn.withLock { $0 += 1 }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard drawn.withLock({ $0 }) == bands.count else {
            bytes.deallocate()
            return nil
        }

        guard let provider = CGDataProvider(dataInfo: nil, data: bytes, size: bytesPerRow * height,
                                            releaseData: { _, data, _ in data.deallocate() }) else {
            bytes.deallocate()
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// `image`, a render of `rect`, with the groups' names drawn over it as
    /// the view draws them over a render it shows. On the main thread.
    @MainActor
    static func addingLabels(_ image: CGImage, picture: ReadsPicture, rect: NSRect, scale: CGFloat,
                             space: CGColorSpace) -> CGImage? {
        guard !picture.data.groups.isEmpty else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        picture.drawGroupLabels(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// The bitmap's pixel rows cut where rows of reads start, into up to
    /// `count` bands of about as many reads each: the top rows are the
    /// fullest, so bands of equal height would leave most cores waiting.
    static func bands(of picture: ReadsPicture, rect: NSRect, scale: CGFloat, height: Int,
                      count: Int) -> [Range<Int>] {
        let data = picture.data
        let rowHeight = picture.settings.rowHeight.points
        guard count > 1, rowHeight > 0, data.rowCount > 1 else { return [0..<height] }
        /// Where row `row` starts, in the bitmap's pixel rows.
        func top(_ row: Int) -> Int {
            Int((((CGFloat(row) * rowHeight + picture.inset).rounded() - rect.minY) * scale).rounded())
        }
        let first = max(0, Int(((rect.minY - picture.inset) / rowHeight).rounded(.down)))
        let last = min(data.rowCount - 1, Int(((rect.maxY - picture.inset) / rowHeight).rounded(.up)))
        guard first < last else { return [0..<height] }
        let total = data.readIndices(inRows: first...last).count
        guard total > 0 else { return [0..<height] }
        var cuts = [0]
        var sum = 0
        for row in first..<last {
            sum += data.readIndices(inRows: row...row).count
            guard sum * count >= total * cuts.count else { continue }
            let cut = top(row + 1)
            if cut > cuts[cuts.count - 1], cut < height { cuts.append(cut) }
        }
        cuts.append(height)
        return zip(cuts, cuts.dropFirst()).map { $0..<$1 }
    }
}

/// The letters bases are drawn with, each a mask made once on the main
/// thread, so a picture drawn on other threads never lays out text. Core Text,
/// laying out with the same font on several threads at once, threw ("attempt
/// to insert nil object") and REX crashed.
final class LetterMasks: @unchecked Sendable {
    private struct Mask {
        let image: CGImage
        /// The letter's size in points, as drawing it as text gives it.
        let size: NSSize
    }
    private let masks: [UInt8: Mask]
    private let scale: CGFloat
    /// Space round each letter, so no edge of it is cut off.
    private static let pad: CGFloat = 1

    @MainActor private static var made: [String: LetterMasks] = [:]

    /// The letters for a bar this tall, at this many pixels a point.
    @MainActor
    static func cached(barHeight: CGFloat, scale: CGFloat) -> LetterMasks {
        cached(font: Theme.baseLetterFont(barHeight: barHeight), scale: scale)
    }

    /// The letters in a font, at this many pixels a point.
    @MainActor
    static func cached(font: NSFont, scale: CGFloat) -> LetterMasks {
        let key = "\(font.fontName) \(font.pointSize)@\(scale)"
        if let found = made[key] { return found }
        let letters = LetterMasks(font: font, scale: scale)
        made[key] = letters
        return letters
    }

    /// Every letter a base call can be, and the reference's soft-masked ones.
    @MainActor
    private init(font: NSFont, scale: CGFloat) {
        self.scale = scale
        var masks: [UInt8: Mask] = [:]
        for letter in "=ACMGRSVTWYHKDBNacgtn".utf8 {
            let text = String(UnicodeScalar(letter)) as NSString
            let size = text.size(withAttributes: [.font: font])
            let width = Int(((size.width + 2 * Self.pad) * scale).rounded(.up))
            let height = Int(((size.height + 2 * Self.pad) * scale).rounded(.up))
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
            // White where the letter is: a mask's light parts are what paints.
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            text.draw(at: NSPoint(x: Self.pad, y: Self.pad), withAttributes: [.font: font, .foregroundColor: NSColor.white])
            NSGraphicsContext.restoreGraphicsState()
            if let image = context.makeImage() { masks[letter] = Mask(image: image, size: size) }
        }
        self.masks = masks
    }

    /// Draws `letter` in `colour` centred on `centre`, where text drawn there
    /// would sit, in a context that runs down the page; on any thread.
    func draw(_ letter: UInt8, centredAt centre: NSPoint, colour: CGColor, in context: CGContext) {
        guard let mask = masks[letter] ?? masks[UInt8(ascii: "N")] else { return }
        // On whole pixels, so the letter is not smeared between them.
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let rect = CGRect(x: snap(centre.x - mask.size.width / 2 - Self.pad),
                          y: snap(centre.y - mask.size.height / 2 - Self.pad),
                          width: CGFloat(mask.image.width) / scale, height: CGFloat(mask.image.height) / scale)
        context.saveGState()
        // The view runs down the page and an image up it, so it is turned over.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let own = CGRect(origin: .zero, size: rect.size)
        context.clip(to: own, mask: mask.image)
        context.setFillColor(colour)
        context.fill(own)
        context.restoreGState()
    }
}
