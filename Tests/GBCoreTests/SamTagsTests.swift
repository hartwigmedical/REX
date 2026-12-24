import Testing
@testable import GBCore

@Test func readsTheAlternativesOfAnXATag() {
    let hits = SamTags.alternatives("chr2,-1500,100M,3;HLA-A*01:01:01:01,+200,50M50S,0;")
    #expect(hits.map(\.contig) == ["chr2", "HLA-A*01:01:01:01"])
    #expect(hits.map(\.position) == [1500, 200])
    #expect(hits.map(\.isReverse) == [true, false])
    #expect(hits.map(\.editDistance) == [3, 0])
    #expect(hits.allSatisfy { $0.mappingQuality == nil })
}

@Test func readsTheSplitsOfAnSATag() {
    let splits = SamTags.splits("chr5,49622181,+,60S88M,60,2;chr1,100,-,88M60S,0,0;")
    #expect(splits.map(\.contig) == ["chr5", "chr1"])
    #expect(splits.map(\.position) == [49_622_181, 100])
    #expect(splits.map(\.isReverse) == [false, true])
    #expect(splits.map(\.cigar) == ["60S88M", "88M60S"])
    #expect(splits.map(\.mappingQuality) == [60, 0])
    #expect(splits.map(\.editDistance) == [2, 0])
}

@Test func skipsEntriesThatDoNotParse() {
    #expect(SamTags.alternatives("chr2,notanumber,100M,3;").isEmpty)
    #expect(SamTags.splits("chr5,49622181,+;").isEmpty)
}

/// A tag that holds nothing was left out of the Read pane, as if the read had none.
@Test func aTagThatHoldsNothingIsKept() throws {
    try withBam(["r\t0\tchr1\t101\t60\t10M\t*\t0\t0\tACGTACGTAC\t*\tXX:Z:\tNM:i:1\tXY:Z:a:b"]) { bam in
        let reader = try BamReader(path: bam)
        let read = try #require(try reader.detail(contig: "chr1", position: 100, nameHash: NameHash.of("r")))
        #expect(read.tags.map(\.0) == ["XX", "NM", "XY"] && read.tags.map(\.1) == ["", "1", "a:b"])
        let region = Exporter.Selection(regions: [Locus(contig: "chr1", start: 0, end: 200)])
        #expect(try Exporter.availableTags(sourcePath: bam, index: nil, selection: region) == ["NM", "XX", "XY"])
    }
}
