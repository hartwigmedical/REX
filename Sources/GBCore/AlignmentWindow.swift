import Foundation
#if canImport(os)
import os
#endif
import CHTSlib

/// Reads for one visible interval, stored as parallel arrays.
///
/// Nothing is boxed per read: fixed fields live in `ContiguousArray`s and the
/// variable payload (CIGAR operations, and the 4-bit sequence exactly as htslib
/// stores it) lives in two shared arenas addressed by offset.
public struct AlignmentWindow: Sendable {

    /// CIGAR operations, exposed so the UI layer never has to import htslib.
    public enum CigarOperation: Sendable {
        case match, insertion, deletion, referenceSkip, softClip, hardClip, pad, equal, diff, other

        init(_ raw: UInt32) {
            switch Int32(raw) {
            case BAM_CMATCH: self = .match
            case BAM_CINS: self = .insertion
            case BAM_CDEL: self = .deletion
            case BAM_CREF_SKIP: self = .referenceSkip
            case BAM_CSOFT_CLIP: self = .softClip
            case BAM_CHARD_CLIP: self = .hardClip
            case BAM_CPAD: self = .pad
            case BAM_CEQUAL: self = .equal
            case BAM_CDIFF: self = .diff
            default: self = .other
            }
        }

        /// A gap drawn as a thin line rather than a filled block.
        public var isGap: Bool { self == .deletion || self == .referenceSkip }

        public var letter: String {
            switch self {
            case .match: "M"; case .insertion: "I"; case .deletion: "D"
            case .referenceSkip: "N"; case .softClip: "S"; case .hardClip: "H"
            case .pad: "P"; case .equal: "="; case .diff: "X"; case .other: "?"
            }
        }
    }

    public struct Segment: Sendable {
        public let referenceStart: Int
        public let referenceEnd: Int
        public let queryStart: Int
        public let operation: CigarOperation
        public var queryLength = 0
    }

    public private(set) var locus: Locus
    /// Different for every window a fetch builds, and the same for every copy
    /// of one, so a view can tell a new window from the one it has.
    public private(set) var serial = 0
    private static let serials = OSAllocatedUnfairLock(initialState: 0)

    public private(set) var start: ContiguousArray<Int32> = []
    public private(set) var end: ContiguousArray<Int32> = []
    public private(set) var mapq: ContiguousArray<UInt8> = []
    public private(set) var flag: ContiguousArray<UInt16> = []
    public private(set) var insertSize: ContiguousArray<Int32> = []
    public private(set) var mateTid: ContiguousArray<Int32> = []
    public private(set) var matePosition: ContiguousArray<Int32> = []
    public private(set) var nameHash: ContiguousArray<UInt64> = []
    public private(set) var row: ContiguousArray<Int32> = []

    /// Where each read's operations start in the arena. An Int, as are the
    /// other offsets: a deep view holds more bases than an Int32 counts.
    private(set) var cigarOffset: ContiguousArray<Int> = []
    private(set) var cigarCount: ContiguousArray<Int32> = []
    private(set) var cigarArena: ContiguousArray<UInt32> = []
    /// Each read's drawn span, clips included, as drawnStart and drawnEnd
    /// give it: what packing places, and what drawing passes over when it
    /// lies wholly off to the side.
    public private(set) var drawnFrom: ContiguousArray<Int32> = []
    public private(set) var drawnTo: ContiguousArray<Int32> = []

    private(set) var sequenceOffset: ContiguousArray<Int> = []
    private(set) var sequenceLength: ContiguousArray<Int32> = []
    private(set) var sequenceArena: ContiguousArray<UInt8> = []
    /// Each base's quality, Phred, a byte a base, from each read's offset.
    private(set) var qualityOffset: ContiguousArray<Int> = []
    private(set) var qualityArena: ContiguousArray<UInt8> = []
    /// An Ultima read's t0, Phred, a byte a base, from each read's offset, for
    /// a read with an insertion or a deletion, whose marks are drawn from it.
    /// Its length is 0 for any other read.
    private(set) var t0Offset: ContiguousArray<Int> = []
    private(set) var t0Length: ContiguousArray<Int32> = []
    private(set) var t0Arena: ContiguousArray<UInt8> = []

    /// Values for the tags the active rules asked for, one entry per read.
    /// Only requested tags are parsed, so an unused tag costs nothing.
    public private(set) var tagText: [String: [String?]] = [:]
    public private(set) var tagNumber: [String: ContiguousArray<Double>] = [:]
    /// Index into the rule list that coloured each read, or -1.
    public private(set) var ruleMatch: ContiguousArray<Int32> = []
    /// Colour of each active rule, packed so the window carries everything the
    /// renderer needs without reaching back for the rule list.
    public private(set) var ruleColours: [(red: Double, green: Double, blue: Double)] = []
    /// Colours produced per read by a colour expression, and the index into
    /// them. Separate from ruleColours because these vary read by read.
    public private(set) var perReadColour: ContiguousArray<Int32> = []
    public private(set) var perReadPalette: [(red: Double, green: Double, blue: Double)] = []

    /// A colour an expression computed for this read, if any.
    public func expressionColour(for index: Int) -> (red: Double, green: Double, blue: Double)? {
        guard index < perReadColour.count, perReadColour[index] >= 0,
              Int(perReadColour[index]) < perReadPalette.count else { return nil }
        return perReadPalette[Int(perReadColour[index])]
    }

    public private(set) var rowCount: Int = 0
    /// Rows at the top occupied by pinned reads, followed by one blank spacer row.
    public private(set) var pinnedRowCount: Int = 0
    /// The blocks the reads were grouped into, top to bottom, when grouped.
    public private(set) var groups: [Group] = []
    /// Per read, the group it is in, or -1.
    public private(set) var groupOf: ContiguousArray<Int8> = []
    public private(set) var coverage: [Int32] = []
    /// What the opened SV said for grouping by junction evidence, as the
    /// window was packed: the tolerance, and each line's other end, by tid.
    var junctionTolerance = 3
    var partners: [Int: (tid: Int32, position: Int)] = [:]
    /// Whether the sequence arena was populated for this window.
    public private(set) var loadsSequence: Bool = true
    public private(set) var totalFetched: Int = 0
    /// Reads left out when a caller explicitly sets a safety ceiling.
    public internal(set) var omitted: Int = 0
    /// Stretches downsampling thinned, and how many reads it hid in each.
    public private(set) var thinned: [Thinned] = []
    /// The reads in the span the window does not hold: those the filters
    /// left out, unmapped mates while they are not shown, and those
    /// downsampling thinned. Only where each lies, its MAPQ and its kind, for
    /// the Filter panel to count what each of its choices hides.
    public private(set) var leftOut = LeftOut()

    /// A stretch of `Downsampling.window` bases whose reads were thinned.
    public struct Thinned: Sendable, Equatable {
        public let start: Int
        public let end: Int
        public let hidden: Int
    }

    /// Reads downsampling hid, in all.
    public var hiddenByDownsampling: Int { thinned.reduce(0) { $0 + $1.hidden } }

    public var alleles: AlleleCounts?

    public var topQuality: Int? {
        qualityArena.lazy.filter { $0 != 0xFF }.max().map(Int.init)
    }

    public func withAlleles(minimumQuality: Int = 0) -> AlignmentWindow {
        var copy = self
        copy.alleles = alleleCounts(minimumQuality: minimumQuality)
        return copy
    }

    public var count: Int { start.count }

    /// Reference id of the contig this window is on, for mate comparisons.
    public var tidOfWindow: Int32 = -1
    /// Contig names and read groups' libraries, for colour rules' rnext and
    /// library.
    var expressionHeader = ExpressionHeader()

    public func isReverse(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FREVERSE) != 0 }
    public func isSecondary(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FSECONDARY) != 0 }
    public func isSupplementary(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FSUPPLEMENTARY) != 0 }
    public func isPaired(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FPAIRED) != 0 }
    public func isDuplicate(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FDUP) != 0 }
    public func isMateReverse(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FMREVERSE) != 0 }
    public func isFirstInPair(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FREAD1) != 0 }
    public func hasMappedMate(_ i: Int) -> Bool {
        flag[i] & UInt16(BAM_FMUNMAP) == 0 && mateTid[i] >= 0
    }

    /// Whether the fragment a read is from lies on the reverse strand, as
    /// IGV's first-of-pair strand has it: R1's own strand, so R2 takes its
    /// mate's, or the other way to its own with its mate unplaced. An
    /// unpaired read is a fragment of its own.
    public func isReverseFragment(_ i: Int) -> Bool {
        guard isPaired(i), !isFirstInPair(i) else { return isReverse(i) }
        return hasMappedMate(i) ? isMateReverse(i) : !isReverse(i)
    }

    /// A primary record of a pair, which viewing as pairs draws on one row
    /// with its mate. Supplementary and secondary records take rows of their own.
    public func sharesRowWithMate(_ i: Int) -> Bool {
        isPaired(i) && !isSecondary(i) && !isSupplementary(i) && !isUnmapped(i)
    }

    /// The unmapped half of a half-mapped pair, placed at its mate's position.
    public func isUnmapped(_ i: Int) -> Bool { flag[i] & UInt16(BAM_FUNMAP) != 0 }

    /// Where the mate starts, when it lies further along this reference.
    public func mateAhead(_ i: Int) -> Int32? {
        hasMappedMate(i) && mateTid[i] == tidOfWindow && matePosition[i] > end[i] ? matePosition[i] : nil
    }

    /// Reference-consuming blocks of a read, split at insertions and deletions.
    ///
    /// With `includeSoftClips`, clipped bases are projected onto the reference
    /// either side of the alignment so they can be drawn where the aligner
    /// would have placed them.
    /// The span a read occupies on screen, clips included.
    ///
    /// Soft clipped bases are drawn where the aligner would have put them,
    /// outside the aligned span, so packing on the aligned span alone lets a
    /// clip run over the read in the next column.
    public func drawnStart(_ i: Int) -> Int32 { start[i] - Int32(leadingClip(i)) }
    public func drawnEnd(_ i: Int) -> Int32 { end[i] + Int32(trailingClip(i)) }

    func operations(_ i: Int) -> ArraySlice<UInt32> {
        let base = cigarOffset[i]
        return cigarArena[base..<base + Int(cigarCount[i])]
    }

    public func leadingClip(_ i: Int) -> Int { Cigar.softClips(operations(i)).leading }
    public func trailingClip(_ i: Int) -> Int { Cigar.softClips(operations(i)).trailing }

    public func segments(_ i: Int, includeSoftClips: Bool = false) -> [Segment] {
        var result: [Segment] = []
        segments(i, includeSoftClips: includeSoftClips, into: &result)
        return result
    }

    /// Reuse one buffer across the reads in a drawing band.
    public func segments(_ i: Int, includeSoftClips: Bool, into result: inout [Segment]) {
        result.removeAll(keepingCapacity: true)
        place(i, softClips: includeSoftClips) { segment in
            result.append(segment)
            return true
        }
    }

    /// Where each of a read's operations sits on the reference, in order, as
    /// REX draws it. This is the one place that decides where a soft clipped
    /// base goes: the drawing, the base under the pointer and Sort by base
    /// all read it from here. A clip leads when only operations that take no
    /// place come before it, as Cigar.softClips counts it, and ends where the
    /// alignment starts; any other starts where the alignment has reached.
    /// Without `softClips`, a clip takes no place. `body` returns false to stop.
    @inline(__always)
    func place(_ i: Int, softClips: Bool, _ body: (Segment) -> Bool) {
        var reference = Int(start[i])
        var query = 0
        var leading = true
        let base = cigarOffset[i]
        for op in 0..<Int(cigarCount[i]) {
            let packed = cigarArena[base + op]
            let raw = gb_cigar_op(packed)
            let operation = CigarOperation(raw)
            let length = Int(gb_cigar_oplen(packed))
            let type = gb_cigar_type(raw)
            let consumesReference = type & 2 != 0
            let consumesQuery = type & 1 != 0
            let wasLeading = leading
            if type != 0 { leading = false }

            if operation == .softClip {
                if softClips {
                    let clipStart = wasLeading ? reference - length : reference
                    guard body(Segment(referenceStart: clipStart, referenceEnd: clipStart + length,
                                       queryStart: query, operation: .softClip, queryLength: length)) else { return }
                }
                query += length
                continue
            }

            if operation == .insertion {
                guard body(Segment(referenceStart: reference, referenceEnd: reference,
                                   queryStart: query, operation: .insertion, queryLength: length)) else { return }
                query += length
                continue
            }

            if consumesReference {
                guard body(Segment(referenceStart: reference,
                                   referenceEnd: reference + length,
                                   queryStart: consumesQuery ? query : -1,
                                   operation: operation,
                                   queryLength: consumesQuery ? length : 0)) else { return }
                reference += length
            }
            if consumesQuery { query += length }
        }
    }

    /// What a read has at a reference position, as it is drawn: with
    /// `softClips` as the view shows them.
    public func point(_ i: Int, at position: Int, softClips: Bool = true) -> ReadPoint? {
        var found: ReadPoint?
        place(i, softClips: softClips) { segment in
            guard segment.operation != .insertion, position >= segment.referenceStart,
                  position < segment.referenceEnd else { return true }
            switch segment.operation {
            case .match, .equal, .diff, .softClip:
                found = .base(position: position, queryOffset: segment.queryStart + position - segment.referenceStart,
                              clipped: segment.operation == .softClip)
            case .deletion:
                found = .deletion(position: position)
            default:
                break
            }
            return false
        }
        return found
    }

    public func insertionSites(in view: Locus, minimumReads: Int = 2, share: Double = 0.05,
                               cap: Int = 30) -> [(position: Int, width: Int)] {
        insertionCounts(in: view, cap: cap).compactMap { site in
            Self.recurs(reads: site.reads, depth: site.depth, minimumReads: minimumReads, share: share)
                ? (site.position, site.width) : nil
        }
    }

    private struct InsertionCount: Sendable {
        let position: Int
        var width = 0
        var reads = 0
    }

    // The coverage marks and expanded columns use the same counts. Keep one
    // interval per window, with room to pan, independent of cutoffs and cap.
    private let insertions = OSAllocatedUnfairLock<(Locus, [InsertionCount])?>(initialState: nil)

    private func countInsertions(in range: Locus) -> [InsertionCount] {
        var sites: [Int: InsertionCount] = [:]
        for i in 0..<count where Int(end[i]) > range.start && Int(start[i]) < range.end {
            var position = Int(start[i])
            for packed in operations(i) {
                let op = gb_cigar_op(packed)
                let length = Int(gb_cigar_oplen(packed))
                if Int32(op) == BAM_CINS, position > range.start, position < range.end {
                    var site = sites[position] ?? InsertionCount(position: position)
                    site.reads += 1
                    site.width = max(site.width, length)
                    sites[position] = site
                }
                if gb_cigar_type(op) & 2 != 0 { position += length }
                if position >= range.end { break }
            }
        }
        return sites.values.sorted { $0.position < $1.position }
    }

    /// Every site in the view where reads insert: how many reads insert
    /// there, the depth there and its longest insertion, up to `cap` bases.
    public func insertionCounts(in view: Locus, cap: Int = 30)
        -> [(position: Int, width: Int, reads: Int, depth: Int)] {
        guard view.contig == locus.contig else { return [] }
        let sites = insertions.withLock { cached -> [InsertionCount] in
            if let (range, counts) = cached, range.contains(view) { return counts }
            let padding = min(view.length, 2000, Int.max - view.end)
            let range = Locus(contig: view.contig, start: view.start - padding, end: view.end + padding)
            let counts = countInsertions(in: range)
            cached = (range, counts)
            return counts
        }
        return sites.compactMap { site in
            guard site.position > view.start, site.position < view.end else { return nil }
            let offset = site.position - locus.start
            let depth = coverage.indices.contains(offset) ? Int(coverage[offset]) : 0
            return (site.position, min(cap, site.width), site.reads, depth)
        }
    }

    /// Whether a site `depth` deep, where `reads` of them insert, recurs: at
    /// least `minimumReads` reads, and `share` of the depth.
    public static func recurs(reads: Int, depth: Int, minimumReads: Int, share: Double) -> Bool {
        reads >= minimumReads && Double(reads) >= share * Double(depth)
    }

    public func insertion(_ i: Int, after position: Int) -> ReadPoint? {
        segments(i).first { $0.operation == .insertion && $0.referenceStart == position + 1 }
            .map { .insertion(after: position, queryOffset: $0.queryStart, length: $0.queryLength) }
    }

    /// Clipped bases either side of the alignment, for the read inspector.
    public func softClipLengths(_ i: Int) -> (leading: Int, trailing: Int) {
        Cigar.softClips(operations(i))
    }

    // Each packed row occupies one slice, in file order for overlapping mates
    // and ties when picking. Group heading rows have empty slices.
    private var rowOffsets: [Int32] = [0]
    private var indicesByRow: [Int32] = []

    private mutating func indexRows() {
        var offsets = [Int32](repeating: 0, count: rowCount + 1)
        for r in row { offsets[Int(r)] += 1 }
        for i in 1..<offsets.count { offsets[i] += offsets[i - 1] }
        var indices = [Int32](repeating: 0, count: count)
        for i in row.indices.reversed() {
            let r = Int(row[i])
            offsets[r] -= 1
            indices[Int(offsets[r])] = Int32(i)
        }
        rowOffsets = offsets
        indicesByRow = indices
    }

    /// Read indices in the requested band, clipped to the packed rows.
    public func readIndices(inRows rows: ClosedRange<Int>) -> ArraySlice<Int32> {
        let first = max(0, rows.lowerBound)
        let last = min(rowCount - 1, rows.upperBound)
        guard first <= last else { return [] }
        return indicesByRow[Int(rowOffsets[first])..<Int(rowOffsets[last + 1])]
    }

    /// Index of the read drawn at a point, for click to inspect.
    ///
    /// `tolerance` is in reference bases and should be derived from the current
    /// scale, so the clickable margin stays a constant few pixels rather than
    /// growing with the zoom. `includingClips` takes in its soft clips, where
    /// they are drawn.
    public func read(atReference position: Int, row wanted: Int, tolerance: Int = 0,
                     includingClips: Bool = false) -> Int? {
        var nearest: (index: Int, distance: Int)?

        for index in readIndices(inRows: wanted...wanted) {
            let i = Int(index)
            let from = Int(includingClips ? drawnFrom[i] : start[i])
            let to = Int(includingClips ? drawnTo[i] : end[i])

            // A read actually under the point wins outright.
            if position >= from && position <= to { return i }

            guard tolerance > 0 else { continue }
            let distance = position < from ? from - position : position - to
            if distance <= tolerance, nearest == nil || distance < nearest!.distance {
                nearest = (i, distance)
            }
        }
        return nearest?.index
    }

    /// Reads whose span overlaps a reference range within a band of rows, for
    /// sweeping a selection out with a drag.
    public func reads(inReferenceRange range: ClosedRange<Int>,
                      rows: ClosedRange<Int>) -> [Int] {
        let candidates = readIndices(inRows: rows)
        // A broad sweep is already cheap in file order. Avoid sorting it.
        if candidates.count > count / 8 {
            return (0..<count).filter { i in
                rows.contains(Int(row[i])) && Int(end[i]) >= range.lowerBound && Int(start[i]) <= range.upperBound
            }
        }
        return candidates.compactMap { index -> Int? in
            let i = Int(index)
            return Int(end[i]) >= range.lowerBound && Int(start[i]) <= range.upperBound ? i : nil
        }.sorted()
    }

    /// Base call at a query offset, as an ASCII character.
    public func base(_ i: Int, queryOffset: Int) -> UInt8 {
        guard queryOffset >= 0, queryOffset < Int(sequenceLength[i]) else { return UInt8(ascii: "N") }
        return sequenceArena.withUnsafeBufferPointer { buffer in
            // An empty arena has no base address, which happens whenever
            // sequence loading is off.
            guard let base = buffer.baseAddress else { return UInt8(ascii: "N") }
            let offset = sequenceOffset[i]
            guard offset >= 0, offset + (queryOffset / 2) < buffer.count else {
                return UInt8(ascii: "N")
            }
            return UInt8(bitPattern: gb_seq_base(base + offset, Int32(queryOffset)))
        }
    }

    /// Every base call of a read in query order, as `base(_:queryOffset:)`
    /// gives each, read in one pass into `calls`, which is emptied first.
    public func bases(_ i: Int, into calls: inout [UInt8]) {
        calls.removeAll(keepingCapacity: true)
        let length = Int(sequenceLength[i])
        guard length > 0 else { return }
        sequenceArena.withUnsafeBufferPointer { buffer in
            let offset = Int(sequenceOffset[i])
            guard let base = buffer.baseAddress, offset >= 0, offset + (length - 1) / 2 < buffer.count else {
                calls.append(contentsOf: repeatElement(UInt8(ascii: "N"), count: length))
                return
            }
            for queryOffset in 0..<length {
                calls.append(UInt8(bitPattern: gb_seq_base(base + offset, Int32(queryOffset))))
            }
        }
    }

    /// A base's quality, Phred, at a query offset: nil where the window
    /// holds none, as with sequence loading off, or the record had none.
    public func quality(_ i: Int, queryOffset: Int) -> UInt8? {
        guard queryOffset >= 0, queryOffset < Int(sequenceLength[i]), i < qualityOffset.count else { return nil }
        let at = qualityOffset[i] + queryOffset
        guard at < qualityArena.count else { return nil }
        let value = qualityArena[at]
        return value == 0xFF ? nil : value
    }

    /// Whether the window keeps a read's t0: an Ultima read with an insertion
    /// or a deletion.
    public func keepsT0(_ i: Int) -> Bool { i < t0Length.count && t0Length[i] > 0 }

    /// An Ultima read's t0 at a query offset, Phred: nil for a read whose t0
    /// the window does not keep.
    public func t0(_ i: Int, queryOffset: Int) -> UInt8? {
        guard i < t0Length.count, queryOffset >= 0, queryOffset < Int(t0Length[i]) else { return nil }
        let at = t0Offset[i] + queryOffset
        return at < t0Arena.count ? t0Arena[at] : nil
    }

    // MARK: - Fetch

    /// Fetches the window, packs rows, and computes coverage.
    ///
    /// Every read that passes the filters is kept.
    ///
    /// There is no downsampling unless it is asked for. In a viewer whose job
    /// is to say where a read went, a read quietly left out is
    /// indistinguishable from a read that is not in the file, which is the one
    /// mistake this tool must not make. Asked for, as IGV does it, the reads
    /// left out are never quiet: each thinned stretch is recorded, with how
    /// many it hid, and coverage still counts them.
    ///
    /// `profile` records named wall-time stages when supplied. Benchmark callers
    /// disable `cacheWindow` to rebuild from records, and `prefetch` to exclude
    /// speculative background work; normal requests retain both.
    ///
    /// `shouldStop` is asked before reading, every 1,024 records read one at a
    /// time, and between the steps after: true, the fetch throws
    /// `CancellationError` and keeps nothing. A view zoomed past it no longer
    /// wants it, and left to run, every step of a zoom out ran one to its end.
    ///
    /// `softClipsShown` says whether a sort by base reads clipped bases, as
    /// the view draws them, or finds nothing there.
    public static func fetch(reader: BamReader,
                             locus: Locus,
                             safetyCeiling: Int = .max,
                             includeSecondary: Bool = true,
                             viewAsPairs: Bool = false,
                             pinned: Set<UInt64> = [],
                             loadSequence: Bool = true,
                             rules: ReadRules = ReadRules(),
                             sortAt line: Int? = nil,
                             sortReference: UInt8? = nil,
                             softClipsShown: Bool = true,
                             includeUnmapped: Bool = false,
                             junctions: [Int] = [],
                             junction: ReadRules.JunctionContext = .init(),
                             alleleMinimumQuality: Int? = nil,
                             profile: RequestProfile? = nil,
                             progress: LoadProgress? = nil,
                             cacheWindow: Bool = true,
                             prefetch: Bool = true,
                             shouldStop: () -> Bool = { false }) throws -> AlignmentWindow {
        let requestSpan = profile?.begin("window request")
        defer { profile?.end(requestSpan) }
        // The native engine keeps what it built: the same window asked for
        // again, as going back to a place asks, is the one built before.
        let key = NativeWindowCache.Key(locus: locus, safetyCeiling: safetyCeiling,
                                        includeSecondary: includeSecondary, viewAsPairs: viewAsPairs,
                                        pinned: pinned, loadSequence: loadSequence, rules: rules,
                                        line: line, sortReference: sortReference,
                                        // Only a sort by base reads it.
                                        softClipsShown: rules.sortKey == .base ? softClipsShown : true,
                                        includeUnmapped: includeUnmapped, junctions: junctions, junction: junction,
                                        alleleMinimumQuality: alleleMinimumQuality)
        if shouldStop() { throw CancellationError() }
        if cacheWindow, let native = reader.native, let kept = native.windows.window(for: key) {
            let hit = profile?.begin("window cache hit")
            defer { profile?.end(hit) }
            if prefetch { reader.prefetch(around: locus) }
            return kept
        }

        var window = AlignmentWindow(locus: locus)
        window.serial = serials.withLock { value -> Int in
            value += 1
            return value
        }
        window.loadsSequence = loadSequence
        window.requestedTags = rules.requiredTags
        window.expressionHeader = reader.expressionHeader
        let admission = WindowPart.Admission(safetyCeiling: safetyCeiling, includeSecondary: includeSecondary,
                                             pinned: pinned, rules: rules, loadsSequence: loadSequence,
                                             span: locus.start..<locus.end, includeUnmapped: includeUnmapped,
                                             checks: RecordChecks(rules.filter, contig: locus.contig,
                                                                  header: window.expressionHeader))

        // The native engine builds the window on every core it is allowed
        // when it can: otherwise, and always under htslib, one record at a
        // time. Both take the same steps with the same records in the same order.
        let trace = NativeTrace.on && reader.native != nil ? NativeTrace() : nil
        // Sorted by start, as REX starts, the reads the line crosses take the
        // top rows in the order they come, so the plain layout from the line
        // rightwards is packed as the parts come in, while later ones are
        // still being read.
        let at = line ?? locus.centre
        let follower = pinned.isEmpty && !viewAsPairs && rules.groupBy == .none && !rules.filter.downsample
            && rules.sortKey == .start && !rules.sortDescending
            ? PartFollower(span: locus.start..<locus.end, line: at) : nil
        progress?.step(reader.isRemote ? "Fetching the reads in view over the network and decoding them"
                                       : "Reading the reads in view from the BAM and decoding them")
        var packed: PartFollower?
        if let built = WindowPart.inParallel(reader: reader, locus: locus, admission: admission, follower: follower,
                                             trace: trace, profile: profile) {
            if shouldStop() { throw CancellationError() }
            packed = built.followed ? follower : nil
            window.assemble(built.parts, followed: packed, profile: profile)
            trace?.mark("assemble")
        } else {
            let part = WindowPart(admission)
            var stopped = false
            do {
                let decoding = profile?.begin("serial decode and admit")
                defer { profile?.end(decoding) }
                var visited = 0
                try reader.forEachRecord(region: locus.regionString) { record in
                    part.visit(record, endPosition: bam_endpos(record))
                    visited += 1
                    if visited % 1_024 == 0, shouldStop() { stopped = true }
                    return !stopped
                }
            }
            if stopped { throw CancellationError() }
            window.assemble([part], followed: nil, profile: profile)
        }

        if shouldStop() { throw CancellationError() }
        let packing = profile?.begin("downsample and pack")
        if rules.filter.downsample {
            progress?.step("Downsampling \(window.count.formatted()) reads to \(rules.filter.downsampleDepth.formatted()) deep")
            window.downsample(keeping: pinned, depth: rules.filter.downsampleDepth)
        }
        progress?.step("Placing \(window.count.formatted()) reads in rows")
        window.junctionTolerance = junction.tolerance
        window.partners = junction.partners.compactMapValues { partner in
            reader.referenceId(partner.contig).map { (tid: $0, position: partner.position) }
        }
        window.packRows(viewAsPairs: viewAsPairs, pinned: pinned, rules: rules, at: at,
                        junctions: junctions.isEmpty ? [at] : junctions, reference: sortReference,
                        softClipsShown: softClipsShown, packed: packed,
                        trace: trace)
        window.indexRows()
        profile?.end(packing)
        if let alleleMinimumQuality, loadSequence {
            progress?.step("Counting the bases each column's reads call")
            let span = profile?.begin("count alleles")
            defer { profile?.end(span) }
            window.alleles = try window.alleleCounts(minimumQuality: alleleMinimumQuality) {
                if shouldStop() { throw CancellationError() }
            }
        }
        if shouldStop() { throw CancellationError() }
        let caching = profile?.begin("cache and prefetch")
        if cacheWindow { reader.native?.windows.store(window, for: key) }
        if prefetch { reader.prefetch(around: locus) }
        profile?.end(caching)
        if let trace {
            trace.mark("pack")
            trace.notes.insert("\(locus.length / 1_000) kb, \(window.count) reads", at: 0)
            trace.write()
        }
        return window
    }

    private static let joinNames = ["copy bases", "sum coverage", "cigar offsets", "sequence offsets",
        "quality offsets", "copy qualities", "copy hashes", "copy cigars", "copy starts", "copy ends",
        "copy mapq", "copy flags", "copy insert sizes", "copy mate references", "copy mate positions",
        "copy cigar counts", "copy drawn starts", "copy drawn ends", "copy rows", "copy sequence lengths",
        "t0 offsets", "copy t0", "copy t0 lengths"]

    /// Where each read's payload starts: where the one before it ended.
    static func offsets(_ lengths: [WindowColumn<Int32>], _ width: (Int) -> Int) -> ContiguousArray<Int> {
        ContiguousArray(unsafeUninitializedCapacity: lengths.reduce(0) { $0 + $1.count }) { buffer, initialized in
            var at = 0, index = 0
            for column in lengths {
                for value in column.buffer {
                    buffer[index] = at
                    at += width(Int(value))
                    index += 1
                }
            }
            initialized = index
        }
    }

    /// Joins parts built from consecutive runs of records, in file order, into
    /// the window: every column as one record at a time would have made it.
    /// The columns are independent, so each is joined on a thread of its own.
    private mutating func assemble(_ parts: [WindowPart], followed: PartFollower?, profile: RequestProfile? = nil) {
        let assembling = profile?.begin("assemble columns")
        defer { profile?.end(assembling) }
        let withRows = followed != nil
        // Parts read in parallel were finished on their threads; one read
        // record by record is finished here.
        for part in parts { part.finish() }
        let total = parts.reduce(0) { $0 + $1.count }
        let joined = JoinedColumns()
        let span = locus.length
        func join<T>(_ column: (WindowPart) -> WindowColumn<T>) -> ContiguousArray<T> {
            let size = parts.reduce(0) { $0 + column($1).count }
            return ContiguousArray(unsafeUninitializedCapacity: size) { buffer, initialized in
                var at = 0
                for part in parts {
                    let values = column(part)
                    (buffer.baseAddress! + at).initialize(from: values.base, count: values.count)
                    at += values.count
                }
                initialized = at
            }
        }
        // Large byte arenas dominate memory traffic. Copy disjoint runs in
        // parallel for qualities as well as bases; no per-read allocations.
        func joinBytes(_ column: (WindowPart) -> WindowColumn<UInt8>) -> ContiguousArray<UInt8> {
            let pieces = parts.count >= 8 && total >= 20_000 ? 4 : 1
            let columns = parts.map(column)
            var from = [Int](repeating: 0, count: parts.count + 1)
            for index in parts.indices { from[index + 1] = from[index] + columns[index].count }
            let size = from[parts.count]
            return ContiguousArray(unsafeUninitializedCapacity: size) { buffer, initialized in
                nonisolated(unsafe) let base = buffer.baseAddress!
                nonisolated(unsafe) let sources = columns
                DispatchQueue.concurrentPerform(iterations: pieces) { [from] piece in
                    for index in (parts.count * piece / pieces)..<(parts.count * (piece + 1) / pieces) {
                        (base + from[index]).initialize(from: sources[index].base, count: sources[index].count)
                    }
                }
                initialized = size
            }
        }
        // Longest jobs first so the large payloads start copying immediately.
        nonisolated(unsafe) let jobs: [() -> Void] = [
            { joined.sequenceArena = joinBytes { $0.sequenceArena } },
            {
                // Each part's depth, from two updates per aligned block, added
                // up a stretch of the window at a time at once.
                let pieces = total >= 20_000 ? 8 : 1
                joined.coverage = [Int32](unsafeUninitializedCapacity: span) { buffer, initialized in
                    guard let address = buffer.baseAddress else { initialized = 0; return }
                    // Each piece adds up its own stretch of the window.
                    nonisolated(unsafe) let base = address
                    DispatchQueue.concurrentPerform(iterations: pieces) { piece in
                        let from = span * piece / pieces, to = span * (piece + 1) / pieces
                        (base + from).initialize(repeating: 0, count: to - from)
                        for part in parts { part.addDepth(into: base, from: from, to: to) }
                    }
                    initialized = span
                }
            },
            { joined.cigarOffset = Self.offsets(parts.map(\.cigarCount)) { $0 } },
            { joined.sequenceOffset = Self.offsets(parts.map(\.sequenceLength)) { ($0 + 1) / 2 } },
            { joined.qualityOffset = Self.offsets(parts.map(\.sequenceLength)) { $0 } },
            { joined.qualityArena = joinBytes { $0.qualityArena } },
            { joined.nameHash = join { $0.nameHash } },
            { joined.cigarArena = join { $0.cigarArena } },
            { joined.start = join { $0.start } },
            { joined.end = join { $0.end } },
            { joined.mapq = join { $0.mapq } },
            { joined.flag = join { $0.flag } },
            { joined.insertSize = join { $0.insertSize } },
            { joined.mateTid = join { $0.mateTid } },
            { joined.matePosition = join { $0.matePosition } },
            { joined.cigarCount = join { $0.cigarCount } },
            { joined.drawnFrom = join { $0.drawnFrom } },
            { joined.drawnTo = join { $0.drawnTo } },
            { if withRows { joined.row = join { $0.rows } } },
            { joined.sequenceLength = join { $0.sequenceLength } },
            { joined.t0Offset = Self.offsets(parts.map(\.t0Length)) { $0 } },
            { joined.t0Arena = joinBytes { $0.t0Arena } },
            { joined.t0Length = join { $0.t0Length } },
        ]
        if total < 20_000 {
            for (index, job) in jobs.enumerated() {
                let span = profile?.begin(Self.joinNames[index])
                job()
                profile?.end(span)
            }
        } else {
            let next = OSAllocatedUnfairLock(initialState: 0)
            DispatchQueue.concurrentPerform(iterations: min(NativeThreads.interactive, jobs.count)) { _ in
                while true {
                    let job = next.withLock { value -> Int in
                        defer { value += 1 }
                        return value
                    }
                    guard job < jobs.count else { return }
                    let span = profile?.begin(Self.joinNames[job])
                    jobs[job]()
                    profile?.end(span)
                }
            }
        }
        start = joined.start
        end = joined.end
        mapq = joined.mapq
        flag = joined.flag
        insertSize = joined.insertSize
        mateTid = joined.mateTid
        matePosition = joined.matePosition
        nameHash = joined.nameHash
        cigarCount = joined.cigarCount
        cigarArena = joined.cigarArena
        drawnFrom = joined.drawnFrom
        drawnTo = joined.drawnTo
        sequenceLength = joined.sequenceLength
        sequenceArena = joined.sequenceArena
        cigarOffset = joined.cigarOffset
        sequenceOffset = joined.sequenceOffset
        qualityArena = joined.qualityArena
        qualityOffset = joined.qualityOffset
        t0Offset = joined.t0Offset
        t0Length = joined.t0Length
        t0Arena = joined.t0Arena
        coverage = joined.coverage
        row = withRows ? joined.row : ContiguousArray(repeating: -1, count: total)
        for (slot, tag) in requestedTags.enumerated() {
            tagText[tag] = parts.flatMap { $0.tagText[slot] }
            tagNumber[tag] = ContiguousArray(parts.flatMap { $0.tagNumber[slot] })
        }
        omitted = parts.reduce(0) { $0 + $1.omitted }
        tidOfWindow = parts.first { $0.tid >= 0 }?.tid ?? -1
        totalFetched = parts.reduce(0) { $0 + $1.visited }
        leftOut = LeftOut(start: join { $0.leftStart }, end: join { $0.leftEnd },
                          mapq: join { $0.leftMapq }, kind: join { $0.leftKind })
    }

    private(set) var requestedTags: [String] = []

    private init(locus: Locus) { self.locus = locus }

    /// Flag and quality filters, checked before a read is stored.
    static func passes(_ record: UnsafeMutablePointer<bam1_t>,
                       filter: ReadRules.Filter) -> Bool {
        if Int(record.mappingQuality) < filter.minimumMappingQuality { return false }
        if filter.hideSecondary && record.isSecondary { return false }
        if filter.hideSupplementary && record.isSupplementary { return false }
        if filter.hideDuplicates && record.flag & UInt16(BAM_FDUP) != 0 { return false }
        if filter.minimumInsertSize > 0, !spans(record, atLeast: filter.minimumInsertSize) { return false }
        if filter.requireSoftClip {
            guard Cigar.operations(of: record).contains(where: {
                let op = $0 & 0xf
                return op == UInt32(BAM_CSOFT_CLIP) || op == UInt32(BAM_CHARD_CLIP)
            }) else { return false }
        }
        return true
    }

    /// Whether a read's pair spans at least `size` bases: by TLEN, or any
    /// size when its mate lies on another contig, where TLEN is 0 for want of
    /// one. Hidden, those were the very pairs the filter is for finding.
    static func spans(_ record: UnsafeMutablePointer<bam1_t>, atLeast size: Int) -> Bool {
        let core = record.pointee.core
        let mateElsewhere = core.flag & UInt16(BAM_FPAIRED) != 0 && core.flag & UInt16(BAM_FMUNMAP) == 0
            && core.mtid >= 0 && core.mtid != core.tid
        return mateElsewhere || abs(Int(core.isize)) >= size
    }

    /// Colour rule that matched a read, or nil.
    public func rule(for index: Int) -> Int? {
        guard index < ruleMatch.count, ruleMatch[index] >= 0 else { return nil }
        return Int(ruleMatch[index])
    }

    // MARK: - Downsampling

    /// IGV's downsampling, made the same every time: of the reads starting in
    /// each fixed stretch of `Downsampling.window` bases, as many as keep the
    /// depth asked for, those whose names rank lowest, are kept and the rest
    /// left out, and the stretch is recorded with how many. A read searched
    /// for is always kept. Coverage was counted before, from every read.
    mutating func downsample(keeping pinned: Set<UInt64>, depth: Int) {
        let width = Downsampling.window
        let limit = Downsampling.limit(depth: depth,
                                       readLength: Downsampling.readLength((0..<count).map { Cigar.queryLength(operations($0)) }))
        guard count > limit else { return }
        let order = startOrder()
        var keep = [Bool](repeating: true, count: count)
        var found: [Thinned] = []
        var first = 0
        while first < order.count {
            let bin = Int(start[order[first]]).floorDivided(by: width)
            var last = first
            while last < order.count, Int(start[order[last]]).floorDivided(by: width) == bin { last += 1 }
            if last - first > limit {
                let candidates = order[first..<last].filter { !pinned.contains(nameHash[$0]) }
                if candidates.count > limit {
                    Downsampling.thin(candidates, hashes: nameHash, limit: limit, keep: &keep)
                    found.append(Thinned(start: bin * width, end: bin * width + width, hidden: candidates.count - limit))
                }
            }
            first = last
        }
        guard !found.isEmpty else { return }
        for index in 0..<count where !keep[index] {
            leftOut.append(start: start[index], end: end[index], mapq: mapq[index], kind: kind(index))
        }
        keepOnly(keep)
        thinned = found
    }

    /// Every per-read column with only the reads marked kept, in order.
    private mutating func keepOnly(_ keep: [Bool]) {
        func kept<T>(_ column: ContiguousArray<T>) -> ContiguousArray<T> {
            var out = ContiguousArray<T>()
            out.reserveCapacity(column.count)
            for index in column.indices where keep[index] { out.append(column[index]) }
            return out
        }
        var cigars = ContiguousArray<UInt32>(), cigarStarts = ContiguousArray<Int>()
        var bases = ContiguousArray<UInt8>(), baseStarts = ContiguousArray<Int>()
        var qualities = ContiguousArray<UInt8>(), qualityStarts = ContiguousArray<Int>()
        var t0s = ContiguousArray<UInt8>(), t0Starts = ContiguousArray<Int>()
        for index in 0..<count where keep[index] {
            t0Starts.append(t0s.count)
            let t0 = t0Offset[index]
            t0s.append(contentsOf: t0Arena[t0..<t0 + Int(t0Length[index])])
            cigarStarts.append(cigars.count)
            let from = cigarOffset[index]
            cigars.append(contentsOf: cigarArena[from..<from + Int(cigarCount[index])])
            baseStarts.append(bases.count)
            let at = sequenceOffset[index], bytes = (Int(sequenceLength[index]) + 1) / 2
            bases.append(contentsOf: sequenceArena[at..<at + bytes])
            qualityStarts.append(qualities.count)
            let quality = qualityOffset[index], length = min(Int(sequenceLength[index]), qualityArena.count - quality)
            if length > 0 { qualities.append(contentsOf: qualityArena[quality..<quality + length]) }
        }
        start = kept(start)
        end = kept(end)
        mapq = kept(mapq)
        flag = kept(flag)
        insertSize = kept(insertSize)
        mateTid = kept(mateTid)
        matePosition = kept(matePosition)
        nameHash = kept(nameHash)
        row = kept(row)
        cigarCount = kept(cigarCount)
        drawnFrom = kept(drawnFrom)
        drawnTo = kept(drawnTo)
        sequenceLength = kept(sequenceLength)
        cigarArena = cigars
        cigarOffset = cigarStarts
        sequenceArena = bases
        sequenceOffset = baseStarts
        qualityArena = qualities
        qualityOffset = qualityStarts
        t0Length = kept(t0Length)
        t0Arena = t0s
        t0Offset = t0Starts
        for tag in tagText.keys {
            tagText[tag] = tagText[tag].map { values in values.indices.filter { keep[$0] }.map { values[$0] } }
        }
        for tag in tagNumber.keys {
            tagNumber[tag] = tagNumber[tag].map(kept)
        }
    }

    // MARK: - Row packing

    /// A fixed gap in bases between reads in a row, not one scaled to the
    /// window. Deriving it from the locus length meant the same reads packed
    /// into different rows at different zooms, so the pile reshuffled under
    /// the cursor on every zoom step.
    static let rowPadding: Int64 = 2

    /// Pile layout, outward from the line. The reads the line crosses take
    /// the top rows, one to a row, in the order sorted by, and pairs it
    /// crosses only between their mates after them; then every other read
    /// goes in the first row free for it, those right of the line packed from
    /// it rightwards and those left of it from it leftwards.
    ///
    /// Packed from the window's left and put in order at the line afterwards,
    /// the few rows a shallow stretch filled went anywhere down the pile, and
    /// holes opened wherever a row moved up had no read. Only the reads
    /// between the line and a read decide its row, so zooming about the line
    /// keeps every read in view where it was.
    ///
    /// With `viewAsPairs`, mates present in the window share a row and the row
    /// is reserved across the whole span between them.
    private mutating func packRows(viewAsPairs: Bool, pinned: Set<UInt64>,
                                   rules: ReadRules, at line: Int, junctions: [Int], reference: UInt8? = nil,
                                   softClipsShown: Bool = true,
                                   packed: PartFollower? = nil, trace: NativeTrace? = nil) {
        evaluateRules(rules)
        trace?.mark("rules")
        guard count > 0 else { rowCount = 0; pinnedRowCount = 0; return }

        // Packed already as the parts came in, every read the line crosses or
        // right of it: only the reads left of it are left to place.
        if let packed {
            pinnedRowCount = 0
            groups = []
            groupOf = ContiguousArray(repeating: -1, count: count)
            var left: [Int] = []
            for i in 0..<count where row[i] < 0 { left.append(i) }
            rowCount = Self.packLeft(Self.outwards(left, to: drawnTo), from: drawnFrom, to: drawnTo,
                                     starts: packed.rowStarts, into: &row)
            trace?.mark("place")
            return
        }

        let padding = Self.rowPadding
        // Packed on the drawn span, not the aligned one, so a clip does not
        // run over its neighbour, worked out for each read as it was read.
        let rowEnds = FirstFitRows()
        var rowForTemplate: [UInt64: Int] = [:]
        // The span of each pair's mates in the window, and how many are here,
        // so the row a pair shares is kept free across both as they are drawn:
        // a spliced or clipped mate reaches well past where it starts.
        var pairs: [UInt64: (start: Int32, end: Int32, mates: Int)] = [:]
        if viewAsPairs {
            for i in 0..<count where sharesRowWithMate(i) {
                let known = pairs[nameHash[i]]
                pairs[nameHash[i]] = (min(known?.start ?? drawnFrom[i], drawnFrom[i]),
                                      max(known?.end ?? drawnTo[i], drawnTo[i]),
                                      (known?.mates ?? 0) + 1)
            }
        }

        func place(_ index: Int, allowedFrom floor: Int) {
            let paired = viewAsPairs && sharesRowWithMate(index)
            if paired, let existing = rowForTemplate[nameHash[index]] {
                row[index] = Int32(existing)
                return
            }

            var from = drawnFrom[index]
            var to = drawnTo[index]
            if paired, let pair = pairs[nameHash[index]] {
                from = min(from, pair.start)
                to = max(to, pair.end)
                // A mate outside the window still has its line drawn to it.
                if pair.mates < 2, let mate = mateAhead(index) {
                    to = max(to, mate + end[index] - start[index])
                }
            }

            // The first row at or past the floor that is free by `from`.
            let placed: Int
            let free = rowEnds.first(from: floor, endingBy: Int64(from) - padding)
            if free >= 0 {
                rowEnds.set(free, to)
                placed = free
            } else {
                placed = rowEnds.append(to)
            }

            row[index] = Int32(placed)
            if paired { rowForTemplate[nameHash[index]] = placed }
        }

        // Sorting the reads before packing only broke ties between reads
        // starting at the same base, which almost none do, so a sort showed
        // nothing: it orders the reads the line crosses, and they take the
        // top rows in that order.
        let order = drawnOrder()
        trace?.mark("order")

        // Pinned reads take the top rows so a searched read is the first thing
        // on screen, together with its mate and any supplementary alignments.
        if !pinned.isEmpty {
            for index in order where pinned.contains(nameHash[index]) {
                place(index, allowedFrom: 0)
            }
            pinnedRowCount = rowEnds.count
            // A blank row separates the pinned block from the rest of the pile.
            if pinnedRowCount > 0 { _ = rowEnds.append(Int32.max) }
        } else {
            pinnedRowCount = 0
        }

        let unpinned = pinned.isEmpty ? order : order.filter { !pinned.contains(nameHash[$0]) }
        groups = []
        groupOf = ContiguousArray(repeating: -1, count: count)
        let sort = LineSort(key: rules.sortKey, tag: rules.sortTag, descending: rules.sortDescending, line: line,
                            junctions: junctions, reference: reference,
                            ranks: rules.sortKey == .tag ? tagTextRanks(rules.sortTag) : [:],
                            counts: rules.sortKey == .base ? baseCounts(at: line, clips: softClipsShown) : [],
                            clips: softClipsShown)
        var rows = rowEnds.count
        if rules.groupBy == .none {
            rows += packOutward(unpinned, floor: rows, viewAsPairs: viewAsPairs, pairs: pairs, sort: sort)
        } else {
            var members = [[Int]](repeating: [], count: rules.groupBy.names.count)
            for index in unpinned {
                let group = groupIndex(index, by: rules.groupBy, at: junctions)
                groupOf[index] = Int8(group)
                members[group].append(index)
            }
            for (group, reads) in members.enumerated() where !reads.isEmpty {
                // A row of its own names the block and keeps it apart. A pair
                // split between blocks takes a row in each.
                rows += 1
                let used = packOutward(reads, floor: rows, viewAsPairs: viewAsPairs, pairs: pairs, sort: sort)
                groups.append(Group(index: group, name: rules.groupBy.names[group], firstRow: rows, rows: used,
                                    reads: reads.count))
                rows += used
            }
        }
        rowCount = rows
        trace?.mark("place")
    }

    /// What the reads the line crosses are put in order by.
    private struct LineSort {
        let key: ReadRules.SortKey
        let tag: String
        let descending: Bool
        let line: Int
        let junctions: [Int]
        let reference: UInt8?
        let ranks: [String: Double]
        let counts: [Int]
        let clips: Bool
    }

    /// Places `reads`, given in the order they are drawn from, in rows from
    /// `floor`, outward from the line, and returns how many rows they take.
    private mutating func packOutward(_ reads: [Int], floor: Int, viewAsPairs: Bool,
                                      pairs: [UInt64: (start: Int32, end: Int32, mates: Int)],
                                      sort: LineSort) -> Int {
        guard !reads.isEmpty else { return 0 }
        let line = Int32(clamping: sort.line)
        // Units, each a read, or with viewAsPairs a pair sharing a row, in the
        // order they are drawn from, each spanning as far as its row is kept
        // free: a spliced or clipped mate reaches well past where it starts.
        var unitOf = ContiguousArray<Int32>(repeating: 0, count: reads.count)
        var from = ContiguousArray<Int32>()
        var to = ContiguousArray<Int32>()
        from.reserveCapacity(reads.count)
        to.reserveCapacity(reads.count)
        var unitForTemplate: [UInt64: Int32] = [:]
        for (slot, i) in reads.enumerated() {
            let paired = viewAsPairs && sharesRowWithMate(i)
            if paired, let known = unitForTemplate[nameHash[i]] {
                unitOf[slot] = known
                continue
            }
            var first = drawnFrom[i]
            var last = drawnTo[i]
            if paired, let pair = pairs[nameHash[i]] {
                first = min(first, pair.start)
                last = max(last, pair.end)
                // A mate outside the window still has its line drawn to it.
                if pair.mates < 2, let mate = mateAhead(i) {
                    last = max(last, mate + end[i] - start[i])
                }
            }
            let unit = Int32(from.count)
            if paired { unitForTemplate[nameHash[i]] = unit }
            unitOf[slot] = unit
            from.append(first)
            to.append(last)
        }

        // A unit the line crosses is sorted by the least of its reads the line
        // crosses: a pair it crosses between its mates has none.
        var value: [Int32: Double] = [:]
        for (slot, i) in reads.enumerated() where drawnFrom[i] <= line && line < drawnTo[i] {
            let rank = lineSortValue(i, sort)
            value[unitOf[slot]] = min(value[unitOf[slot]] ?? rank, rank)
        }
        var seated: [Int] = [], between: [Int] = [], right: [Int] = [], left: [Int] = []
        for unit in 0..<from.count {
            if from[unit] > line {
                right.append(unit)
            } else if to[unit] <= line {
                left.append(unit)
            } else if value[Int32(unit)] != nil {
                seated.append(unit)
            } else {
                between.append(unit)
            }
        }
        seated.sort { a, b in
            let x = value[Int32(a)]!, y = value[Int32(b)]!
            return x == y ? a < b : (sort.descending ? x > y : x < y)
        }

        var unitRow = ContiguousArray<Int32>(repeating: -1, count: from.count)
        let starts = Self.packRight(seated: seated + between, right: right, from: from, to: to, into: &unitRow)
        let used = Self.packLeft(Self.outwards(left, to: to), from: from, to: to, starts: starts, into: &unitRow)
        let base = Int32(floor)
        for (slot, i) in reads.enumerated() { row[i] = base + unitRow[Int(unitOf[slot])] }
        return used
    }

    /// Reads in the order they are packed: by where each is drawn from, its
    /// clip included, then as they came. Taken by the aligned start, a read
    /// clipped on its left, most often a reverse read with its 3' end clipped,
    /// came after reads drawn from further right and went below them, so the
    /// reverse reads sank to the bottom of the pile. Most arrive in this order
    /// already, so they are only sorted when they do not.
    private func drawnOrder() -> [Int] {
        // Reads arrive by start, so only a read clipped on its left is drawn
        // from before reads ahead of it. Those are sorted on their own, by a
        // packed key, and merged with the rest, which are in order already:
        // the same order as every read sorted by where it is drawn from, then
        // as it came.
        var rest: [Int] = []
        rest.reserveCapacity(count)
        var behind: [UInt64] = []
        var last = Int32.min
        for i in 0..<count {
            let from = drawnFrom[i]
            if from >= last {
                rest.append(i)
                last = from
            } else {
                behind.append(UInt64(UInt32(bitPattern: from ^ Int32.min)) << 32 | UInt64(i))
            }
        }
        guard !behind.isEmpty else { return rest }
        behind.sort()
        var order: [Int] = []
        order.reserveCapacity(count)
        var r = 0, b = 0
        while r < rest.count, b < behind.count {
            let late = Int(truncatingIfNeeded: behind[b] & 0xFFFF_FFFF)
            let i = rest[r]
            if drawnFrom[late] < drawnFrom[i] || (drawnFrom[late] == drawnFrom[i] && late < i) {
                order.append(late)
                b += 1
            } else {
                order.append(i)
                r += 1
            }
        }
        order.append(contentsOf: rest[r...])
        for key in behind[b...] { order.append(Int(truncatingIfNeeded: key & 0xFFFF_FFFF)) }
        return order
    }

    /// Reads by their aligned start, then as they came, as downsampling bins
    /// them. They arrive by start already, so they are only sorted when they
    /// do not.
    private func startOrder() -> [Int] {
        guard (1..<max(1, count)).allSatisfy({ start[$0 - 1] <= start[$0] }) else {
            return Self.ordered(start)
        }
        return Array(0..<count)
    }

    /// Indices by their value, then as they came: each as one number, its
    /// value above it, sorted as numbers, without looking values up to compare.
    private static func ordered(_ values: ContiguousArray<Int32>) -> [Int] {
        var keys = values.indices.map { UInt64(UInt32(bitPattern: values[$0]) ^ 0x8000_0000) << 32 | UInt64($0) }
        keys.sort()
        return keys.map { Int($0 & 0xFFFF_FFFF) }
    }

    /// The units the line crosses, one to a row from the top in the order
    /// given, then those right of it, in the order they are drawn from, each
    /// in the first row free for it. Returns where each row's first unit is
    /// drawn from: its left edge, for the units left of the line.
    private static func packRight(seated: [Int], right: [Int], from: ContiguousArray<Int32>,
                                  to: ContiguousArray<Int32>, into rows: inout ContiguousArray<Int32>) -> [Int32] {
        let padding = rowPadding
        let ends = FirstFitRows()
        var starts: [Int32] = []
        rows.withUnsafeMutableBufferPointer { rows in
            from.withUnsafeBufferPointer { from in
                to.withUnsafeBufferPointer { to in
                    // The line crosses every one of them, so none fits beside another.
                    for unit in seated {
                        rows[unit] = Int32(ends.append(to[unit]))
                        starts.append(from[unit])
                    }
                    for unit in right {
                        let free = ends.first(from: 0, endingBy: Int64(from[unit]) - padding)
                        if free >= 0 {
                            ends.set(free, to[unit])
                            rows[unit] = Int32(free)
                        } else {
                            rows[unit] = Int32(ends.append(to[unit]))
                            starts.append(from[unit])
                        }
                    }
                }
            }
        }
        return starts
    }

    /// The units left of the line, given from the line outwards, each in the
    /// first row whose leftmost unit starts two bases or more past its end,
    /// rows from `starts` on as each row's left edge. Returns how many rows
    /// there are then.
    private static func packLeft(_ left: [Int], from: ContiguousArray<Int32>, to: ContiguousArray<Int32>,
                                 starts: [Int32], into rows: inout ContiguousArray<Int32>) -> Int {
        let padding = rowPadding
        // Mirrored, so the first row a unit fits is the first whose mirrored
        // end is by its mirrored start, as on the right.
        let edges = FirstFitRows()
        for start in starts { _ = edges.append(-start) }
        rows.withUnsafeMutableBufferPointer { rows in
            from.withUnsafeBufferPointer { from in
                to.withUnsafeBufferPointer { to in
                    for unit in left {
                        let free = edges.first(from: 0, endingBy: -Int64(to[unit]) - padding)
                        if free >= 0 {
                            edges.set(free, -from[unit])
                            rows[unit] = Int32(free)
                        } else {
                            rows[unit] = Int32(edges.append(-from[unit]))
                        }
                    }
                }
            }
        }
        return edges.count
    }

    /// Units left of the line, given in the order they are drawn from, from
    /// the line outwards: by where each ends, the furthest right first, then
    /// the last drawn first. Reversed, they are most often in that order
    /// already, so they are only sorted when they are not.
    private static func outwards(_ left: [Int], to: ContiguousArray<Int32>) -> [Int] {
        let reversed = Array(left.reversed())
        guard (1..<max(1, reversed.count)).allSatisfy({ to[reversed[$0 - 1]] >= to[reversed[$0]] }) else {
            // Each unit as one number, its end above where it is in `left`,
            // sorted as numbers: of those ending together, the last drawn
            // first, without looking either up again to compare.
            var keys = left.indices.map { UInt64(UInt32(bitPattern: to[left[$0]]) ^ 0x8000_0000) << 32 | UInt64($0) }
            keys.sort(by: >)
            return keys.map { left[Int($0 & 0xFFFF_FFFF)] }
        }
        return reversed
    }

    /// A block of rows holding one group's reads, beneath a row for its name.
    public struct Group: Sendable, Equatable {
        /// Which of its key's groups it is, for its name and colour.
        public let index: Int
        public let name: String
        public let firstRow: Int
        public let rows: Int
        public let reads: Int
    }

    /// What a read the line crosses is sorted by, as IGV sorts at a base.
    private func lineSortValue(_ i: Int, _ sort: LineSort) -> Double {
        switch sort.key {
        case .tag: tagSortValue(i, tag: sort.tag, ranks: sort.ranks)
        case .base: baseSortValue(i, at: sort.line, reference: sort.reference, counts: sort.counts, clips: sort.clips)
        default: sortValue(i, key: sort.key, at: sort.line, junctions: sort.junctions)
        }
    }

    private func sortValue(_ i: Int, key: ReadRules.SortKey, at line: Int, junctions: [Int]) -> Double {
        switch key {
        // Where it is drawn from, as the rows are packed: by the aligned start,
        // a read reaching the line by its clip alone sorted past every other,
        // forward reads clipped on the right to the top and reverse reads
        // clipped on the left to the bottom.
        case .start: Double(drawnFrom[i])
        case .base: baseRank(i, at: line)
        // Its group, then the longer clip first within it.
        case .junction: Double(groupIndex(i, by: .junction, at: junctions) * 1_000_000
                               - max(clips(i).leading, clips(i).trailing))
        case .mappingQuality: Double(mapq[i])
        case .insertSize: insertSpan(i)
        case .strand: isReverse(i) ? 1 : 0
        case .fragmentStrand: isReverseFragment(i) ? 1 : 0
        // The longest clip first, soft or hard, either end.
        case .softClip: Double(-max(clips(i).leading, clips(i).trailing))
        case .pairOrientation: Double(groupIndex(i, by: .pairOrientation, at: junctions))
        case .tag: 0
        }
    }

    func tagTextRanks(_ tag: String) -> [String: Double] {
        let texts = Set((tagText[tag] ?? []).compactMap { $0 })
        return Dictionary(uniqueKeysWithValues: texts.sorted().enumerated().map { ($0.element, Double($0.offset)) })
    }

    func tagSortValue(_ i: Int, tag: String, ranks: [String: Double]) -> Double {
        if let numbers = tagNumber[tag], numbers.indices.contains(i), !numbers[i].isNaN { return numbers[i] }
        if let texts = tagText[tag], texts.indices.contains(i), let text = texts[i], let rank = ranks[text] {
            return 1e15 + rank
        }
        return .infinity
    }

    /// A read's insert as sorting by it goes: TLEN's size, or more than any
    /// when its mate lies on another contig, where TLEN is 0. Sorted as 0,
    /// those pairs went to the bottom, among reads with no mate at all.
    func insertSpan(_ i: Int) -> Double {
        isPaired(i) && hasMappedMate(i) && mateTid[i] != tidOfWindow ? Double(Int32.max) : Double(abs(Int(insertSize[i])))
    }

    /// Which way a read's pair faces, which grouping, sorting and colouring
    /// by pair orientation all go by.
    public enum PairFacing: Int, Sendable {
        case inward, outward, sameStrand, mateElsewhere, unpaired
    }

    public func pairFacing(_ i: Int) -> PairFacing {
        guard isPaired(i) else { return .unpaired }
        guard hasMappedMate(i), mateTid[i] == tidOfWindow else { return .mateElsewhere }
        if isReverse(i) == isMateReverse(i) { return .sameStrand }
        // A pair faces in when its left read is forward. Mates starting at one
        // base each took itself for the left, so the two told opposite ways:
        // there the forward one is the left, as the fragment runs from it.
        let leftForward = start[i] < matePosition[i] ? !isReverse(i)
            : start[i] > matePosition[i] ? !isMateReverse(i) : true
        return leftForward ? .inward : .outward
    }

    /// Bases clipped off each end, soft or hard.
    public func clippedEnds(_ i: Int) -> (leading: Int, trailing: Int) { clips(i) }

    /// Whether a hard clip ends a read on each side. Read in place, where a
    /// slice of the CIGARs would retain them for every read: cores that ask
    /// at once would contend for that count.
    public func hardClippedEnds(_ i: Int) -> (leading: Bool, trailing: Bool) {
        let first = Int(cigarOffset[i]), last = first + Int(cigarCount[i]) - 1
        guard last >= first else { return (false, false) }
        return (gb_cigar_op(cigarArena[first]) == UInt32(BAM_CHARD_CLIP),
                gb_cigar_op(cigarArena[last]) == UInt32(BAM_CHARD_CLIP))
    }

    func clips(_ i: Int) -> (leading: Int, trailing: Int) {
        func run<S: Sequence>(_ operations: S) -> Int where S.Element == UInt32 {
            var total = 0
            for operation in operations {
                let kind = gb_cigar_op(operation)
                guard kind == UInt32(BAM_CSOFT_CLIP) || kind == UInt32(BAM_CHARD_CLIP) else { break }
                total += Int(gb_cigar_oplen(operation))
            }
            return total
        }
        let operations = operations(i)
        return (run(operations), run(operations.reversed()))
    }

    /// Which of a key's groups a read falls in. For a junction, `lines` are
    /// the junctions in view, both ends of a short deletion, say, so a read
    /// split at either is told by the side it is clipped on.
    func groupIndex(_ i: Int, by key: ReadRules.GroupKey, at lines: [Int]) -> Int {
        let (leading, trailing) = clips(i)
        switch key {
        case .none:
            return 0
        case .junction:
            let near = junctionTolerance
            if trailing > 0, lines.contains(where: { abs(Int(end[i]) - $0) <= near }) { return 0 }
            if leading > 0, lines.contains(where: { abs(Int(start[i]) - $0) <= near }) { return 1 }
            // A deletion or a skip across a junction is the variant read whole.
            if lines.contains(where: { baseRank(i, at: $0) == 5 || baseRank(i, at: $0) == 6 }) { return 2 }
            // Clipped away from every line, before discordant: tested after it,
            // a clipped read of a pair not properly paired landed there.
            if leading > 0 || trailing > 0 { return 3 }
            if isDiscordant(i, across: lines) { return 4 }
            if lines.contains(where: { Int(start[i]) < $0 - near && Int(end[i]) > $0 + near }) { return 5 }
            return 6
        case .clips:
            return leading > 0 && trailing > 0 ? 2 : leading > 0 ? 0 : trailing > 0 ? 1 : 3
        case .strand:
            return isReverse(i) ? 1 : 0
        case .pairOrientation:
            return pairFacing(i).rawValue
        }
    }

    /// How near the SV's other end a mate must lie for its pair to count as
    /// discordant across the junction: about a fragment's length.
    static let mateReach = 1_000

    /// A pair not sitting as a proper pair: its mate unplaced, on another
    /// contig, or not properly paired. When an opened SV says where a line's
    /// other end is, its mate must also lie near that end; a pair that is
    /// merely improper somewhere else says nothing about this junction.
    private func isDiscordant(_ i: Int, across lines: [Int]) -> Bool {
        guard isPaired(i), flag[i] & UInt16(BAM_FMUNMAP) != 0 || mateTid[i] != tidOfWindow
              || flag[i] & UInt16(BAM_FPROPER_PAIR) == 0 else { return false }
        let ends = lines.compactMap { partners[$0] }
        guard !ends.isEmpty else { return true }
        guard hasMappedMate(i) else { return false }
        return ends.contains { mateTid[i] == $0.tid && abs(Int(matePosition[i]) - $0.position) <= Self.mateReach }
    }

    /// How many reads make each call at `position`, by `baseRank`, over the
    /// whole window, as IGV counts a column to sort by base.
    public func baseCounts(at position: Int, clips: Bool = true) -> [Int] {
        var counts = [Int](repeating: 0, count: 8)
        for i in 0..<count where Int(drawnFrom[i]) <= position && position < Int(drawnTo[i]) {
            counts[Int(baseRank(i, at: position, clips: clips))] += 1
        }
        return counts
    }

    /// Where sorting by the base at a line puts a read, as IGV sorts: a call
    /// other than the reference first, the commonest of them first, then a
    /// deletion, an N, a gap such as an intron, the reference, and last a
    /// read with nothing there. Without the reference, the rarest call comes
    /// first, which still puts a variant's reads on top.
    public func baseSortValue(_ i: Int, at position: Int, reference: UInt8?, counts: [Int],
                              clips: Bool = true) -> Double {
        let rank = Int(baseRank(i, at: position, clips: clips))
        let referenceRank = reference.flatMap { Array("ACGT".utf8).firstIndex(of: $0 & 0xDF) }
        switch rank {
        case 0...3 where rank == referenceRank: return 4_000_000_000
        case 0...3: return (reference == nil ? 1 : -1) * Double(counts[rank]) * 8 + Double(rank)
        case 5: return 1_000_000_000 - Double(counts[5])
        case 4: return 2_000_000_000
        case 6: return 3_000_000_000
        default: return 5_000_000_000
        }
    }

    /// A read's call at a reference position, as a rank: A, C, G, T, N, then
    /// a deletion, then a gap such as an intron, then nothing there. With
    /// `clips`, as when soft clips are shown, a clip's bases are calls where
    /// they are drawn.
    func baseRank(_ i: Int, at position: Int, clips: Bool = true) -> Double {
        var rank = 7.0
        place(i, softClips: clips) { segment in
            guard segment.operation != .insertion, position < segment.referenceEnd else { return true }
            guard position >= segment.referenceStart else { return false }
            switch segment.operation {
            case .match, .equal, .diff, .softClip:
                let call = base(i, queryOffset: segment.queryStart + position - segment.referenceStart)
                rank = Double(Self.calls.firstIndex(of: call) ?? 4)
            case .deletion: rank = 5
            case .referenceSkip: rank = 6
            default: break
            }
            return false
        }
        return rank
    }

    private static let calls = Array("ACGT".utf8)

    /// Assigns each read the first colour rule it satisfies.
    private mutating func evaluateRules(_ rules: ReadRules) {
        ruleMatch = ContiguousArray(repeating: -1, count: count)
        ruleColours = rules.tagRules.map { ($0.red, $0.green, $0.blue) }
        perReadColour = ContiguousArray(repeating: -1, count: count)
        perReadPalette = []
        let active = rules.tagRules.enumerated().filter { $0.element.enabled }
        guard !active.isEmpty else { return }

        // Expressions are compiled once for the window, not once per read,
        // and a read's fields worked out only as far as they name.
        let compiled = active.map { ($0.offset, $0.element, $0.element.compiled()) }
        let names = compiled.reduce(into: Set<String>()) { names, entry in
            guard let programs = entry.2 else { return }
            names.formUnion(programs.when.names)
            if let colour = programs.colour { names.formUnion(colour.names) }
        }
        let needs = Expression.TextNeeds(names)

        for i in 0..<count {
            var context: Expression.Context?
            for (position, rule, programs) in compiled {
                if rule.usesExpressions {
                    // One that cannot be read matches nothing. The tag and
                    // condition it hides stood in, NM is present unless
                    // changed, and coloured nearly every read as it was typed.
                    guard let programs else { continue }
                    let read = context ?? expressionContext(i, names: names, needs: needs)
                    context = read
                    guard programs.when.matches(read) else { continue }
                    ruleMatch[i] = Int32(position)
                    // A colour expression gives this read its own colour, so
                    // it is kept alongside rather than in the rule's slot.
                    if let tint = programs.colour?.colour(read) {
                        perReadPalette.append(tint)
                        perReadColour[i] = Int32(perReadPalette.count - 1)
                    }
                    break
                }
                guard let tag = rule.requiredTag else { continue }
                let text = tagText[tag]?.indices.contains(i) == true ? tagText[tag]?[i] : nil
                let raw = tagNumber[tag]?.indices.contains(i) == true ? tagNumber[tag]?[i] : nil
                let number = (raw?.isNaN == false) ? raw : nil
                if rule.matches(text: text, number: number) {
                    ruleMatch[i] = Int32(position)
                    break
                }
            }
        }
    }

    /// What an expression sees when it looks at one read, worked out only as
    /// far as `names` asks, as Filter's Where sees a record.
    private func expressionContext(_ i: Int, names: Set<String>, needs: Expression.TextNeeds) -> Expression.Context {
        var tags: [String: Expression.Value] = [:]
        for (tag, values) in tagText where values.indices.contains(i) { tags[tag] = values[i].map(Expression.Value.text) }
        for (tag, values) in tagNumber where values.indices.contains(i) && !values[i].isNaN { tags[tag] = .number(values[i]) }
        var read = ReadFacts()
        read.flag = flag[i]
        read.tid = tidOfWindow
        read.position = Int(start[i])
        read.endPosition = Int(end[i])
        read.mateTid = mateTid[i]
        read.matePosition = Int(matePosition[i])
        read.insertSize = Int(insertSize[i])
        read.mappingQuality = Int(mapq[i])
        read.storedLength = Int(sequenceLength[i])
        read.cigar = CigarCounts(operations(i))
        if needs.contig { read.contig = locus.contig }
        if needs.mateContig {
            read.mateContig = mateTid[i] == tidOfWindow ? locus.contig : expressionHeader.name(of: mateTid[i])
        }
        // A window keeps a read's name only as a hash: qname is unknown here.
        if needs.cigar { read.cigarText = Cigar.string(operations(i)) }
        if needs.bases, loadsSequence { read.bases = bases(i) }
        if needs.qualities, loadsSequence { read.qualities = qualities(i) }
        if needs.library {
            let group = tagText["RG"].flatMap { $0.indices.contains(i) ? $0[i] : nil }
            read.library = group.flatMap { expressionHeader.libraries[$0] } ?? ""
        }
        if needs.editDistance, let edits = tagNumber["NM"], edits.indices.contains(i), !edits[i].isNaN {
            read.editDistance = edits[i]
        }
        return Expression.Context(fields: Expression.fields(names, of: read), tags: tags)
    }

    /// A read's bases as stored, for an expression's seq.
    private func bases(_ i: Int) -> String {
        var bases = String.UnicodeScalarView()
        for offset in 0..<Int(sequenceLength[i]) { bases.append(Unicode.Scalar(base(i, queryOffset: offset))) }
        return String(bases)
    }

    /// A read's qualities, each its Phred value as one character, for an
    /// expression's qual; nil where the window holds none.
    private func qualities(_ i: Int) -> String? {
        guard i < qualityOffset.count else { return nil }
        let from = qualityOffset[i], to = from + Int(sequenceLength[i])
        guard to <= qualityArena.count else { return nil }
        var qualities = String.UnicodeScalarView()
        for value in qualityArena[from..<to] { qualities.append(Unicode.Scalar(value)) }
        return String(qualities)
    }

    /// The records of a read in this window, the first of the pair first.
    public func records(ofRead wanted: UInt64) -> [(start: Int, end: Int, isPrimary: Bool)] {
        (0..<count).filter { nameHash[$0] == wanted }
            .sorted { isFirstInPair($0) && !isFirstInPair($1) }
            .map { (Int(start[$0]), Int(end[$0]), !isSecondary($0) && !isSupplementary($0)) }
    }

    public var maximumCoverage: Int32 { coverage.max() ?? 0 }

    /// The tallest column on screen, so the axis follows the view rather than
    /// a peak outside it in the fetched margin.
    public func peakCoverage(in shown: Locus) -> Int {
        let from = max(0, shown.start - locus.start)
        let to = min(coverage.count, shown.end - locus.start)
        guard from < to else { return Int(maximumCoverage) }
        return Int(coverage[from..<to].max() ?? 0)
    }

    /// How many of its records overlap `view`, of the more it holds: it is
    /// fetched with a margin either side of what is shown.
    public func count(overlapping view: Locus) -> Int {
        guard view.contig == locus.contig else { return 0 }
        var total = 0
        for i in 0..<count where Int(start[i]) < view.end && Int(end[i]) > view.start { total += 1 }
        return total
    }

    /// The records over `view` whose mate did not map, to look the mates up
    /// by: paired with the mate unmapped, 0x9, and mapped and primary
    /// themselves, none of 0x904.
    public func recordsWithUnmappedMates(overlapping view: Locus) -> [RecordKey] {
        guard view.contig == locus.contig else { return [] }
        return (0..<count).filter { i in
            Int(start[i]) < view.end && Int(end[i]) > view.start && flag[i] & 0x9 == 0x9 && flag[i] & 0x904 == 0
        }.map(recordKey)
    }

    /// One record, told from its mate and its other alignments, which share
    /// its name: by name, place, flags and CIGAR, as a read spliced two ways
    /// can have two alignments from the same base with the same flags.
    public struct RecordKey: Hashable, Sendable {
        public let nameHash: UInt64
        public let position: Int32
        public let flag: UInt16
        /// Its CIGAR, hashed. 0 is any, as a session saved without one has it.
        public let cigar: UInt32
        public init(nameHash: UInt64, position: Int32, flag: UInt16, cigar: UInt32 = 0) {
            self.nameHash = nameHash
            self.position = position
            self.flag = flag
            self.cigar = cigar
        }

        /// The same record, whatever its CIGAR.
        public var anyCigar: RecordKey { RecordKey(nameHash: nameHash, position: position, flag: flag) }
    }

    public func recordKey(_ i: Int) -> RecordKey {
        RecordKey(nameHash: nameHash[i], position: start[i], flag: flag[i], cigar: Cigar.hash(operations(i)))
    }

    /// Depth over the part of `view` the window holds, as the coverage track
    /// counts it.
    public func depth(over view: Locus, thresholds: [Int] = [1, 10, 20, 30]) -> CoverageSurvey.Depth? {
        guard view.contig == locus.contig else { return nil }
        let from = max(view.start, locus.start) - locus.start
        let to = min(view.end, locus.end) - locus.start
        guard from < to, to <= coverage.count else { return nil }
        return CoverageSurvey.depth(of: coverage[from..<to], thresholds: thresholds)
    }

    /// Bytes held by this window's arrays and arenas.
    public var approximateBytes: Int {
        count * 80 + cigarArena.count * 4 + sequenceArena.count + qualityArena.count + t0Arena.count
            + coverage.count * 4 + (alleles?.storageBytes ?? 0)
            + leftOut.count * 10 + (rowOffsets.count + indicesByRow.count) * 4
    }
}

extension AlignmentWindow {
    /// The first stored field that differs between two windows, or nil when
    /// none does. Two engines that pass this for a locus draw it identically,
    /// since everything the renderer reads comes out of these fields.
    func firstDifference(from other: AlignmentWindow) -> String? {
        func colours(_ list: [(red: Double, green: Double, blue: Double)]) -> [UInt64] {
            list.flatMap { [$0.red.bitPattern, $0.green.bitPattern, $0.blue.bitPattern] }
        }
        func numbers(_ table: [String: ContiguousArray<Double>]) -> [String: [UInt64]] {
            table.mapValues { $0.map(\.bitPattern) }
        }
        let checks: [(String, Bool)] = [
            ("locus", locus == other.locus),
            ("count", count == other.count),
            ("start", start == other.start),
            ("end", end == other.end),
            ("mapq", mapq == other.mapq),
            ("flag", flag == other.flag),
            ("insert size", insertSize == other.insertSize),
            ("mate reference", mateTid == other.mateTid),
            ("mate position", matePosition == other.matePosition),
            ("name hash", nameHash == other.nameHash),
            ("row", row == other.row),
            ("cigar offsets", cigarOffset == other.cigarOffset),
            ("cigar counts", cigarCount == other.cigarCount),
            ("cigars", cigarArena == other.cigarArena),
            ("drawn spans", drawnFrom == other.drawnFrom && drawnTo == other.drawnTo),
            ("thinned", thinned == other.thinned),
            ("sequence offsets", sequenceOffset == other.sequenceOffset),
            ("sequence lengths", sequenceLength == other.sequenceLength),
            ("sequences", sequenceArena == other.sequenceArena),
            ("quality offsets", qualityOffset == other.qualityOffset),
            ("qualities", qualityArena == other.qualityArena),
            ("t0 offsets", t0Offset == other.t0Offset),
            ("t0 lengths", t0Length == other.t0Length),
            ("t0", t0Arena == other.t0Arena),
            ("tag text", tagText == other.tagText),
            ("tag numbers", numbers(tagNumber) == numbers(other.tagNumber)),
            ("rule matches", ruleMatch == other.ruleMatch),
            ("rule colours", colours(ruleColours) == colours(other.ruleColours)),
            ("read colours", perReadColour == other.perReadColour),
            ("read palette", colours(perReadPalette) == colours(other.perReadPalette)),
            ("row count", rowCount == other.rowCount),
            ("pinned rows", pinnedRowCount == other.pinnedRowCount),
            ("groups", groups == other.groups),
            ("group of each read", groupOf == other.groupOf),
            ("coverage", coverage == other.coverage),
            ("alleles", alleles == other.alleles),
            ("loads sequence", loadsSequence == other.loadsSequence),
            ("fetched", totalFetched == other.totalFetched),
            ("omitted", omitted == other.omitted),
            ("left out", leftOut == other.leftOut),
            ("window reference", tidOfWindow == other.tidOfWindow),
            ("requested tags", requestedTags == other.requestedTags),
        ]
        return checks.first { !$0.1 }?.0
    }
}

/// Where each row's last read ends, for first-fit packing: the leftmost row at
/// or past a floor that is free by a position, which is always the row trying
/// each in turn would find. A shallow pile, the usual one, is scanned sixteen
/// rows at a time; past 512 rows a tree of minimums finds the row in a few
/// steps however deep the pile goes.
final class FirstFitRows {
    private static let flatLimit = 512
    private static let lanes = 16

    private var ends: UnsafeMutablePointer<Int32>
    private var capacity = 1_024
    private(set) var count = 0
    private var tree: UnsafeMutablePointer<Int32>?
    private var size = 0

    init() {
        // Unused rows read as never free, so a scan can run past the last row.
        ends = .allocate(capacity: capacity + Self.lanes)
        ends.initialize(repeating: .max, count: capacity + Self.lanes)
    }

    deinit {
        ends.deallocate()
        tree?.deallocate()
    }

    @inline(__always)
    func set(_ row: Int, _ end: Int32) {
        ends[row] = end
        guard let tree else { return }
        var node = row + size
        tree[node] = end
        while node > 1 {
            node >>= 1
            let least = min(tree[2 * node], tree[2 * node + 1])
            if tree[node] == least { break }
            tree[node] = least
        }
    }

    func append(_ end: Int32) -> Int {
        if count == capacity { growEnds() }
        let row = count
        count += 1
        if tree == nil, count > Self.flatLimit { buildTree() }
        if tree != nil, count > size { buildTree() }
        set(row, end)
        return row
    }

    /// The leftmost row at or past `floor` whose last read ends by `limit`,
    /// or -1 when there is none.
    @inline(__always)
    func first(from floor: Int, endingBy limit: Int64) -> Int {
        guard floor < count else { return -1 }
        // Every end is an Int32, so a limit past Int32's range fits them all
        // or none.
        if limit >= Int64(Int32.max) { return floor }
        if limit < Int64(Int32.min) { return -1 }
        let bound = Int32(limit)
        return tree == nil ? scan(from: floor, bound: bound) : search(from: floor, bound: bound)
    }

    private func scan(from floor: Int, bound: Int32) -> Int {
        let limits = SIMD16<Int32>(repeating: bound)
        var row = floor
        while row < count {
            let block = UnsafeRawPointer(ends + row).loadUnaligned(as: SIMD16<Int32>.self)
            let fits = block .<= limits
            if any(fits) {
                for lane in 0..<Self.lanes where fits[lane] {
                    return row + lane < count ? row + lane : -1
                }
            }
            row += Self.lanes
        }
        return -1
    }

    private func search(from floor: Int, bound: Int32) -> Int {
        guard let tree else { return -1 }
        if floor == 0 {
            guard tree[1] <= bound else { return -1 }
            var node = 1
            while node < size {
                node = 2 * node
                node += tree[node] > bound ? 1 : 0
            }
            let row = node - size
            return row < count ? row : -1
        }
        var node = floor + size
        while true {
            if tree[node] <= bound {
                while node < size {
                    node = 2 * node
                    node += tree[node] > bound ? 1 : 0
                }
                let row = node - size
                return row < count ? row : -1
            }
            // On to the next stretch of rows to the right.
            while node & 1 == 1 {
                if node == 1 { return -1 }
                node >>= 1
            }
            node += 1
        }
    }

    private func growEnds() {
        let larger = capacity * 2
        let grown = UnsafeMutablePointer<Int32>.allocate(capacity: larger + Self.lanes)
        grown.initialize(repeating: .max, count: larger + Self.lanes)
        grown.update(from: ends, count: count)
        ends.deallocate()
        ends = grown
        capacity = larger
    }

    /// A tree over every row so far, and room to double.
    private func buildTree() {
        var width = max(size, 1)
        while width < count * 2 { width <<= 1 }
        tree?.deallocate()
        let made = UnsafeMutablePointer<Int32>.allocate(capacity: 2 * width)
        made.initialize(repeating: .max, count: 2 * width)
        (made + width).update(from: ends, count: count)
        for node in stride(from: width - 1, through: 1, by: -1) {
            made[node] = min(made[2 * node], made[2 * node + 1])
        }
        tree = made
        size = width
    }
}

/// The plain layout from the line rightwards, sorted by start, packed as a
/// window's parts come in, in order, while later parts are still being
/// read: packRight, read by read in the same order, from the top row,
/// giving each read the leftmost row whose last read ends by two bases
/// before it is drawn. The reads the line crosses come first, each to a row
/// of its own, in the order sorting by start puts them. Those left of the
/// line are left at row -1, and packed outward from it once all are in,
/// against where each row's first read is drawn from.
///
/// Rather than look along the rows, it keeps which rows are free: a row goes
/// into a calendar at the position its last read ends, and comes out free
/// once the reads have got that far. Reads are packed in the order they are
/// drawn from, so a row always ends past every position reached so far, and
/// the rows free at a read are those out of the calendar whose end is by it:
/// the leftmost of them is the row the look would find. A read out of that
/// order, as one clipped on its left often is, or anything else the calendar
/// does not expect, and the window is packed afterwards instead.
final class PartFollower: @unchecked Sendable {
    private let span: Range<Int>
    private let line: Int32
    private var previousFrom = Int32.min
    private(set) var inOrder = true
    private(set) var followed = 0
    private(set) var rowCount = 0

    /// Each row's last read's end, and the next row in its calendar slot.
    private var ends: UnsafeMutablePointer<Int32>
    private var link: UnsafeMutablePointer<Int32>
    /// Where each row's first read is drawn from.
    private var starts: UnsafeMutablePointer<Int32>
    /// Rows out of the calendar and not given a read since, one bit each.
    private var free: UnsafeMutablePointer<UInt64>
    private var rowCapacity = 1_024
    /// The calendar: the first row whose read ends at each position from
    /// `base`, and which positions hold any.
    private var head: UnsafeMutablePointer<Int32>?
    private var occupied: UnsafeMutablePointer<UInt64>?
    private var base: Int64 = 0
    private var slots = 0
    /// Every position up to here has let its rows go.
    private var swept: Int64 = .min

    init(span: Range<Int>, line: Int) {
        self.span = span
        self.line = Int32(clamping: line)
        ends = .allocate(capacity: rowCapacity)
        link = .allocate(capacity: rowCapacity)
        starts = .allocate(capacity: rowCapacity)
        free = .allocate(capacity: rowCapacity / 64)
        free.initialize(repeating: 0, count: rowCapacity / 64)
    }

    deinit {
        ends.deallocate()
        link.deallocate()
        starts.deallocate()
        free.deallocate()
        head?.deallocate()
        occupied?.deallocate()
    }

    /// Where each row's first read is drawn from, its left edge.
    var rowStarts: [Int32] { Array(UnsafeBufferPointer(start: starts, count: rowCount)) }

    func follow(_ part: WindowPart) {
        guard inOrder else { return }
        let count = part.count
        guard count > 0 else { followed += 1; return }
        let from = part.drawnFrom.base, to = part.drawnTo.base
        let padding = AlignmentWindow.rowPadding
        if head == nil {
            // From the first read's reach to the end of the window: no read
            // starts past it, so a row ending beyond is never free again.
            base = Int64(from[0]) - padding
            let reach = Int64(span.upperBound) - base + 1
            guard reach > 0, reach <= 1 << 23 else { inOrder = false; return }
            slots = Int(reach)
            head = .allocate(capacity: slots)
            head!.initialize(repeating: -1, count: slots)
            occupied = .allocate(capacity: slots / 64 + 1)
            occupied!.initialize(repeating: 0, count: slots / 64 + 1)
            swept = base - 1
        }
        let head = head!, occupied = occupied!
        let rows = part.rows
        for index in 0..<count {
            if from[index] < previousFrom { inOrder = false; return }
            previousFrom = from[index]
            if to[index] <= line {
                rows.append(-1)
                continue
            }
            let bound = Int64(from[index]) - padding
            guard bound >= base, bound < Int64(Int32.max) else { inOrder = false; return }

            // Rows whose reads end by the bound come free.
            if bound > swept {
                var low = Int(swept + 1 - base)
                let high = min(Int(bound - base), slots - 1)
                while low <= high {
                    let word = low >> 6
                    var bits = occupied[word] & (~0 << UInt64(low & 63))
                    let last = word == high >> 6
                    if last, high & 63 != 63 { bits &= (1 << UInt64(high & 63 + 1)) - 1 }
                    while bits != 0 {
                        let slot = word << 6 + bits.trailingZeroBitCount
                        bits &= bits - 1
                        var row = head[slot]
                        while row >= 0 {
                            free[Int(row) >> 6] |= 1 << UInt64(row & 63)
                            row = link[Int(row)]
                        }
                        head[slot] = -1
                        occupied[word] &= ~(1 << UInt64(slot & 63))
                    }
                    if last { break }
                    low = (word + 1) << 6
                }
                swept = bound
            }

            // The leftmost free row whose read ends by this bound.
            var placed = -1
            var word = 0
            let words = (rowCount + 63) >> 6
            searching: while word < words {
                var bits = free[word]
                while bits != 0 {
                    let row = word << 6 + bits.trailingZeroBitCount
                    if Int64(ends[row]) <= bound {
                        placed = row
                        break searching
                    }
                    bits &= bits - 1
                }
                word += 1
            }
            if placed >= 0 {
                free[placed >> 6] &= ~(1 << UInt64(placed & 63))
            } else {
                if rowCount == rowCapacity { grow() }
                placed = rowCount
                rowCount += 1
                starts[placed] = from[index]
            }

            let end = to[index]
            guard Int64(end) > swept else { inOrder = false; return }
            ends[placed] = end
            rows.append(Int32(placed))
            let slot = Int64(end) - base
            if slot < Int64(slots) {
                link[placed] = head[Int(slot)]
                head[Int(slot)] = Int32(placed)
                occupied[Int(slot) >> 6] |= 1 << UInt64(slot & 63)
            }
        }
        followed += 1
    }

    private func grow() {
        let larger = rowCapacity * 2
        let movedEnds = UnsafeMutablePointer<Int32>.allocate(capacity: larger)
        movedEnds.update(from: ends, count: rowCount)
        ends.deallocate()
        ends = movedEnds
        let movedLink = UnsafeMutablePointer<Int32>.allocate(capacity: larger)
        movedLink.update(from: link, count: rowCount)
        link.deallocate()
        link = movedLink
        let movedStarts = UnsafeMutablePointer<Int32>.allocate(capacity: larger)
        movedStarts.update(from: starts, count: rowCount)
        starts.deallocate()
        starts = movedStarts
        let movedFree = UnsafeMutablePointer<UInt64>.allocate(capacity: larger / 64)
        movedFree.initialize(repeating: 0, count: larger / 64)
        movedFree.update(from: free, count: rowCapacity / 64)
        free.deallocate()
        free = movedFree
        rowCapacity = larger
    }
}

/// The columns of a window as they are joined, each by a job of its own.
private final class JoinedColumns: @unchecked Sendable {
    var start: ContiguousArray<Int32> = []
    var end: ContiguousArray<Int32> = []
    var mapq: ContiguousArray<UInt8> = []
    var flag: ContiguousArray<UInt16> = []
    var insertSize: ContiguousArray<Int32> = []
    var mateTid: ContiguousArray<Int32> = []
    var matePosition: ContiguousArray<Int32> = []
    var nameHash: ContiguousArray<UInt64> = []
    var cigarCount: ContiguousArray<Int32> = []
    var cigarArena: ContiguousArray<UInt32> = []
    var drawnFrom: ContiguousArray<Int32> = []
    var drawnTo: ContiguousArray<Int32> = []
    var row: ContiguousArray<Int32> = []
    var sequenceLength: ContiguousArray<Int32> = []
    var sequenceArena: ContiguousArray<UInt8> = []
    var cigarOffset: ContiguousArray<Int> = []
    var sequenceOffset: ContiguousArray<Int> = []
    var qualityArena: ContiguousArray<UInt8> = []
    var qualityOffset: ContiguousArray<Int> = []
    var t0Offset: ContiguousArray<Int> = []
    var t0Length: ContiguousArray<Int32> = []
    var t0Arena: ContiguousArray<UInt8> = []
    var coverage: [Int32] = []
}

private extension Int {
    /// Rounded towards minus infinity, so a stretch is the same on either side of zero.
    func floorDivided(by divisor: Int) -> Int {
        let quotient = self / divisor
        return (self % divisor != 0 && (self < 0) != (divisor < 0)) ? quotient - 1 : quotient
    }
}

/// What a click on a read landed on: a base, by its place in the sequence as stored, a deletion, or an insertion.
public enum ReadPoint: Equatable, Sendable {
    case base(position: Int, queryOffset: Int, clipped: Bool)
    case deletion(position: Int)
    case insertion(after: Int, queryOffset: Int, length: Int)
}

extension Set where Element == AlignmentWindow.RecordKey {
    /// Whether a record is among those picked, by its CIGAR where that was kept.
    public func holds(_ record: Element) -> Bool { contains(record) || contains(record.anyCigar) }
}
