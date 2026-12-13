import Testing
@testable import GBCore

private func contig(_ name: String, mapped: Int64, unmapped: Int64 = 0, length: Int = 1_000)
    -> CoverageSurvey.ContigCoverage {
    CoverageSurvey.ContigCoverage(name: name, length: length, mapped: mapped, unmapped: unmapped)
}

@Test func chromosomesComeInKaryotypeOrderThenOtherThenUnmapped() {
    let bars = CoverageSurvey.chromosomeBars([
        contig("chr10", mapped: 10), contig("chrX", mapped: 23), contig("chr2", mapped: 2),
        contig("chrUn_KI270302v1", mapped: 5, length: 100), contig("chrM", mapped: 25),
        contig("chr1", mapped: 1, unmapped: 3), contig("HLA-A*01:01:01:01", mapped: 7, length: 50),
    ], unplaced: 4)
    #expect(bars.map(\.name) == ["chr1", "chr2", "chr10", "chrX", "chrM", "Other", "Unmapped"])
    #expect(bars.first { $0.name == "Other" }?.reads == 12)
    #expect(bars.first { $0.name == "Other" }?.contigs == 2)
    #expect(bars.first { $0.name == "Other" }?.length == 150)
    #expect(bars.last?.reads == 7)
}

@Test func namesWithoutChrAreChromosomesToo() {
    #expect(CoverageSurvey.karyotypeRank("1") == 1)
    #expect(CoverageSurvey.karyotypeRank("MT") == 25)
    #expect(CoverageSurvey.karyotypeRank("chr23") == nil)
    #expect(CoverageSurvey.karyotypeRank("chr1_KI270706v1_random") == nil)
}

@Test func thereIsAlwaysAnUnmappedBar() {
    #expect(CoverageSurvey.chromosomeBars([contig("chr1", mapped: 9)], unplaced: 0).map(\.name)
            == ["chr1", "Unmapped"])
}

@Test func aStretchsDepthIsSummedUpWithoutASort() throws {
    let counts: [Int32] = [0, 1, 2, 3, 4, 10, 30, 30]
    let depth = try #require(CoverageSurvey.depth(of: counts[...]))
    #expect(depth.bases == 8)
    #expect(depth.mean == 10)
    #expect(depth.median == 3)
    let shares: [Int: Double] = [1: 0.875, 10: 0.375, 20: 0.25, 30: 0.25]
    #expect(depth.atLeast == shares)
    let none: [Int32] = []
    #expect(CoverageSurvey.depth(of: none[...]) == nil)
}

@Test func fullDepthSummariesMatchExactCountsAcrossLargeDepthRanges() throws {
    for peak: Int32 in [0, 31, 256, 257, 100_000, .max] {
        let thresholds = [Int.min, -1, 0, 1, 1, 30, 31, Int(peak), Int(peak) + 1, Int.max]
        let buffer: [Int32] = [17, 0, peak, 30, 30, 1, peak, 8]
        for counts in [buffer[1...6], buffer[1...5], buffer[2...2]] {
            let summary = try #require(CoverageSurvey.depth(of: counts, thresholds: thresholds))
            #expect(summary.bases == counts.count)
            #expect(summary.mean == Double(counts.map(Int.init).reduce(0, +)) / Double(counts.count))
            #expect(summary.median == Int(counts.sorted()[(counts.count - 1) / 2]))
            for threshold in thresholds {
                let expected = counts.filter { $0 >= threshold }.count
                #expect(summary.atLeast[threshold] == Double(expected) / Double(counts.count))
            }
        }
    }
}
