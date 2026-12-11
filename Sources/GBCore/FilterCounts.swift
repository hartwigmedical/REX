import Foundation
import CHTSlib

/// The reads in a view, shown or not, counted by the kinds the Filter
/// panel's choices name: what it says beside each of them.
public struct FilterCounts: Sendable, Equatable {
    /// Every read in view, those the window holds and those it left out.
    public var total = 0
    /// Those the window holds, which are the ones drawn.
    public var shown = 0
    public var duplicates = 0
    public var secondary = 0
    public var supplementary = 0
    public var unmappedMates = 0
    public var clipped = 0
    public var mateElsewhere = 0
    /// Split reads, told by their SA tag, counted only while it is read.
    public var split = 0
    public var countsSplit = false
    /// Every read in view by its MAPQ, 0 to 255.
    public var mappingQualities = [Int](repeating: 0, count: 256)

    public init() {}

    /// Reads in view whose MAPQ is below `threshold`, which MAPQ at least
    /// hides.
    public func below(_ threshold: Int) -> Int {
        mappingQualities.prefix(min(max(threshold, 0), 256)).reduce(0, +)
    }

    /// Both counts together: every BAM in a view, or both halves of a split.
    public static func + (left: FilterCounts, right: FilterCounts) -> FilterCounts {
        var sum = left
        sum.total += right.total
        sum.shown += right.shown
        sum.duplicates += right.duplicates
        sum.secondary += right.secondary
        sum.supplementary += right.supplementary
        sum.unmappedMates += right.unmappedMates
        sum.clipped += right.clipped
        sum.mateElsewhere += right.mateElsewhere
        sum.split += right.split
        sum.countsSplit = left.countsSplit || right.countsSplit
        for quality in 0..<256 { sum.mappingQualities[quality] += right.mappingQualities[quality] }
        return sum
    }

    mutating func add(mapq: UInt8, kind: AlignmentWindow.ReadKind) {
        total += 1
        mappingQualities[Int(mapq)] += 1
        if kind.contains(.duplicate) { duplicates += 1 }
        if kind.contains(.secondary) { secondary += 1 }
        if kind.contains(.supplementary) { supplementary += 1 }
        if kind.contains(.unmapped) { unmappedMates += 1 }
        if kind.contains(.clipped) { clipped += 1 }
        if kind.contains(.mateElsewhere) { mateElsewhere += 1 }
        if kind.contains(.split) { split += 1 }
    }

    /// How many reads in view are of a kind Filter lists, nil for split
    /// reads while their SA tag is not read.
    public func count(of kind: ReadRules.Filter.Kind) -> Int? {
        switch kind {
        case .duplicate: duplicates
        case .secondary: secondary
        case .supplementary: supplementary
        case .unmappedMate: unmappedMates
        case .clipped: clipped
        case .split: countsSplit ? split : nil
        case .mateElsewhere: mateElsewhere
        }
    }
}

extension AlignmentWindow {
    /// The kinds of read the Filter panel's choices name, a bit each.
    public struct ReadKind: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let duplicate = ReadKind(rawValue: 1 << 0)
        public static let secondary = ReadKind(rawValue: 1 << 1)
        public static let supplementary = ReadKind(rawValue: 1 << 2)
        /// The unmapped half of a half-mapped pair, placed at its mate's.
        public static let unmapped = ReadKind(rawValue: 1 << 3)
        /// Clipped, soft or hard, as Only clipped reads takes it.
        public static let clipped = ReadKind(rawValue: 1 << 4)
        /// With an SA tag, known only while the tag is read.
        public static let split = ReadKind(rawValue: 1 << 5)
        /// Paired, its mate mapped on another contig.
        public static let mateElsewhere = ReadKind(rawValue: 1 << 6)

        init(flag: UInt16, clipped: Bool, split: Bool = false, mateElsewhere: Bool = false) {
            var kind: ReadKind = []
            if flag & UInt16(BAM_FDUP) != 0 { kind.insert(.duplicate) }
            if flag & UInt16(BAM_FSECONDARY) != 0 { kind.insert(.secondary) }
            if flag & UInt16(BAM_FSUPPLEMENTARY) != 0 { kind.insert(.supplementary) }
            if flag & UInt16(BAM_FUNMAP) != 0 { kind.insert(.unmapped) }
            if clipped { kind.insert(.clipped) }
            if split { kind.insert(.split) }
            if mateElsewhere { kind.insert(.mateElsewhere) }
            self = kind
        }

        /// Whether a CIGAR whose first and last operations these are is
        /// clipped: a clip comes only at an end, hard outside soft.
        static func clips(first: UInt32, last: UInt32) -> Bool {
            func clip(_ packed: UInt32) -> Bool {
                packed & 0xf == UInt32(BAM_CSOFT_CLIP) || packed & 0xf == UInt32(BAM_CHARD_CLIP)
            }
            return clip(first) || clip(last)
        }
    }

    /// The reads a window does not hold, column by column, in the order they
    /// were left out.
    public struct LeftOut: Sendable, Equatable {
        public internal(set) var start: ContiguousArray<Int32> = []
        public internal(set) var end: ContiguousArray<Int32> = []
        public internal(set) var mapq: ContiguousArray<UInt8> = []
        public internal(set) var kind: ContiguousArray<UInt8> = []

        public var count: Int { start.count }

        mutating func append(start: Int32, end: Int32, mapq: UInt8, kind: ReadKind) {
            self.start.append(start)
            self.end.append(end)
            self.mapq.append(mapq)
            self.kind.append(kind.rawValue)
        }
    }

    /// What kind of read the window's `index` is, by the Filter panel's names.
    public func kind(_ index: Int) -> ReadKind {
        let operations = Int(cigarCount[index])
        let first = Int(cigarOffset[index])
        let clipped = operations > 0 && ReadKind.clips(first: cigarArena[first], last: cigarArena[first + operations - 1])
        let split = tagText["SA"].map { $0.indices.contains(index) && !($0[index]?.isEmpty ?? true) } ?? false
        let elsewhere = flag[index] & UInt16(BAM_FPAIRED) != 0 && flag[index] & UInt16(BAM_FMUNMAP) == 0
            && mateTid[index] >= 0 && mateTid[index] != tidOfWindow
        return ReadKind(flag: flag[index], clipped: clipped, split: split, mateElsewhere: elsewhere)
    }

    /// Every read over `view`, held or left out, counted by its MAPQ and the
    /// kinds the Filter panel names: what the panel says, for one BAM.
    public func filterCounts(over view: Range<Int>) -> FilterCounts {
        var counts = FilterCounts()
        counts.countsSplit = requestedTags.contains("SA")
        // The window's reads are in the file's order, by start.
        for index in 0..<count {
            guard Int(start[index]) < view.upperBound else { break }
            guard Int(end[index]) > view.lowerBound else { continue }
            counts.add(mapq: mapq[index], kind: kind(index))
            counts.shown += 1
        }
        for index in 0..<leftOut.count
        where Int(leftOut.start[index]) < view.upperBound && Int(leftOut.end[index]) > view.lowerBound {
            counts.add(mapq: leftOut.mapq[index], kind: ReadKind(rawValue: leftOut.kind[index]))
        }
        return counts
    }
}
