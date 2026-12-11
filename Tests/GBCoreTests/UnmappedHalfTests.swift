import Testing
@testable import GBCore

/// The unmapped half of a half-mapped pair is left out of a window unless
/// asked for. Kept, it spans its length from its mate's place, takes a row
/// of its own even viewed as pairs, and adds nothing to the depth; a window
/// kept without it never stands in for one with it.
@Test func anUnmappedHalfIsKeptOnlyWhenAskedForInARowOfItsOwn() throws {
    let bases = String(repeating: "A", count: 50)
    let records = ["pair\t73\tchr1\t101\t60\t50M\t=\t101\t0\t\(bases)\t*",
                   "pair\t133\tchr1\t101\t0\t*\t=\t101\t0\t\(bases)\t*"]
    try withBam(records) { bam in
        for engine in [ReadEngine.native, .htslib] {
            let reader = try BamReader(path: bam, engine: engine)
            let locus = Locus(contig: "chr1", start: 0, end: 400)
            let hidden = try AlignmentWindow.fetch(reader: reader, locus: locus)
            #expect(hidden.count == 1)
            for pairs in [false, true] {
                let shown = try AlignmentWindow.fetch(reader: reader, locus: locus, viewAsPairs: pairs,
                                                      includeUnmapped: true)
                #expect(shown.count == 2)
                let unmapped = try #require((0..<shown.count).first { shown.isUnmapped($0) })
                #expect(shown.start[unmapped] == 100 && shown.end[unmapped] == 150)
                #expect(shown.row[0] != shown.row[1])
                #expect(Array(shown.coverage) == Array(hidden.coverage))
            }
        }
    }
}
