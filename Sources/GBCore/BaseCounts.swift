import CHTSlib
import Foundation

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
        // Each stretch of the window is counted on a core of its own, from
        // every read over it. No two stretches share a column, so the counts
        // are exactly those of one pass over the reads, in any order.
        let bounds = stretches(count >= 1_000 ? NativeThreads.interactive : 1)
        counts.withUnsafeMutableBufferPointer { countBuffer in
            qualities.withUnsafeMutableBufferPointer { qualityBuffer in
                nonisolated(unsafe) let counted = countBuffer.baseAddress!, summed = qualityBuffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: bounds.count - 1) { piece in
                    countCalls(from: bounds[piece], to: bounds[piece + 1], minimumQuality: minimumQuality,
                               into: counted, qualities: summed)
                }
            }
        }
        // Counts made while the window was let go are not kept.
        try checkCancellation()
        return AlleleCounts(start: locus.start, counts: counts, qualities: qualities)
    }

    /// Where `pieces` stretches of the window begin and end, each over about
    /// as many aligned bases as the others, as the coverage counts them: the
    /// calls are what takes the time, and they bunch up over exons and
    /// pileups.
    private func stretches(_ pieces: Int) -> [Int] {
        let width = locus.length
        return coverage.withUnsafeBufferPointer { depth -> [Int] in
            let total = depth.count == width ? depth.reduce(0) { $0 + Int($1) } : 0
            guard pieces > 1, total > 0 else { return (0...pieces).map { locus.start + width * $0 / pieces } }
            var bounds = [locus.start]
            var sum = 0, at = 0
            while at < width {
                let next = min(width, at + 256)
                for offset in at..<next { sum += Int(depth[offset]) }
                at = next
                while bounds.count < pieces, sum * pieces >= total * bounds.count { bounds.append(locus.start + at) }
            }
            while bounds.count <= pieces { bounds.append(locus.end) }
            return bounds
        }
    }

    /// The calls the reads make in [from, to), added to that stretch's slots alone.
    private func countCalls(from: Int, to: Int, minimumQuality: Int,
                            into counts: UnsafeMutablePointer<UInt32>, qualities: UnsafeMutablePointer<UInt32>) {
        guard from < to else { return }
        // BAM stores two calls per byte, high nibble first. Only the four
        // unambiguous codes (1, 2, 4, 8) contribute to the coverage colours.
        let kinds = [-1, 0, 1, -1, 2, -1, -1, -1, 3, -1, -1, -1, -1, -1, -1, -1]
        var buffer: [Segment] = []
        sequenceArena.withUnsafeBufferPointer { sequence in
            qualityArena.withUnsafeBufferPointer { quality in
                for i in 0..<count where Int(start[i]) < to && Int(end[i]) > from {
                    let length = Int(sequenceLength[i])
                    guard length > 0 else { continue }
                    let bases = Int(sequenceOffset[i])
                    guard bases >= 0, bases + (length + 1) / 2 <= sequence.count else { continue }
                    let scores = Int(qualityOffset[i])
                    let hasScores = scores >= 0 && scores + length <= quality.count
                    segments(i, includeSoftClips: false, into: &buffer)
                    for segment in buffer where segment.operation == .match || segment.operation == .equal
                        || segment.operation == .diff {
                        let first = max(segment.referenceStart, from)
                        let last = min(segment.referenceEnd, to)
                        guard first < last else { continue }
                        let query = segment.queryStart + first - segment.referenceStart
                        let span = min(last - first, length - query)
                        guard span > 0 else { continue }
                        // The slot of query offset q is column + q * 4.
                        let column = (first - locus.start - query) * 4
                        for q in query..<(query + span) {
                            let raw = hasScores ? quality[scores + q] : 0xff
                            if raw != 0xff, Int(raw) < minimumQuality { continue }
                            let packed = sequence[bases + q / 2]
                            let kind = kinds[Int(q.isMultiple(of: 2) ? packed >> 4 : packed & 15)]
                            guard kind >= 0 else { continue }
                            let slot = column + q * 4 + kind
                            counts[slot] += 1
                            qualities[slot] += raw == 0xff ? 1 : UInt32(max(1, raw))
                        }
                    }
                }
            }
        }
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
