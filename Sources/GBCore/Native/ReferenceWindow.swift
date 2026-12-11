import Foundation
import CHTSlib

/// A window built the way PROD (prod-2026-09-30.3) built one, transcribed
/// from it and kept apart from the code REX now runs: htslib's records, one at
/// a time, each field appended as it came, and rows laid out by trying every
/// row in turn. Nothing here is shared with the faster build, so the two can
/// only agree by both being right.
struct ReferenceWindow {
    var start: [Int32] = []
    var end: [Int32] = []
    var mapq: [UInt8] = []
    var flag: [UInt16] = []
    var insertSize: [Int32] = []
    var mateTid: [Int32] = []
    var matePosition: [Int32] = []
    var nameHash: [UInt64] = []
    var cigarOffset: [Int32] = []
    var cigarCount: [Int32] = []
    var cigarArena: [UInt32] = []
    var sequenceOffset: [Int32] = []
    var sequenceLength: [Int32] = []
    var sequenceArena: [UInt8] = []
    var qualityOffset: [Int32] = []
    var qualityArena: [UInt8] = []
    var t0Offset: [Int32] = []
    var t0Length: [Int32] = []
    var t0Arena: [UInt8] = []
    var requestedTags: [String] = []
    var tagText: [String: [String?]] = [:]
    var tagNumber: [String: [Double]] = [:]
    var coverage: [Int32] = []
    var omitted = 0
    var totalFetched = 0
    var tidOfWindow: Int32 = -1
    var thinned: [AlignmentWindow.Thinned] = []

    var count: Int { start.count }

    /// PROD's fetch, record loop first, from an htslib reader.
    static func build(reader: BamReader, locus: Locus, safetyCeiling: Int, includeSecondary: Bool,
                      pinned: Set<UInt64>, loadSequence: Bool, rules: ReadRules,
                      includeUnmapped: Bool = false) throws -> ReferenceWindow {
        var window = ReferenceWindow()
        window.requestedTags = rules.requiredTags
        for tag in window.requestedTags {
            window.tagText[tag] = []
            window.tagNumber[tag] = []
        }
        window.coverage = [Int32](repeating: 0, count: locus.length + 1)
        var fetched = 0
        let checks = RecordChecks(rules.filter, contig: locus.contig, header: reader.expressionHeader)
        try reader.forEachRecord(region: locus.regionString) { record in
            fetched += 1
            if record.pointee.core.flag & UInt16(BAM_FUNMAP) != 0 && !includeUnmapped { return true }
            if !includeSecondary && record.pointee.core.flag & UInt16(BAM_FSECONDARY) != 0 { return true }
            let isPinnedRead = !pinned.isEmpty && pinned.contains(record.withQueryNameBytes { NameHash.of($0) })
            if !isPinnedRead && (!passes(record, filter: rules.filter) || checks?.passes(record) == false) { return true }
            addAlignedBlocks(of: record, to: &window.coverage, over: locus.start..<locus.end)
            if !isPinnedRead && window.count >= safetyCeiling {
                window.omitted += 1
                return true
            }
            if window.tidOfWindow < 0 { window.tidOfWindow = record.pointee.core.tid }
            window.append(record, loadSequence: loadSequence)
            window.captureTags(record)
            return true
        }
        var depth: Int32 = 0
        for offset in 0..<locus.length {
            depth += window.coverage[offset]
            window.coverage[offset] = depth
        }
        window.coverage.removeLast()
        window.totalFetched = fetched
        if rules.filter.downsample { window.downsample(keeping: pinned, depth: rules.filter.downsampleDepth) }
        return window
    }

    /// Downsampling, which REX gained after PROD, written out plainly from
    /// what it is meant to do: reads gathered by the stretch of 50 bases they
    /// start in, and in a stretch with more than 100 not searched for, the 100
    /// whose names rank lowest kept.
    private mutating func downsample(keeping pinned: Set<UInt64>, depth: Int) {
        let lengths = (0..<count).map { index in
            Cigar.queryLength(cigarArena[Int(cigarOffset[index])..<Int(cigarOffset[index]) + Int(cigarCount[index])])
        }
        let width = Downsampling.window
        let limit = Downsampling.limit(depth: depth, readLength: Downsampling.readLength(lengths))
        var byStretch: [Int: [Int]] = [:]
        for index in 0..<count {
            let stretch = Int((Double(start[index]) / Double(width)).rounded(.down))
            byStretch[stretch, default: []].append(index)
        }
        var dropped = Set<Int>()
        for stretch in byStretch.keys.sorted() {
            let others = byStretch[stretch]!.filter { !pinned.contains(nameHash[$0]) }
            guard others.count > limit else { continue }
            let ranked = others.sorted {
                (Downsampling.rank(nameHash[$0]), $0) < (Downsampling.rank(nameHash[$1]), $1)
            }
            dropped.formUnion(ranked.dropFirst(limit))
            thinned.append(AlignmentWindow.Thinned(start: stretch * width, end: stretch * width + width,
                                                   hidden: others.count - limit))
        }
        guard !dropped.isEmpty else { return }
        var kept = ReferenceWindow()
        kept.requestedTags = requestedTags
        kept.coverage = coverage
        kept.omitted = omitted
        kept.totalFetched = totalFetched
        kept.tidOfWindow = tidOfWindow
        kept.thinned = thinned
        for tag in requestedTags {
            kept.tagText[tag] = []
            kept.tagNumber[tag] = []
        }
        for index in 0..<count where !dropped.contains(index) {
            kept.start.append(start[index])
            kept.end.append(end[index])
            kept.mapq.append(mapq[index])
            kept.flag.append(flag[index])
            kept.insertSize.append(insertSize[index])
            kept.mateTid.append(mateTid[index])
            kept.matePosition.append(matePosition[index])
            kept.nameHash.append(nameHash[index])
            kept.cigarOffset.append(Int32(kept.cigarArena.count))
            kept.cigarCount.append(cigarCount[index])
            let cigar = Int(cigarOffset[index])
            kept.cigarArena.append(contentsOf: cigarArena[cigar..<cigar + Int(cigarCount[index])])
            kept.sequenceOffset.append(Int32(kept.sequenceArena.count))
            kept.sequenceLength.append(sequenceLength[index])
            let bases = Int(sequenceOffset[index])
            kept.sequenceArena.append(contentsOf: sequenceArena[bases..<bases + (Int(sequenceLength[index]) + 1) / 2])
            kept.qualityOffset.append(Int32(kept.qualityArena.count))
            let qualities = Int(qualityOffset[index])
            kept.qualityArena.append(contentsOf: qualityArena[qualities..<qualities + Int(sequenceLength[index])])
            kept.t0Offset.append(Int32(kept.t0Arena.count))
            kept.t0Length.append(t0Length[index])
            let t0 = Int(t0Offset[index])
            kept.t0Arena.append(contentsOf: t0Arena[t0..<t0 + Int(t0Length[index])])
            for tag in requestedTags {
                kept.tagText[tag]!.append(tagText[tag]![index])
                kept.tagNumber[tag]!.append(tagNumber[tag]![index])
            }
        }
        self = kept
    }

    private static func passes(_ record: UnsafeMutablePointer<bam1_t>, filter: ReadRules.Filter) -> Bool {
        let core = record.pointee.core
        if Int(core.qual) < filter.minimumMappingQuality { return false }
        if filter.hideSecondary && core.flag & UInt16(BAM_FSECONDARY) != 0 { return false }
        if filter.hideSupplementary && core.flag & UInt16(BAM_FSUPPLEMENTARY) != 0 { return false }
        if filter.hideDuplicates && core.flag & UInt16(BAM_FDUP) != 0 { return false }
        if filter.minimumInsertSize > 0 {
            // Any size spanned when the mate lies on another contig.
            let mateElsewhere = core.flag & UInt16(BAM_FPAIRED) != 0 && core.flag & UInt16(BAM_FMUNMAP) == 0
                && core.mtid >= 0 && core.mtid != core.tid
            if !mateElsewhere && abs(Int(core.isize)) < filter.minimumInsertSize { return false }
        }
        if filter.requireSoftClip {
            let kinds = cigar(record).map { $0 & 0xf }
            guard kinds.contains(UInt32(BAM_CSOFT_CLIP)) || kinds.contains(UInt32(BAM_CHARD_CLIP)) else { return false }
        }
        return true
    }

    private static func cigar(_ record: UnsafeMutablePointer<bam1_t>) -> [UInt32] {
        guard let cigar = gb_cigar(record) else { return [] }
        return (0..<Int(record.pointee.core.n_cigar)).map { cigar[$0] }
    }

    private static func addAlignedBlocks(of record: UnsafeMutablePointer<bam1_t>, to delta: inout [Int32],
                                         over span: Range<Int>) {
        var reference = Int(record.pointee.core.pos)
        for packed in cigar(record) {
            let type = gb_cigar_type(gb_cigar_op(packed))
            let length = Int(gb_cigar_oplen(packed))
            guard type & 2 != 0 else { continue }
            if type & 1 != 0 {
                let from = max(reference, span.lowerBound)
                let to = min(reference + length, span.upperBound)
                if from < to {
                    delta[from - span.lowerBound] += 1
                    delta[to - span.lowerBound] -= 1
                }
            }
            reference += length
        }
    }

    private mutating func append(_ record: UnsafeMutablePointer<bam1_t>, loadSequence: Bool) {
        let core = record.pointee.core
        start.append(Int32(truncatingIfNeeded: core.pos))
        // An unmapped read spans its length from where it was placed.
        end.append(Int32(truncatingIfNeeded: core.flag & UInt16(BAM_FUNMAP) != 0
                         ? Int64(core.pos) + Int64(core.l_qseq) : bam_endpos(record)))
        mapq.append(core.qual)
        flag.append(core.flag)
        insertSize.append(Int32(truncatingIfNeeded: core.isize))
        mateTid.append(core.mtid)
        matePosition.append(Int32(truncatingIfNeeded: core.mpos))
        nameHash.append(record.withQueryNameBytes { NameHash.of($0) })
        let operations = Int(core.n_cigar)
        cigarOffset.append(Int32(cigarArena.count))
        cigarCount.append(Int32(operations))
        if let cigar = gb_cigar(record) {
            for op in 0..<operations { cigarArena.append(cigar[op]) }
        }
        let bases = loadSequence ? Int(core.l_qseq) : 0
        sequenceOffset.append(Int32(sequenceArena.count))
        sequenceLength.append(Int32(bases))
        if loadSequence, let sequence = gb_seq(record) {
            for byte in 0..<(bases + 1) / 2 { sequenceArena.append(sequence[byte]) }
        }
        qualityOffset.append(Int32(qualityArena.count))
        if loadSequence, let quality = gb_qual(record) {
            for base in 0..<bases { qualityArena.append(quality[base]) }
        }
        // Ultima's t0, a base at a time, for a read with an insertion or a deletion.
        t0Offset.append(Int32(t0Arena.count))
        var t0 = [UInt8]()
        let indel = gb_cigar(record).map { cigar in
            (0..<operations).contains { [UInt32(BAM_CINS), UInt32(BAM_CDEL)].contains(cigar[$0] & 0xf) }
        } ?? false
        if loadSequence, indel, let tag = gb_aux_get(record, "t0"),
           gb_aux_type(tag) == CChar(UInt8(ascii: "Z")), let text = bam_aux2Z(tag) {
            for character in String(cString: text).utf8.prefix(bases) {
                t0.append(character < 33 ? 0 : character - 33)
            }
        }
        t0Length.append(Int32(t0.count))
        t0Arena.append(contentsOf: t0)
    }

    private mutating func captureTags(_ record: UnsafeMutablePointer<bam1_t>) {
        for tag in requestedTags {
            var text: String?
            var number = Double.nan
            tag.withCString { name in
                guard let pointer = gb_aux_get(record, name) else { return }
                switch UInt8(bitPattern: gb_aux_type(pointer)) {
                case UInt8(ascii: "c"), UInt8(ascii: "C"), UInt8(ascii: "s"),
                     UInt8(ascii: "S"), UInt8(ascii: "i"), UInt8(ascii: "I"):
                    let value = bam_aux2i(pointer)
                    number = Double(value)
                    text = String(value)
                case UInt8(ascii: "f"), UInt8(ascii: "d"):
                    let value = bam_aux2f(pointer)
                    number = value
                    text = String(value)
                case UInt8(ascii: "A"):
                    text = String(UnicodeScalar(UInt8(bitPattern: bam_aux2A(pointer))))
                default:
                    if let string = bam_aux2Z(pointer) { text = String(cString: string) }
                }
            }
            tagText[tag]?.append(text)
            tagNumber[tag]?.append(number)
        }
    }

    /// The first thing a window built now differs from this in, or nil.
    func difference(from window: AlignmentWindow, loadSequence: Bool) -> String? {
        func bits(_ table: [String: [Double]]) -> [String: [UInt64]] { table.mapValues { $0.map(\.bitPattern) } }
        let checks: [(String, Bool)] = [
            ("count", count == window.count),
            ("start", start == Array(window.start)),
            ("end", end == Array(window.end)),
            ("mapq", mapq == Array(window.mapq)),
            ("flag", flag == Array(window.flag)),
            ("insert size", insertSize == Array(window.insertSize)),
            ("mate reference", mateTid == Array(window.mateTid)),
            ("mate position", matePosition == Array(window.matePosition)),
            ("name hash", nameHash == Array(window.nameHash)),
            ("cigar offsets", cigarOffset == Array(window.cigarOffset)),
            ("cigar counts", cigarCount == Array(window.cigarCount)),
            ("cigars", cigarArena == Array(window.cigarArena)),
            ("sequence offsets", sequenceOffset == Array(window.sequenceOffset)),
            ("sequence lengths", sequenceLength == Array(window.sequenceLength)),
            ("sequences", sequenceArena == Array(window.sequenceArena)),
            ("quality offsets", qualityOffset == Array(window.qualityOffset)),
            ("qualities", qualityArena == Array(window.qualityArena)),
            ("t0 offsets", t0Offset == Array(window.t0Offset)),
            ("t0 lengths", t0Length == Array(window.t0Length)),
            ("t0", t0Arena == Array(window.t0Arena)),
            ("requested tags", requestedTags == window.requestedTags),
            ("tag text", tagText == window.tagText),
            ("tag numbers", bits(tagNumber) == bits(window.tagNumber.mapValues(Array.init))),
            ("coverage", coverage == window.coverage),
            ("omitted", omitted == window.omitted),
            ("thinned", thinned == window.thinned),
            ("fetched", totalFetched == window.totalFetched),
            ("window reference", tidOfWindow == window.tidOfWindow),
            ("loads sequence", loadSequence == window.loadsSequence),
        ]
        return checks.first { !$0.1 }?.0
    }
}

/// Rows laid out apart from the code REX runs, transcribed the plainest way:
/// pinned reads first, by start, each in the first row free for it found by
/// trying every row in turn; then, block by block for groups, outward from
/// the line, the reads it crosses taking the top rows in the order sorted by.
enum ReferenceLayout {
    struct Layout: Equatable {
        var rows: [Int32]
        var rowCount: Int
        var pinnedRowCount: Int
        var groups: [AlignmentWindow.Group]
        var groupOf: [Int8]
    }

    /// Read from `window`'s own reads, which the caller has already held to
    /// a ReferenceWindow, so only the layout itself is being checked.
    static func layout(of window: AlignmentWindow, viewAsPairs: Bool, pinned: Set<UInt64>,
                       rules: ReadRules, line: Int, junctions: [Int], reference: UInt8? = nil) -> Layout {
        let count = window.count
        var row = [Int32](repeating: -1, count: count)
        guard count > 0 else { return Layout(rows: row, rowCount: 0, pinnedRowCount: 0, groups: [], groupOf: []) }
        let ranks = rules.sortKey == .tag ? window.tagTextRanks(rules.sortTag) : [:]
        let counts = rules.sortKey == .base ? window.baseCounts(at: line) : []
        func sortValue(_ i: Int) -> Double {
            switch rules.sortKey {
            case .start: Double(window.drawnStart(i))
            case .base: window.baseSortValue(i, at: line, reference: reference, counts: counts)
            case .junction: Double(window.groupIndex(i, by: .junction, at: junctions) * 1_000_000
                                   - max(window.clips(i).leading, window.clips(i).trailing))
            case .mappingQuality: Double(window.mapq[i])
            case .insertSize:
                window.isPaired(i) && window.hasMappedMate(i) && window.mateTid[i] != window.tidOfWindow
                    ? Double(Int32.max) : Double(abs(Int(window.insertSize[i])))
            case .strand: window.isReverse(i) ? 1 : 0
            case .fragmentStrand: window.isReverseFragment(i) ? 1 : 0
            case .softClip: Double(-max(window.clips(i).leading, window.clips(i).trailing))
            case .pairOrientation: Double(window.groupIndex(i, by: .pairOrientation, at: junctions))
            case .tag: window.tagSortValue(i, tag: rules.sortTag, ranks: ranks)
            }
        }
        let padding: Int32 = 2
        var rowEnds: [Int32] = []
        var rowForTemplate: [UInt64: Int] = [:]
        var pairs: [UInt64: (start: Int32, end: Int32, mates: Int)] = [:]
        if viewAsPairs {
            for i in 0..<count where window.sharesRowWithMate(i) {
                let known = pairs[window.nameHash[i]]
                pairs[window.nameHash[i]] = (min(known?.start ?? window.drawnStart(i), window.drawnStart(i)),
                                             max(known?.end ?? window.drawnEnd(i), window.drawnEnd(i)),
                                             (known?.mates ?? 0) + 1)
            }
        }
        func place(_ index: Int, allowedFrom floor: Int) {
            let paired = viewAsPairs && window.sharesRowWithMate(index)
            if paired, let existing = rowForTemplate[window.nameHash[index]] {
                row[index] = Int32(existing)
                return
            }
            var from = window.drawnStart(index)
            var to = window.drawnEnd(index)
            if paired, let pair = pairs[window.nameHash[index]] {
                from = min(from, pair.start)
                to = max(to, pair.end)
                if pair.mates < 2, let mate = window.mateAhead(index) {
                    to = max(to, mate + window.end[index] - window.start[index])
                }
            }
            var placed = -1
            var candidate = floor
            while candidate < rowEnds.count {
                if rowEnds[candidate] + padding <= from { placed = candidate; break }
                candidate += 1
            }
            if placed < 0 {
                rowEnds.append(to)
                placed = rowEnds.count - 1
            } else {
                rowEnds[placed] = to
            }
            row[index] = Int32(placed)
            if paired { rowForTemplate[window.nameHash[index]] = placed }
        }
        // Outward from the line: the units it crosses one to a row from the
        // top, sorted, pairs it crosses only between mates after them; then
        // those right of it, each in the first row free for it trying every
        // row in turn, left to right; then those left of it the same way,
        // right to left, from where they end, the last drawn first.
        func pack(_ reads: [Int], floor: Int) -> Int {
            var unitOf: [Int] = []
            var from: [Int32] = []
            var to: [Int32] = []
            var unitForTemplate: [UInt64: Int] = [:]
            for index in reads {
                let paired = viewAsPairs && window.sharesRowWithMate(index)
                if paired, let known = unitForTemplate[window.nameHash[index]] {
                    unitOf.append(known)
                    continue
                }
                var first = window.drawnStart(index)
                var last = window.drawnEnd(index)
                if paired, let pair = pairs[window.nameHash[index]] {
                    first = min(first, pair.start)
                    last = max(last, pair.end)
                    if pair.mates < 2, let mate = window.mateAhead(index) {
                        last = max(last, mate + window.end[index] - window.start[index])
                    }
                }
                if paired { unitForTemplate[window.nameHash[index]] = from.count }
                unitOf.append(from.count)
                from.append(first)
                to.append(last)
            }
            var value: [Int: Double] = [:]
            for (slot, index) in reads.enumerated()
            where Int(window.drawnStart(index)) <= line && line < Int(window.drawnEnd(index)) {
                value[unitOf[slot]] = min(value[unitOf[slot]] ?? sortValue(index), sortValue(index))
            }
            let units = Array(0..<from.count)
            let crossed = units.filter { Int(from[$0]) <= line && line < Int(to[$0]) }
            let seated = crossed.filter { value[$0] != nil }.sorted { a, b in
                value[a]! == value[b]! ? a < b : (rules.sortDescending ? value[a]! > value[b]! : value[a]! < value[b]!)
            } + crossed.filter { value[$0] == nil }
            let right = units.filter { Int(from[$0]) > line }
            let left = units.filter { Int(to[$0]) <= line }.sorted { to[$0] != to[$1] ? to[$0] > to[$1] : $0 > $1 }
            var rowEnd: [Int32] = []
            var rowStart: [Int32] = []
            var unitRow = [Int](repeating: -1, count: from.count)
            for unit in seated {
                unitRow[unit] = rowEnd.count
                rowEnd.append(to[unit])
                rowStart.append(from[unit])
            }
            for unit in right {
                var candidate = 0
                while candidate < rowEnd.count, rowEnd[candidate] + padding > from[unit] { candidate += 1 }
                if candidate == rowEnd.count {
                    rowEnd.append(to[unit])
                    rowStart.append(from[unit])
                } else {
                    rowEnd[candidate] = to[unit]
                }
                unitRow[unit] = candidate
            }
            for unit in left {
                var candidate = 0
                while candidate < rowStart.count, to[unit] + padding > rowStart[candidate] { candidate += 1 }
                if candidate == rowStart.count { rowStart.append(from[unit]) } else { rowStart[candidate] = from[unit] }
                unitRow[unit] = candidate
            }
            for (slot, index) in reads.enumerated() { row[index] = Int32(floor + unitRow[unitOf[slot]]) }
            return rowStart.count
        }
        // By where each read is drawn from, as REX packs since 2026-10-26: by
        // the aligned start, as PROD took them, reverse reads clipped on the
        // left sank to the bottom.
        let order = (0..<count).sorted {
            window.drawnStart($0) != window.drawnStart($1) ? window.drawnStart($0) < window.drawnStart($1) : $0 < $1
        }
        var pinnedRowCount = 0
        if !pinned.isEmpty {
            for index in order where pinned.contains(window.nameHash[index]) { place(index, allowedFrom: 0) }
            pinnedRowCount = rowEnds.count
            if pinnedRowCount > 0 { rowEnds.append(Int32.max) }
        }
        let unpinned = order.filter { pinned.isEmpty || !pinned.contains(window.nameHash[$0]) }
        var groups: [AlignmentWindow.Group] = []
        var groupOf = [Int8](repeating: -1, count: count)
        var rows = rowEnds.count
        if rules.groupBy == .none {
            rows += pack(unpinned, floor: rows)
        } else {
            var members = [[Int]](repeating: [], count: rules.groupBy.names.count)
            for index in unpinned {
                let group = window.groupIndex(index, by: rules.groupBy, at: junctions)
                groupOf[index] = Int8(group)
                members[group].append(index)
            }
            for (group, reads) in members.enumerated() where !reads.isEmpty {
                rows += 1
                let used = pack(reads, floor: rows)
                groups.append(AlignmentWindow.Group(index: group, name: rules.groupBy.names[group], firstRow: rows,
                                                    rows: used, reads: reads.count))
                rows += used
            }
        }
        return Layout(rows: row, rowCount: rows, pinnedRowCount: pinnedRowCount, groups: groups,
                      groupOf: groupOf)
    }

    /// Where a window built now lays its rows out otherwise, or nil.
    static func difference(_ window: AlignmentWindow, _ expected: Layout) -> String? {
        if Array(window.row) != expected.rows { return "rows" }
        if window.rowCount != expected.rowCount { return "row count" }
        if window.pinnedRowCount != expected.pinnedRowCount { return "pinned rows" }
        if window.groups != expected.groups { return "groups" }
        if Array(window.groupOf) != expected.groupOf { return "group of each read" }
        return nil
    }
}
