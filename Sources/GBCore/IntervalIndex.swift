/// Zero-based intervals with an exclusive end on one contig.
protocol TrackInterval: Sendable {
    var start: Int { get }
    var end: Int { get }
}

extension FeatureTrack.Feature: TrackInterval {}
extension Variant: TrackInterval {}

/// A tree over blocks of sorted records. Each node stores the furthest
/// end below it, so a single long interval cannot force a scan of all
/// the short intervals it spans. Leaves hold up to 32 records.
struct IntervalIndex<Record: TrackInterval>: Sendable {
    private let records: [Record]
    private let ends: [Int]
    private static var blockSize: Int { 32 }

    var first: Record? { records.first }
    var count: Int { records.count }
    var maxEnd: Int { ends[1] }

    init(_ input: [Record]) {
        // Most files are in order as they come, and a copy of a whole genome's
        // calls is not a small one.
        let ordered = zip(input, input.dropFirst()).allSatisfy { $0.start <= $1.start }
        records = ordered ? input : input.sorted { $0.start < $1.start }
        var leaves = 1
        while leaves * Self.blockSize < input.count { leaves *= 2 }
        var tree = Array(repeating: 0, count: 2 * leaves)
        for i in records.indices {
            let leaf = leaves + i / Self.blockSize
            tree[leaf] = max(tree[leaf], records[i].end)
        }
        for node in (1..<leaves).reversed() {
            tree[node] = max(tree[node * 2], tree[node * 2 + 1])
        }
        ends = tree
    }

    func overlapping(_ locus: Locus) -> [Record] {
        var matches: [Record] = []
        func visit(_ node: Int, _ lower: Int, _ upper: Int) {
            guard ends[node] > locus.start, lower < records.count,
                  records[lower].start < locus.end else { return }
            if upper - lower <= Self.blockSize {
                for i in lower..<min(upper, records.count) {
                    if records[i].start >= locus.end { break }
                    if records[i].end > locus.start { matches.append(records[i]) }
                }
                return
            }
            let middle = (lower + upper) / 2
            visit(node * 2, lower, middle)
            visit(node * 2 + 1, middle, upper)
        }
        visit(1, 0, ends.count / 2 * Self.blockSize)
        return matches
    }
}
