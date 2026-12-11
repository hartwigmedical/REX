import Testing
@testable import GBCore

/// One of each kind of read the Filter panel names, in 100 to 300, and one
/// past it.
private let records = [
    "plain\t0\tchr1\t101\t60\t50M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*",
    "duplicate\t1024\tchr1\t111\t60\t50M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*",
    "secondary\t256\tchr1\t121\t0\t50M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*",
    "supplementary\t2048\tchr1\t131\t60\t30M20H\t*\t0\t0\t\(String(repeating: "A", count: 30))\t*",
    "clipped\t0\tchr1\t141\t60\t10S40M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*",
    "low\t0\tchr1\t151\t3\t50M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*",
    "pair\t137\tchr1\t161\t60\t50M\t=\t161\t0\t\(String(repeating: "A", count: 50))\t*",
    "pair\t69\tchr1\t161\t0\t*\t=\t161\t0\t\(String(repeating: "A", count: 50))\t*",
    "far\t0\tchr1\t351\t60\t20M\t*\t0\t0\t\(String(repeating: "A", count: 20))\t*",
]

private func windows(rules: ReadRules = ReadRules(), includeUnmapped: Bool = false,
                     _ check: (AlignmentWindow) throws -> Void) throws {
    try withBam(records) { bam in
        var built: [AlignmentWindow] = []
        for engine in [ReadEngine.htslib, .native] {
            let window = try AlignmentWindow.fetch(reader: BamReader(path: bam, engine: engine),
                                                   locus: Locus(contig: "chr1", start: 0, end: 400), rules: rules,
                                                   includeUnmapped: includeUnmapped, cacheWindow: false)
            // Every read the fetch met is held or left out.
            #expect(window.count + window.leftOut.count + window.omitted == window.totalFetched)
            try check(window)
            built.append(window)
        }
        #expect(built[0].leftOut == built[1].leftOut)
    }
}

@Test func theFilterPanelCountsEveryReadInViewShownOrNot() throws {
    try windows { window in
        let counts = window.filterCounts(over: 100..<300)
        // The duplicate and the unmapped mate are left out as REX starts,
        // and the read past 300 is out of view.
        #expect(counts.shown == 6)
        #expect(counts.total == 8)
        #expect(counts.duplicates == 1)
        #expect(counts.secondary == 1)
        #expect(counts.supplementary == 1)
        #expect(counts.unmappedMates == 1)
        // Hard clipped as well as soft.
        #expect(counts.clipped == 2)
        // MAPQ 0, the secondary and the unmapped mate; then the read at 3.
        #expect(counts.below(1) == 2)
        #expect(counts.below(10) == 3)
        #expect(counts.below(256) == 8)
    }
}

@Test func whatAFilterHidesIsStillCounted() throws {
    var rules = ReadRules()
    rules.filter.hideDuplicates = false
    rules.filter.minimumMappingQuality = 1
    try windows(rules: rules, includeUnmapped: true) { window in
        let counts = window.filterCounts(over: 100..<300)
        // The secondary and the unmapped mate, both MAPQ 0, are left out.
        #expect(counts.shown == 6)
        #expect(counts.total == 8)
        #expect(counts.secondary == 1)
        #expect(counts.unmappedMates == 1)
    }
}

@Test func readsDownsamplingThinsAreCountedAsNotShown() throws {
    let piled = (0..<40).map { "read\($0)\t0\tchr1\t101\t60\t50M\t*\t0\t0\t\(String(repeating: "A", count: 50))\t*" }
    var rules = ReadRules()
    rules.filter.downsample = true
    rules.filter.downsampleDepth = 10
    try withBam(piled) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam),
                                               locus: Locus(contig: "chr1", start: 0, end: 400), rules: rules)
        let counts = window.filterCounts(over: 0..<400)
        #expect(window.hiddenByDownsampling == 30)
        #expect(window.leftOut.count == 30)
        #expect(counts.shown == 10)
        #expect(counts.total == 40)
    }
}
