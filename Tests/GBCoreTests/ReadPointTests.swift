import Testing
@testable import GBCore

@Test func aClickFindsTheBaseTheDeletionOrTheInsertionUnderIt() throws {
    try withBam([
        "r\t0\tchr1\t11\t60\t2S3M2I2M1D3M\t*\t0\t0\tGGACGTTACAGT\tIIIIIIIIIIII",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        #expect(window.point(0, at: 8) == .base(position: 8, queryOffset: 0, clipped: true))
        #expect(window.point(0, at: 10) == .base(position: 10, queryOffset: 2, clipped: false))
        #expect(window.point(0, at: 13) == .base(position: 13, queryOffset: 7, clipped: false))
        #expect(window.point(0, at: 15) == .deletion(position: 15))
        #expect(window.point(0, at: 30) == nil)
        #expect(window.insertion(0, after: 12) == .insertion(after: 12, queryOffset: 5, length: 2))
        #expect(window.insertion(0, after: 11) == nil)
    }
}

@Test func aReadIsFoundOverItsSoftClipsWhereTheyAreDrawn() throws {
    try withBam([
        "r\t0\tchr1\t11\t60\t5M4S\t*\t0\t0\tACGTACCCC\tIIIIIIIII",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        #expect(window.read(atReference: 17, row: 0) == nil)
        #expect(window.read(atReference: 17, row: 0, includingClips: true) == 0)
        #expect(window.point(0, at: 17) == .base(position: 17, queryOffset: 7, clipped: true))
    }
}

@Test func ultimaTagsReadAsOneValueABase() {
    let (tp, t0) = UltimaTags.perBase([("tp", "c,0,-1,1"), ("t0", "+5I")])
    #expect(tp == [0, -1, 1])
    #expect(t0 == [10, 20, 40])
}

@Test func eachBaseOfAReadKnowsItsPlaceOnTheReference() throws {
    try withBam([
        "r\t0\tchr1\t11\t60\t2S3M2I2M1D3M\t*\t0\t0\tGGACGTTACAGT\tIIIIIIIIIIII",
    ]) { bam in
        let detail = try #require(try BamReader(path: bam).detail(contig: "chr1", position: 10, nameHash: NameHash.of("r")))
        #expect(detail.basePlaces == [.clipped(8), .clipped(9), .aligned(10), .aligned(11), .aligned(12),
                                      .inserted(after: 12), .inserted(after: 12), .aligned(13), .aligned(14),
                                      .aligned(16), .aligned(17), .aligned(18)])
    }
}

@Test func aWindowKnowsTheTopBaseQualityItsReadsCarry() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t4M\t*\t0\t0\tACGT\t+5IA",
        "b\t0\tchr1\t12\t60\t4M\t*\t0\t0\tACGT\t####",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        #expect(window.topQuality == 40)
    }
}

@Test func insertionSitesNeedEnoughReadsAndTakeTheLongest() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t5M2I5M\t*\t0\t0\tAAAAACCAAAAA\t*",
        "b\t0\tchr1\t11\t60\t5M3I5M\t*\t0\t0\tAAAAACCCAAAAA\t*",
        "c\t0\tchr1\t11\t60\t3M1I7M\t*\t0\t0\tAAACAAAAAAA\t*",
        "d\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        let sites = window.insertionSites(in: Locus(contig: "chr1", start: 0, end: 40))
        #expect(sites.map(\.position) == [15])
        #expect(sites.map(\.width) == [3])
        #expect(window.insertionSites(in: Locus(contig: "chr1", start: 0, end: 40), minimumReads: 1).map(\.position) == [13, 15])
    }
}

/// Every site where reads insert, the lone one too, with how many reads
/// insert there and the depth there, which the cut-off is applied to.
@Test func insertionCountsGiveEverySiteItsReadsAndDepth() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t5M2I5M\t*\t0\t0\tAAAAACCAAAAA\t*",
        "b\t0\tchr1\t11\t60\t5M3I5M\t*\t0\t0\tAAAAACCCAAAAA\t*",
        "c\t0\tchr1\t11\t60\t3M1I7M\t*\t0\t0\tAAACAAAAAAA\t*",
        "d\t0\tchr1\t11\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        let counts = window.insertionCounts(in: Locus(contig: "chr1", start: 0, end: 40))
        #expect(counts.map(\.position) == [13, 15])
        #expect(counts.map(\.reads) == [1, 2])
        #expect(counts.map(\.depth) == [4, 4])
        #expect(counts.map(\.width) == [1, 3])
        #expect(AlignmentWindow.recurs(reads: 2, depth: 4, minimumReads: 2, share: 0.05))
        #expect(!AlignmentWindow.recurs(reads: 1, depth: 4, minimumReads: 2, share: 0.05))
        #expect(!AlignmentWindow.recurs(reads: 2, depth: 100, minimumReads: 2, share: 0.05))
        #expect(AlignmentWindow.recurs(reads: 1, depth: 100, minimumReads: 1, share: 0))
    }
}

@Test func rowSlicesMatchFileOrderWithinEachPackedRow() throws {
    let records = (0..<600).map { i in
        "r\(i)\t\(i % 2 == 0 ? 0 : 16)\tchr1\t\(i / 20 * 25 + 1)\t60\t5M\t*\t0\t0\tAAAAA\t*"
    }
    try withBam(records) { bam in
        let locus = Locus(contig: "chr1", start: 0, end: 900)
        var rules = ReadRules()
        rules.groupBy = .strand
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: locus,
                                               pinned: [NameHash.of("r0")], rules: rules)
        #expect(window.readIndices(inRows: -4...Int.max).count == records.count)
        for row in -1...window.rowCount {
            let expected = window.row.indices.filter { Int(window.row[$0]) == row }
            #expect(window.readIndices(inRows: row...row).map(Int.init) == expected)
            for position in [1, 27, 503, 880] {
                let hit = expected.first { window.start[$0] <= position && window.end[$0] >= position }
                #expect(window.read(atReference: position, row: row) == hit)
            }
        }
        for rows in [-2...2, 3...4, 0...window.rowCount, 1000...1001] {
            let expected = window.row.indices.filter {
                rows.contains(Int(window.row[$0])) && window.end[$0] >= 50 && window.start[$0] <= 375
            }
            #expect(window.reads(inReferenceRange: 50...375, rows: rows) == expected)
        }
    }
}

@Test func insertionCountsFollowTheViewAndWidthCap() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t2S3M4I2M1D4M2I2M\t*\t0\t0\t*\t*",
        "b\t0\tchr1\t11\t60\t3M1I2M5N2I3M\t*\t0\t0\t*\t*",
        "c\t0\tchr1\t501\t60\t3M2I2M\t*\t0\t0\t*\t*",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 600))
        for (start, end, cap) in [(10, 21, 1), (13, 21, 30), (9, 20, 10), (500, 510, 30), (0, 40, 30)] {
            let view = Locus(contig: "chr1", start: start, end: end)
            let expected = Dictionary(grouping: (0..<window.count).flatMap { window.segments($0) }.filter {
                $0.operation == .insertion && $0.referenceStart > start && $0.referenceStart < end
            }, by: \.referenceStart)
            let sites = window.insertionCounts(in: view, cap: cap)
            #expect(sites.map(\.position) == expected.keys.sorted())
            for site in sites {
                let matches = try #require(expected[site.position])
                #expect(site.reads == matches.count)
                #expect(site.width == min(cap, matches.map(\.queryLength).max() ?? 0))
            }
        }
    }
}

@Test func reusingASegmentBufferClearsClipsAndGapsBetweenReads() throws {
    try withBam([
        "a\t0\tchr1\t11\t60\t2S3M2I2M1D3M\t*\t0\t0\tGGACGTTACAGT\t*",
        "b\t0\tchr1\t21\t60\t2S5M\t*\t0\t0\tGGAAAAA\t*",
        "c\t0\tchr1\t31\t60\t5M\t*\t0\t0\tAAAAA\t*",
    ]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 40))
        var buffer: [AlignmentWindow.Segment] = []
        window.segments(0, includeSoftClips: true, into: &buffer)
        #expect(buffer.map(\.referenceStart) == [8, 10, 13, 13, 15, 16])
        window.segments(1, includeSoftClips: true, into: &buffer)
        #expect(buffer.map(\.referenceStart) == [18, 20])
        window.segments(1, includeSoftClips: false, into: &buffer)
        #expect(buffer.map(\.queryStart) == [2])
        window.segments(2, includeSoftClips: true, into: &buffer)
        #expect(buffer.map(\.referenceStart) == [30])
    }
}
