import Testing
@testable import GBCore

/// A read of the view no longer wanted, as the view has moved on, stops
/// rather than running to its end: zooming out on a trackpad left one
/// running for every step, each on a reader of its own.
struct FetchStopTests {
    private let view = Locus(contig: "chr1", start: 0, end: 10_000)
    private let records = (0..<5_000).map { index in
        "read\(index)\t0\tchr1\t\(index * 2 + 1)\t60\t50M\t*\t0\t0\t" + String(repeating: "A", count: 50) + "\t*"
    }

    @Test(arguments: [ReadEngine.htslib, .native])
    func aFetchToldToStopThrowsRatherThanBuildingItsWindow(engine: ReadEngine) throws {
        try withBam(records, contigLength: 20_000) { bam in
            let reader = try BamReader(path: bam, engine: engine)
            #expect(throws: CancellationError.self) {
                try AlignmentWindow.fetch(reader: reader, locus: view, cacheWindow: false, prefetch: false,
                                          shouldStop: { true })
            }
        }
    }

    /// Asked again as it goes, not only before it starts: under htslib,
    /// which reads a remote BAM, between records.
    @Test(arguments: [ReadEngine.htslib, .native])
    func aFetchToldToStopPartWayStops(engine: ReadEngine) throws {
        try withBam(records, contigLength: 20_000) { bam in
            let reader = try BamReader(path: bam, engine: engine)
            var asked = 0
            #expect(throws: CancellationError.self) {
                try AlignmentWindow.fetch(reader: reader, locus: view, cacheWindow: false, prefetch: false,
                                          shouldStop: {
                                              asked += 1
                                              return asked > 1
                                          })
            }
            #expect(asked == 2)
        }
    }

    /// Never told to, it builds the window it always did, and a later fetch
    /// of the same view, after one that stopped, does too.
    @Test(arguments: [ReadEngine.htslib, .native])
    func aFetchNotToldToStopIsUnchanged(engine: ReadEngine) throws {
        try withBam(records, contigLength: 20_000) { bam in
            let reader = try BamReader(path: bam, engine: engine)
            let before = try AlignmentWindow.fetch(reader: reader, locus: view, cacheWindow: false, prefetch: false)
            _ = try? AlignmentWindow.fetch(reader: reader, locus: view, shouldStop: { true })
            let after = try AlignmentWindow.fetch(reader: reader, locus: view, shouldStop: { false })
            #expect(after.count == 5_000)
            #expect(after.count == before.count)
            #expect(after.coverage == before.coverage)
            #expect(after.row == before.row)
        }
    }
}
