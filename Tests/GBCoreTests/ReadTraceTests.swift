import Testing
@testable import GBCore

/// A pair in view, its first read split, with the supplementary in view too,
/// and a read of another name.
private let records = [
    "pair\t97\tchr1\t11\t60\t10M\t=\t201\t0\tAAAAAAAAAA\t*\tSA:Z:chr1,301,+,5S5M,60,0;",
    "other\t0\tchr1\t101\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    "pair\t145\tchr1\t201\t60\t10M\t=\t11\t0\tAAAAAAAAAA\t*",
    "pair\t2145\tchr1\t301\t60\t5H5M\t=\t201\t0\tAAAAA\t*\tSA:Z:chr1,11,+,10M,60,0;",
]

private let view = Locus(contig: "chr1", start: 0, end: 400)

@Test func aReadInViewIsTracedFromTheLoadedRecordsAlone() throws {
    try withBam(records) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: view)
        let trace = ReadTracer.inView(name: "pair",
                                      sources: [(window: window, contigs: ["chr1"], indexed: false, label: "a.bam")])
        #expect(trace.entries.map { "\($0.kind.rawValue)@\($0.position) \($0.cigar) \($0.pairEnd)" }
                == ["primary@10 10M R1", "primary@200 10M R2", "supplementary@300 5H5M R1"])
        #expect(trace.partialSources == ["a.bam"])
    }
}

@Test func aMateOutOfViewIsTracedFromItsReadsOwnFields() throws {
    try withBam([records[0]]) { bam in
        let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: Locus(contig: "chr1", start: 0, end: 100))
        let trace = ReadTracer.inView(name: "pair",
                                      sources: [(window: window, contigs: ["chr1"], indexed: true, label: "a.bam")])
        #expect(trace.entries.map { "\($0.kind.rawValue)@\($0.position) \($0.pairEnd)" } == ["primary@10 R1", "mate@200 R2"])
        #expect(trace.partialSources.isEmpty)
    }
}

@Test func eachBamWithoutANameIndexIsTracedInItsOwnWindow() throws {
    // The second BAM holds the read and the first does not. Its own window is
    // the one to look in, not the first BAM's.
    try withBam([records[1]]) { first in
        try withBam(records) { second in
            let one = try BamReader(path: first), two = try BamReader(path: second)
            let trace = ReadTracer.trace(name: "pair", sources: [
                (reader: one, index: nil, window: try AlignmentWindow.fetch(reader: one, locus: view), label: "one"),
                (reader: two, index: nil, window: try AlignmentWindow.fetch(reader: two, locus: view), label: "two"),
            ])
            #expect(!trace.entries.isEmpty)
            #expect(trace.sources == ["two"])
            #expect(trace.entries.contains { $0.kind == .primary && $0.position == 200 })
            #expect(trace.partialSources == ["one", "two"])
        }
    }
}

@Test func aTraceFollowsTheFiltersTheViewDoes() {
    func entry(_ id: String, _ kind: ReadTraceEntry.Kind, mapq: Int) -> ReadTraceEntry {
        ReadTraceEntry(id: id, source: "bam", contig: "chr1", position: 100, endPosition: 250, mappingQuality: mapq,
                       cigar: "150M", isReverse: false, kind: kind, pairEnd: "R1")
    }
    let trace = ReadTrace(name: "r", entries: [entry("p", .primary, mapq: 60), entry("s", .secondary, mapq: 0),
                                               entry("sa", .supplementary, mapq: 5), entry("m", .mate, mapq: -1)],
                          partialSources: [])
    var filter = ReadRules.Filter()
    #expect(trace.following(filter).hidden == 0)
    filter.hideSecondary = true
    filter.minimumMappingQuality = 10
    let shown = trace.following(filter)
    #expect(shown.trace.entries.map(\.id) == ["p", "m"])
    #expect(shown.hidden == 2)
}
