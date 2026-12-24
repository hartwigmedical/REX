import Testing
@testable import GBCore

private func withWindowFixture(_ body: (BamReader) throws -> Void) throws {
    try withBam([
        "split\t0\tchr1\t11\t60\t2H3S4M2D3M5N2=1X2S4H\t*\t0\t0\t" + String(repeating: "A", count: 15) + "\t*",
        "plain\t0\tchr1\t11\t60\t20M\t*\t0\t0\t" + String(repeating: "A", count: 20) + "\t*",
    ]) { try body(BamReader(path: $0)) }
}

@Test func coverageCountsAlignedBasesAndIncludesOmittedReads() throws {
    try withWindowFixture { reader in
        let locus = Locus(contig: "chr1", start: 12, end: 32)
        let window = try AlignmentWindow.fetch(reader: reader, locus: locus, safetyCeiling: 0)
        #expect(window.count == 0)
        #expect(window.omitted == 2)
        #expect(window.coverage == [2, 2, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 0, 0])
    }
}

@Test func defaultWindowsKeepReadsBeyondTheFormerSafetyCeiling() throws {
    let early = (0..<300_000).map { index in
        "synthetic\(index)\t0\tchr1\t\(index / 10 + 1)\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*"
    }
    let later = "later\t0\tchr1\t40001\t60\t10M\t*\t0\t0\tCCCCCCCCCC\t*"
    try withBam(early + [later], contigLength: 50_000) { bam in
        for engine in [ReadEngine.htslib, .native] {
            let reader = try BamReader(path: bam, engine: engine)
            let window = try AlignmentWindow.fetch(reader: reader, locus: Locus(contig: "chr1", start: 0, end: 50_000))
            #expect(window.count == 300_001, "\(engine)")
            #expect(window.omitted == 0, "\(engine)")
            #expect(window.start.last == 40_000, "\(engine)")
            #expect(window.coverage[40_000] == 1, "\(engine)")
            #expect(window.baseCounts(at: 40_000)?.depth == 1, "\(engine)")
        }
    }
}

@Test func softClipsInsideHardClipsAreFilteredAndPacked() throws {
    try withWindowFixture { reader in
        var rules = ReadRules()
        rules.filter.requireSoftClip = true
        let window = try AlignmentWindow.fetch(reader: reader,
            locus: Locus(contig: "chr1", start: 0, end: 40), rules: rules)
        #expect(window.count == 1)
        #expect(window.leadingClip(0) == 3)
        #expect(window.trailingClip(0) == 2)
        #expect(window.softClipLengths(0).leading == 3)
        #expect(window.softClipLengths(0).trailing == 2)
        #expect(window.drawnStart(0) == 7)
        #expect(window.drawnEnd(0) == 29)
    }
}

@Test func onlyAPairsPrimaryRecordsShareItsRow() throws {
    // A supplementary of the pair lands on a read already packed in the
    // pair's row, and has to go to a row of its own.
    let line = { (flag: Int, position: Int, mate: Int) in
        "pair\t\(flag)\tchr1\t\(position)\t60\t10M\t=\t\(mate)\t0\t" + String(repeating: "A", count: 10) + "\t*"
    }
    try withBam([line(97, 11, 51), line(145, 51, 11),
                 "other\t0\tchr1\t301\t60\t10M\t*\t0\t0\t" + String(repeating: "A", count: 10) + "\t*",
                 line(2145, 305, 51)]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                               locus: Locus(contig: "chr1", start: 0, end: 400),
                                               viewAsPairs: true)
        #expect(Array(window.row) == [0, 0, 0, 1])
    }
}

@Test func aRuleCanPickOutReadsByTheirLongestIntron() throws {
    // A read bridging two genes three megabases apart, as ERG and TMPRSS2 are,
    // beside one spliced across an ordinary intron.
    let bases = String(repeating: "A", count: 20)
    try withBam([
        "bridge\t0\tchr1\t11\t60\t10M3074558N10M\t*\t0\t0\t\(bases)\t*",
        "spliced\t0\tchr1\t21\t60\t10M1500N10M\t*\t0\t0\t\(bases)\t*",
    ], contigLength: 4_000_000) { bam in
        var rules = ReadRules()
        var rule = ReadRules.TagRule()
        rule.whenExpression = "intron >= 3000000"
        rules.tagRules = [rule]
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                               locus: Locus(contig: "chr1", start: 0, end: 2_000), rules: rules)
        #expect(Array(window.ruleMatch) == [0, -1])
    }
}

@Test func anExpressionThatCannotBeReadColoursNothing() throws {
    // Half typed, it read as the tag and condition it hides, NM is present,
    // and every read with an NM took the rule's colour.
    let bases = String(repeating: "A", count: 20)
    try withBam([
        "low\t0\tchr1\t11\t3\t20M\t*\t0\t0\t\(bases)\t*\tNM:i:1",
        "high\t0\tchr1\t21\t60\t20M\t*\t0\t0\t\(bases)\t*\tNM:i:0",
    ]) { bam in
        var rules = ReadRules()
        var rule = ReadRules.TagRule()
        rule.whenExpression = "mapq <"
        rules.tagRules = [rule]
        let fetch = { try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                                locus: Locus(contig: "chr1", start: 0, end: 200), rules: rules) }
        let broken = try fetch()
        #expect(Array(broken.ruleMatch) == [-1, -1])
        rules.tagRules[0].whenExpression = "mapq < 30"
        let mended = try fetch()
        #expect(Array(mended.ruleMatch) == [0, -1])
    }
}

@Test func mismatchesLeaveOutTheBasesAnIndelAdds() throws {
    // NM 5 over a 3 base deletion is two mismatches; NM 2 with no indel is two.
    let bases = String(repeating: "A", count: 20)
    try withBam([
        "deleted\t0\tchr1\t11\t60\t10M3D10M\t*\t0\t0\t\(bases)\t*\tNM:i:5",
        "plain\t0\tchr1\t21\t60\t20M\t*\t0\t0\t\(bases)\t*\tNM:i:2",
        "three\t0\tchr1\t31\t60\t20M\t*\t0\t0\t\(bases)\t*\tNM:i:3",
    ]) { bam in
        var rules = ReadRules()
        var rule = ReadRules.TagRule()
        rule.whenExpression = "mismatches == 2"
        rules.tagRules = [rule]
        #expect(rules.requiredTags == ["NM"])
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                               locus: Locus(contig: "chr1", start: 0, end: 200), rules: rules)
        #expect(Array(window.ruleMatch) == [0, 0, -1])
    }
}

@Test func descendingSortPreservesInputOrderForTies() throws {
    try withWindowFixture { reader in
        var rules = ReadRules()
        rules.sortDescending = true
        rules.sortKey = .mappingQuality
        let window = try AlignmentWindow.fetch(reader: reader,
            locus: Locus(contig: "chr1", start: 0, end: 40), rules: rules)
        #expect(Array(window.row) == [0, 1])
    }
}

@Test func aViewCountsTheRecordsItShowsNotTheMarginFetchedBesideIt() throws {
    // Fetched with a margin either side, as the browser fetches, the window
    // holds reads the view does not show; the export's "in view" counted them.
    let read = { (name: String, position: Int) in
        "\(name)\t0\tchr1\t\(position)\t60\t10M\t*\t0\t0\t" + String(repeating: "A", count: 10) + "\t*"
    }
    try withBam([read("before", 11), read("edge", 95), read("inside", 151), read("after", 401)]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                               locus: Locus(contig: "chr1", start: 0, end: 500))
        #expect(window.count == 4)
        // 0-based half open: "edge" covers 94..<104, so it overlaps from 100.
        #expect(window.count(overlapping: Locus(contig: "chr1", start: 100, end: 300)) == 2)
        #expect(window.count(overlapping: Locus(contig: "chr2", start: 100, end: 300)) == 0)
    }
}

/// A view of more than 2^31 bases ended REX: where a read's bases start was
/// counted in 32 bits, and went below zero.
@Test func readsBasesStartWhereTheyDoHoweverDeepTheView() {
    let columns = [[1_000_000_001, 0, 1_000_000_000], [2, 1_500_000_000, 7]].map { lengths in
        let column = WindowColumn<Int32>()
        for length in lengths { column.append(Int32(length)) }
        return column
    }
    #expect(Array(AlignmentWindow.offsets(columns) { $0 })
        == [0, 1_000_000_001, 1_000_000_001, 2_000_000_001, 2_000_000_003, 3_500_000_003])
    #expect(Array(AlignmentWindow.offsets(columns) { ($0 + 1) / 2 })
        == [0, 500_000_001, 500_000_001, 1_000_000_001, 1_000_000_002, 1_750_000_002])
}
