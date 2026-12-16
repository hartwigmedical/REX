import Foundation
import Testing
@testable import GBCore

/// 400 reads starting in one stretch of 50 bases, and 30 in the next.
private func deepLines() -> [String] {
    var lines: [(Int, String)] = []
    let bases = String(repeating: "A", count: 50)
    for number in 0..<400 {
        let pos = 1_001 + number % 50
        lines.append((pos, "deep\(number)\t0\tchr1\t\(pos)\t60\t50M\t*\t0\t0\t\(bases)\t*"))
    }
    for number in 0..<30 {
        let pos = 1_051 + number
        lines.append((pos, "shallow\(number)\t0\tchr1\t\(pos)\t60\t50M\t*\t0\t0\t\(bases)\t*"))
    }
    return lines.sorted { $0.0 < $1.0 }.map(\.1)
}

@Test func downsamplingKeepsTheSameReadsInEachStretchAndCoverageCountsEveryRead() throws {
    try withBam(deepLines(), contigLength: 10_000) { bam in
        for engine in [ReadEngine.htslib, .native] {
            let reader = try BamReader(path: bam, engine: engine)
            let locus = Locus(contig: "chr1", start: 0, end: 5_000)
            var rules = ReadRules()
            let everything = try AlignmentWindow.fetch(reader: reader, locus: locus, rules: rules)
            #expect(everything.count == 430 && everything.thinned.isEmpty, "\(engine)")

            rules.filter.downsample = true
            rules.filter.downsampleDepth = 100
            #expect(Downsampling.limit(depth: 100, readLength: 50) == 100)
            let thinned = try AlignmentWindow.fetch(reader: reader, locus: locus, rules: rules)
            let deep = (0..<thinned.count).filter { thinned.start[$0] / 50 == 20 }
            #expect(deep.count == 100, "\(engine)")
            #expect(thinned.count == 130, "\(engine)")
            #expect(thinned.thinned == [AlignmentWindow.Thinned(start: 1_000, end: 1_050, hidden: 300)], "\(engine)")
            #expect(thinned.coverage == everything.coverage, "\(engine)")

            // Another window over the same stretch keeps the same reads.
            let other = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 900, end: 1_200),
                                                  rules: rules)
            #expect(Set(other.nameHash) == Set(thinned.nameHash), "\(engine)")

            // A read searched for is kept, whatever its rank.
            let left = Set(everything.nameHash).subtracting(thinned.nameHash)
            let wanted = try #require(left.first)
            let pinned = try AlignmentWindow.fetch(reader: reader, locus: locus, pinned: [wanted], rules: rules)
            #expect(pinned.nameHash.contains(wanted), "\(engine)")
        }
    }
}

@Test func deepStretchesKeepExactlyTheSameReadsAsSortingAllRanks() {
    for n in [255, 256, 257, 50_000] {
        let hashes = ContiguousArray((0..<n).map { UInt64($0 % 711) })
        let candidates = (0..<n).reversed().filter { !$0.isMultiple(of: 101) }
        let sorted = candidates.sorted {
            (Downsampling.rank(hashes[$0]), $0) < (Downsampling.rank(hashes[$1]), $1)
        }
        for limit in [1, 17, n / 2, candidates.count - 1, candidates.count, n + 1] {
            var keep = [Bool](repeating: true, count: n)
            Downsampling.thin(candidates, hashes: hashes, limit: limit, keep: &keep)
            var expected = [Bool](repeating: true, count: n)
            for i in sorted.dropFirst(limit) { expected[i] = false }
            #expect(keep == expected)
        }
    }
}
