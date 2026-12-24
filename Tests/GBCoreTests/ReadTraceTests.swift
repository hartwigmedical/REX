import Foundation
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
private let first = UUID(), second = UUID()

/// The trace of "pair" in one BAM, from the records loaded over `view` alone.
private func inView(_ bam: String, over view: Locus = view, indexed: Bool = false) throws -> ReadTrace {
    let window = try AlignmentWindow.fetch(reader: BamReader(path: bam), locus: view)
    return ReadTracer.trace(name: "pair", parts: [
        ReadTracer.inView(name: "pair", in: first, window: window, contigs: ["chr1"], indexed: indexed),
    ])
}

/// The trace of "pair" in one BAM, its records read again.
private func inFull(_ bam: String, over view: Locus = view) throws -> ReadTrace {
    let reader = try BamReader(path: bam)
    let window = try AlignmentWindow.fetch(reader: reader, locus: view)
    return ReadTracer.trace(name: "pair", parts: [
        try ReadTracer.part(of: "pair", in: first, reader: reader, index: nil, window: window),
    ])
}

private func words(_ trace: ReadTrace) -> [String] {
    trace.entries.map { "\($0.kind.rawValue)@\($0.position) \($0.cigar) \($0.pairEnd)" }
}

@Test func aReadInViewIsTracedFromTheLoadedRecordsAlone() throws {
    try withBam(records) { bam in
        let trace = try inView(bam)
        #expect(words(trace) == ["primary@10 10M R1", "primary@200 10M R2", "supplementary@300 5H5M R1"])
        #expect(trace.partialSources == [first])
        let full = try inFull(bam)
        #expect(words(full) == words(trace), "nothing twice, as its own record and from an SA tag")
    }
}

/// Each place was one alignment, so of a pair whose reads start together,
/// as a short insert's do, only one was listed.
@Test func bothReadsOfAPairThatStartsTogetherAreTraced() throws {
    let together = ["pair\t99\tchr1\t101\t60\t10M\t=\t101\t10\tAAAAAAAAAA\t*",
                    "pair\t147\tchr1\t101\t60\t10M\t=\t101\t-10\tAAAAAAAAAA\t*"]
    try withBam(together) { bam in
        let both = ["primary@100 10M R1", "primary@100 10M R2"]
        for trace in [try inView(bam), try inFull(bam)] { #expect(words(trace).sorted() == both) }
    }
}

/// One read spliced two ways from the same base, as RNA aligners give.
@Test func alignmentsThatDifferInTheirCigarAloneAreBothTraced() throws {
    let spliced = ["pair\t0\tchr1\t101\t3\t5M20N5M\t*\t0\t0\tAAAAAAAAAA\t*",
                   "pair\t256\tchr1\t101\t3\t5M40N5M\t*\t0\t0\tAAAAAAAAAA\t*",
                   "pair\t256\tchr1\t101\t3\t5M60N5M\t*\t0\t0\tAAAAAAAAAA\t*"]
    try withBam(spliced) { bam in
        let all = ["primary@100 5M20N5M ", "secondary@100 5M40N5M ", "secondary@100 5M60N5M "]
        for trace in [try inView(bam), try inFull(bam)] { #expect(words(trace).sorted() == all) }
        let reader = try BamReader(path: bam)
        let window = try AlignmentWindow.fetch(reader: reader, locus: view)
        let read = try (0..<window.count).map { try reader.detail(contig: "chr1", record: window.recordKey($0))?.cigar }
        #expect(Set(read) == ["5M20N5M", "5M40N5M", "5M60N5M"], "each record's own, not the first there")
    }
}

/// Seen from its supplementary alone, the place its SA tag names first is
/// its primary.
@Test func theFirstPlaceASupplementaryNamesIsThePrimary() throws {
    try withBam(records) { bam in
        let trace = try inFull(bam, over: Locus(contig: "chr1", start: 290, end: 400))
        #expect(words(trace) == ["primary@10 10M R1", "mate@200  R2", "supplementary@300 5H5M R1"])
    }
}

@Test func aMateOutOfViewIsTracedFromItsReadsOwnFields() throws {
    try withBam([records[0]]) { bam in
        let trace = try inView(bam, over: Locus(contig: "chr1", start: 0, end: 100), indexed: true)
        #expect(trace.entries.map { "\($0.kind.rawValue)@\($0.position) \($0.pairEnd)" } == ["primary@10 R1", "mate@200 R2"])
        #expect(trace.partialSources.isEmpty)
    }
}

@Test func eachBamWithoutANameIndexIsTracedInItsOwnWindow() throws {
    // The second BAM holds the read and the first does not. Its own window is
    // the one to look in, not the first BAM's.
    try withBam([records[1]]) { without in
        try withBam(records) { with in
            let parts = try [(first, without), (second, with)].map { id, path in
                let reader = try BamReader(path: path)
                return try ReadTracer.part(of: "pair", in: id, reader: reader, index: nil,
                                           window: try AlignmentWindow.fetch(reader: reader, locus: view))
            }
            let trace = ReadTracer.trace(name: "pair", parts: parts)
            #expect(!trace.entries.isEmpty)
            #expect(trace.sources == [second])
            #expect(trace.entries.contains { $0.kind == .primary && $0.position == 200 })
            #expect(trace.partialSources == [first, second])
        }
    }
}

@Test func aTraceFollowsTheFiltersTheViewDoes() {
    func entry(_ id: String, _ kind: ReadTraceEntry.Kind, mapq: Int) -> ReadTraceEntry {
        ReadTraceEntry(id: id, source: first, contig: "chr1", position: 100, endPosition: 250, mappingQuality: mapq,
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

@Test func anAlignmentIsWhatItsOwnRecordSaysNotWhatAnotherPartsSATagSays() throws {
    // The supplementary's SA names the primary at 11, with a MAPQ: the primary's
    // own record, read from the window, is the one to keep.
    try withBam(records) { bam in
        let reader = try BamReader(path: bam)
        let trace = ReadTracer.trace(name: "pair", parts: [
            try ReadTracer.part(of: "pair", in: UUID(), reader: reader, index: nil,
                                window: AlignmentWindow.fetch(reader: reader, locus: view)),
        ])
        #expect(trace.entries.map { "\($0.kind.rawValue)@\($0.position) \($0.cigar)" }
                == ["primary@10 10M", "primary@200 10M", "supplementary@300 5H5M"])
    }
}
