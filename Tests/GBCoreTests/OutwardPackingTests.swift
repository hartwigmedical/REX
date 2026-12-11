import Foundation
import Testing
@testable import GBCore

/// A deep stretch between two shallow ones, as a small viral genome's
/// coverage often runs: unpaired 100 bp reads, each starting at random.
private func steppedLines(seed: UInt64) -> [String] {
    var random = SplitMix64(seed: seed)
    var starts: [Int] = []
    for (from, to, depth) in [(2_000, 6_000, 10), (8_000, 14_000, 300), (16_000, 19_000, 10)] {
        for _ in 0..<(depth * (to - from) / 100) {
            starts.append(from + Int(random.next() % UInt64(to - from - 100)))
        }
    }
    return starts.sorted().enumerated().map { number, start in
        ["r\(number)", number % 2 == 0 ? "0" : "16", "chr1", "\(start + 1)", "60", "100M", "*", "0", "0",
         String(repeating: "A", count: 100), "*"].joined(separator: "\t")
    }
}

/// How many other reads come within the two bases a row keeps between reads
/// of each read: no read is lower in the pile than that many rows, or a row
/// above it was free for it all along.
private func neighbours(in window: AlignmentWindow) -> [Int] {
    let padding = Int32(AlignmentWindow.rowPadding)
    let starts = window.drawnFrom.sorted()
    let ends = window.drawnTo.sorted()
    func countBelow(_ sorted: [Int32], _ value: Int32) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }
    return (0..<window.count).map { i in
        // Reads starting before this one's padded end, less those ending by
        // its padded start, less itself.
        countBelow(starts, window.drawnTo[i] + padding) - countBelow(ends, window.drawnFrom[i] - padding + 1) - 1
    }
}

private let engines: [ReadEngine] = [.htslib, .native]

/// Zoomed out over a deep stretch, a shallow one beside it showed few or none
/// of its reads in the rows on screen: the rows, packed from the window's
/// left, were put in order afterwards by the read each had at the line, so
/// the few rows a shallow stretch filled went anywhere down thousands.
@Test func aShallowStretchKeepsItsReadsInTheTopRows() throws {
    try withBam(steppedLines(seed: 11), contigLength: 20_000) { bam in
        for engine in engines {
            let reader = try BamReader(path: bam, engine: engine)
            for key in [ReadRules.SortKey.start, .strand] {
                var rules = ReadRules()
                rules.sortKey = key
                let window = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 20_000),
                                                       rules: rules, sortAt: 11_000)
                #expect(window.count > 18_000)
                let shallow = (0..<window.count).filter { window.start[$0] < 7_000 || window.start[$0] >= 15_000 }
                let lowest = shallow.map { Int(window.row[$0]) }.max() ?? 0
                #expect(lowest < 30, "\(engine) by \(key): a 10x stretch reached row \(lowest)")
            }
        }
    }
}

/// Holes opened in the pile wherever a row had no read, where the rows below
/// held reads that would have fitted: each read now sits no lower than the
/// reads around it push it.
@Test func noReadSitsLowerThanItsNeighboursPushIt() throws {
    try withBam(steppedLines(seed: 12), contigLength: 20_000) { bam in
        for engine in engines {
            let reader = try BamReader(path: bam, engine: engine)
            for key in [ReadRules.SortKey.start, .strand, .mappingQuality] {
                for descending in [false, true] {
                    var rules = ReadRules()
                    rules.sortKey = key
                    rules.sortDescending = descending
                    let window = try AlignmentWindow.fetch(reader: reader,
                                                           locus: Locus(contig: "chr1", start: 0, end: 20_000),
                                                           rules: rules, sortAt: 11_000)
                    let around = neighbours(in: window)
                    let pushedDown = (0..<window.count).filter { Int(window.row[$0]) > around[$0] }.count
                    #expect(pushedDown == 0, "\(engine) by \(key) \(descending): reads below a row free for them")
                }
            }
        }
    }
}

/// Zooming out about the line built the window again and moved every read:
/// packed outward from the line, the reads already in view keep their rows
/// and the new ones go round them.
@Test func rowsHoldStillAsTheViewWidensAboutTheLine() throws {
    try withBam(steppedLines(seed: 13), contigLength: 20_000) { bam in
        for engine in engines {
            let reader = try BamReader(path: bam, engine: engine)
            let narrow = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 9_000, end: 13_000),
                                                   sortAt: 11_000)
            let wide = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 20_000),
                                                 sortAt: 11_000)
            var rowInWide: [UInt64: Int32] = [:]
            for i in 0..<wide.count { rowInWide[wide.nameHash[i]] = wide.row[i] }
            let moved = (0..<narrow.count).filter { rowInWide[narrow.nameHash[$0]] != narrow.row[$0] }.count
            #expect(narrow.count > 10_000)
            #expect(moved == 0, "\(engine): reads of \(narrow.count) that changed row")
        }
    }
}

/// The rows the line crosses come first, in the order sorted by, as before.
@Test func theReadsAtTheLineStillComeFirstInOrder() throws {
    try withBam(steppedLines(seed: 14), contigLength: 20_000) { bam in
        for engine in engines {
            let reader = try BamReader(path: bam, engine: engine)
            let line = 11_000
            let window = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 20_000),
                                                   sortAt: line)
            let crossing = (0..<window.count)
                .filter { Int(window.drawnFrom[$0]) <= line && line < Int(window.drawnTo[$0]) }
                .sorted { window.row[$0] < window.row[$1] }
            #expect(crossing.map { Int(window.row[$0]) } == Array(0..<crossing.count), "\(engine)")
            #expect(zip(crossing, crossing.dropFirst()).allSatisfy { window.drawnFrom[$0] <= window.drawnFrom[$1] },
                    "\(engine)")
        }
    }
}
