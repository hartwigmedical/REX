import CHTSlib

extension AlignmentWindow {
    /// What the reads say at one reference position, as IGV's coverage track
    /// counts it: the base each calls there, a deletion over it, and an
    /// insertion just after it, the forward and reverse strands apart.
    public struct BaseCounts: Equatable, Sendable {
        /// A, C, G, T and N, then a deletion and an insertion.
        public static let kinds = ["A", "C", "G", "T", "N", "DEL", "INS"]
        public var forward = [Int](repeating: 0, count: 7)
        public var reverse = [Int](repeating: 0, count: 7)

        public func count(_ kind: Int) -> Int { forward[kind] + reverse[kind] }
        /// The reads over the position: those with a base there and those
        /// deleting it. An insertion after it is beside the point.
        public var depth: Int { (0..<6).reduce(0) { $0 + count($1) } }
    }

    public func alleleCounts(minimumQuality: Int = 0) -> AlleleCounts? {
        alleleCounts(minimumQuality: minimumQuality, checkCancellation: {})
    }

    func alleleCounts(minimumQuality: Int, checkCancellation: () throws -> Void) rethrows -> AlleleCounts? {
        guard loadsSequence, locus.length > 0 else { return nil }
        try checkCancellation()
        var counts = [UInt32](repeating: 0, count: locus.length * 4)
        var qualities = [UInt32](repeating: 0, count: locus.length * 4)
        // BAM stores two calls per byte, high nibble first. Only the four
        // unambiguous codes (1, 2, 4, 8) contribute to the coverage colours.
        let kinds = [-1, 0, 1, -1, 2, -1, -1, -1, 3, -1, -1, -1, -1, -1, -1, -1]
        var buffer: [Segment] = []
        for i in 0..<count {
            if i & 511 == 511 { try checkCancellation() }
            let length = Int(sequenceLength[i])
            guard length > 0 else { continue }
            let bases = Int(sequenceOffset[i])
            guard bases >= 0, bases + (length + 1) / 2 <= sequenceArena.count else { continue }
            let scores = Int(qualityOffset[i])
            let hasScores = scores >= 0 && scores + length <= qualityArena.count
            segments(i, includeSoftClips: false, into: &buffer)
            for segment in buffer where segment.operation == .match || segment.operation == .equal
                || segment.operation == .diff {
                let first = max(segment.referenceStart, locus.start)
                let last = min(segment.referenceEnd, locus.end)
                guard first < last else { continue }
                let query = segment.queryStart + first - segment.referenceStart
                let span = min(last - first, length - query)
                guard span > 0 else { continue }
                for offset in 0..<span {
                    let q = query + offset
                    let raw = hasScores ? qualityArena[scores + q] : 0xff
                    if raw != 0xff, Int(raw) < minimumQuality { continue }
                    let packed = sequenceArena[bases + q / 2]
                    let kind = kinds[Int(q.isMultiple(of: 2) ? packed >> 4 : packed & 15)]
                    guard kind >= 0 else { continue }
                    let slot = (first - locus.start + offset) * 4 + kind
                    counts[slot] += 1
                    qualities[slot] += raw == 0xff ? 1 : UInt32(max(1, raw))
                }
            }
        }
        return AlleleCounts(start: locus.start, counts: counts, qualities: qualities)
    }

    /// Nil when the window holds no bases, zoomed out past them.
    public func baseCounts(at position: Int) -> BaseCounts? {
        guard loadsSequence else { return nil }
        var counts = BaseCounts()
        for i in 0..<count where Int(start[i]) <= position + 1 && Int(end[i]) >= position {
            let reverse = isReverse(i)
            func add(_ kind: Int) {
                if reverse { counts.reverse[kind] += 1 } else { counts.forward[kind] += 1 }
            }
            for segment in segments(i) {
                switch segment.operation {
                case .match, .equal, .diff:
                    guard position >= segment.referenceStart, position < segment.referenceEnd else { continue }
                    switch base(i, queryOffset: segment.queryStart + position - segment.referenceStart) & 0xDF {
                    case UInt8(ascii: "A"): add(0)
                    case UInt8(ascii: "C"): add(1)
                    case UInt8(ascii: "G"): add(2)
                    case UInt8(ascii: "T"): add(3)
                    default: add(4)
                    }
                case .deletion:
                    if position >= segment.referenceStart, position < segment.referenceEnd { add(5) }
                case .insertion:
                    if segment.referenceStart == position + 1 { add(6) }
                default:
                    continue
                }
            }
        }
        return counts
    }
}

/// A, C, G and T at each base of a window, as its reads call them, and the
/// qualities of each one's calls added up.
public struct AlleleCounts: Sendable, Equatable {
    public static let bases: [UInt8] = Array("ACGT".utf8)
    public let start: Int
    let counts: [UInt32]
    let qualities: [UInt32]
    var storageBytes: Int { (counts.count + qualities.count) * MemoryLayout<UInt32>.stride }

    public func counts(at position: Int) -> [Int]? {
        let at = position - start
        guard at >= 0, at < counts.count / 4 else { return nil }
        return (0..<4).map { Int(counts[at * 4 + $0]) }
    }

    public func otherShare(at position: Int, reference: UInt8) -> Double? {
        otherShare(in: counts, at: position, reference: reference)
    }

    /// The share of a base's summed call quality that is not the reference's,
    /// as IGV weighs a column: a call counts for as much as its quality.
    public func otherQualityShare(at position: Int, reference: UInt8) -> Double? {
        otherShare(in: qualities, at: position, reference: reference)
    }

    // A zoomed-out track checks every position. Sum the four values in
    // place, widening before addition so high depth cannot overflow UInt32.
    private func otherShare(in values: [UInt32], at position: Int, reference: UInt8) -> Double? {
        let at = position - start
        guard at >= 0, at < values.count / 4, let own = Self.bases.firstIndex(of: reference & 0xDF) else {
            return nil
        }
        let offset = at * 4
        let total = Int(values[offset]) + Int(values[offset + 1]) + Int(values[offset + 2]) + Int(values[offset + 3])
        return total == 0 ? nil : Double(total - Int(values[offset + own])) / Double(total)
    }
}
