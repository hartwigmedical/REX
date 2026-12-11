import Testing
@testable import GBCore

/// A pair's orientation as IGV writes it, each read's strand and number,
/// leftmost first, the same read from either read; none for a single read, a
/// mate on another contig, or a supplementary.
@Test func aPairsOrientationIsWrittenLeftmostFirstFromEitherRead() throws {
    let records = [
        "pair\t99\tchr1\t101\t60\t4M\t=\t201\t104\tAAAA\t*",
        "pair\t147\tchr1\t201\t60\t4M\t=\t101\t-104\tCCCC\t*",
        "far\t65\tchr1\t301\t60\t4M\tchr2\t101\t0\tGGGG\t*",
        "single\t0\tchr1\t401\t60\t4M\t*\t0\t0\tTTTT\t*",
        "pair\t2147\tchr1\t501\t60\t4M\t=\t101\t0\tAAAA\t*",
    ]
    try withBam(records, contigs: ["chr1", "chr2"]) { path in
        let reader = try BamReader(path: path)
        func detail(_ name: String, at position: Int, flag: UInt16) throws -> ReadDetail {
            try #require(try reader.detail(contig: "chr1", position: position, nameHash: NameHash.of(name), flag: flag))
        }
        let first = try detail("pair", at: 100, flag: 99)
        let second = try detail("pair", at: 200, flag: 147)
        #expect(first.pairEnd == "R1" && second.pairEnd == "R2")
        #expect(first.pairOrientation == "F1R2" && second.pairOrientation == "F1R2")
        #expect(try detail("far", at: 300, flag: 65).pairOrientation == nil)
        let single = try detail("single", at: 400, flag: 0)
        #expect(single.pairEnd.isEmpty && single.pairOrientation == nil)
        #expect(try detail("pair", at: 500, flag: 2147).pairOrientation == nil)
    }
}
