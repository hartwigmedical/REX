import CHTSlib

extension AlignmentWindow {
    /// A splice junction the reads cross: the intron, from its first base to
    /// the base after its last, counted from 0, and how many reads cross it on
    /// each strand. A read's strand is its pair's first read's, which a
    /// stranded library's transcript is told by.
    public struct Junction: Sendable, Hashable {
        public let start: Int
        public let end: Int
        public var forward = 0
        public var reverse = 0

        public init(start: Int, end: Int, forward: Int = 0, reverse: Int = 0) {
            self.start = start
            self.end = end
            self.forward = forward
            self.reverse = reverse
        }

        public var count: Int { forward + reverse }
        public var length: Int { end - start }
    }

    /// Every junction the window's reads cross that reaches into `view`, in
    /// order of where it starts.
    public func junctions(over view: Locus) -> [Junction] {
        guard view.contig == locus.contig else { return [] }
        var found: [Int: Junction] = [:]
        for i in 0..<count {
            let reverse = isReverse(i) != (isPaired(i) && !isFirstInPair(i))
            var reference = Int(start[i])
            for operation in operations(i) {
                let raw = gb_cigar_op(operation)
                guard gb_cigar_type(raw) & 2 != 0 else { continue }
                let length = Int(gb_cigar_oplen(operation))
                if raw == UInt32(BAM_CREF_SKIP), reference < view.end, reference + length > view.start {
                    let key = reference << 32 | (reference + length)
                    var junction = found[key] ?? Junction(start: reference, end: reference + length)
                    if reverse { junction.reverse += 1 } else { junction.forward += 1 }
                    found[key] = junction
                }
                reference += length
            }
        }
        return found.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// The deepest coverage in each of `columns` equal stretches of `view`,
    /// for a plot narrower than the view has bases.
    public func depth(over view: Locus, columns: Int) -> [Int32] {
        guard view.contig == locus.contig, columns > 0, view.length > 0 else { return [] }
        var depths = [Int32](repeating: 0, count: columns)
        let from = max(view.start, locus.start), to = min(view.end, locus.end, locus.start + coverage.count)
        guard from < to else { return depths }
        for position in from..<to {
            let column = (position - view.start) * columns / view.length
            depths[column] = max(depths[column], coverage[position - locus.start])
        }
        return depths
    }
}
