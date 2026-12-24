import Foundation
#if canImport(os)
import os
#endif
import Testing
import CHTSlib
@testable import GBCore

private func sam(_ name: String, _ flag: Int, _ position: Int, mate: Int = 0, tags: String = "") -> String {
    "\(name)\t\(flag)\tchr1\t\(position)\t60\t10M\t\(mate > 0 ? "=" : "*")\t\(mate)\t0\t"
        + String(repeating: "A", count: 10) + "\t*" + (tags.isEmpty ? "" : "\t" + tags)
}

/// A pair whose first read aligns in the region, with its mate, a
/// supplementary and a secondary well outside it, a read in the region with
/// nothing elsewhere, and a read that has nothing to do with the region.
private let records = [
    sam("pair", 97, 11, mate: 501, tags: "SA:Z:chr1,701,+,10M,60,0;\tXA:Z:chr1,+901,10M,0;"),
    sam("inside", 0, 31),
    sam("unrelated", 0, 301),
    sam("pair", 145, 501, mate: 11),
    sam("pair", 2113, 701, tags: "SA:Z:chr1,11,+,10M,60,0;"),
    sam("pair", 321, 901),
]

private func namesAndFlags(_ bam: String) throws -> [String] {
    let reader = try BamReader(path: bam)
    var out: [String] = []
    _ = try reader.forEachRecord { record in
        out.append("\(String(cString: gb_qname(record)))/\(record.flag)@\(record.position)")
        return true
    }
    return out
}

@Test func aSliceFollowsMatesAndSupplementariesWhereverTheyAlign() throws {
    try withBam(records) { bam in
        let output = (bam as NSString).deletingLastPathComponent + "/slice.bam"
        let summary = try Slicer.slice(sourcePath: bam,
                                       regions: [Locus(contig: "chr1", start: 0, end: 60)],
                                       outputPath: output)
        #expect(summary.reads == 2)
        #expect(summary.indexPath != nil)
        // The secondary at 901 is listed only in XA, which the slicer does not
        // follow; without a name index it stays behind.
        #expect(try namesAndFlags(output)
                == ["pair/97@10", "inside/0@30", "pair/145@500", "pair/2113@700"])
    }
}

/// A read split twice can have two supplementaries of one flag from the same
/// base, which only their CIGARs tell apart. One was dropped.
@Test func aSliceKeepsAlignmentsOnlyTheirCigarsTellApart() throws {
    let split = ["read\t0\tchr1\t11\t60\t10M20S\t*\t0\t0\t\(String(repeating: "A", count: 30))\t*"
                    + "\tSA:Z:chr1,501,+,10S10M10S,60,0;chr1,501,+,20S10M,60,0;",
                 "read\t2048\tchr1\t501\t60\t10H10M10H\t*\t0\t0\t\(String(repeating: "A", count: 10))\t*",
                 "read\t2048\tchr1\t501\t60\t20H10M\t*\t0\t0\t\(String(repeating: "A", count: 10))\t*"]
    try withBam(split) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        let regions = [Locus(contig: "chr1", start: 0, end: 60)]
        #expect(try Slicer.slice(sourcePath: bam, regions: regions, outputPath: folder + "/slice.bam").recordsWritten == 3)

        // As an export's regions reach them twice, each is written once.
        let twice = [Locus(contig: "chr1", start: 400, end: 600), Locus(contig: "chr1", start: 500, end: 700)]
        let exported = try Exporter.exportBam(sourcePath: bam, index: nil, selection: Exporter.Selection(regions: twice),
                                              outputPrefix: folder + "/twice")
        #expect(exported.recordsWritten == 2)
    }
}

@Test func aSliceIsTheSameWithANameIndex() throws {
    try withBam(records) { bam in
        let output = (bam as NSString).deletingLastPathComponent + "/slice.bam"
        _ = try NameIndexBuilder(bamPath: bam, outputPath: bam + ".rni").build()
        let summary = try Slicer.slice(sourcePath: bam, nameIndex: NameIndexReader(path: bam + ".rni"),
                                       regions: [Locus(contig: "chr1", start: 0, end: 60)],
                                       outputPath: output)
        #expect(summary.followedByNameIndex)
        #expect(try namesAndFlags(output)
                == ["pair/97@10", "inside/0@30", "pair/145@500", "pair/2113@700", "pair/321@900"])
    }
}

@Test func aStoppedSliceWritesNothing() throws {
    try withBam(records) { bam in
        let output = (bam as NSString).deletingLastPathComponent + "/slice.bam"
        // Stopped as it starts following the reads elsewhere.
        let following = OSAllocatedUnfairLock(initialState: false)
        #expect(throws: Stopped.self) {
            try Slicer.slice(sourcePath: bam, regions: [Locus(contig: "chr1", start: 0, end: 60)],
                             outputPath: output, shouldStop: { following.withLock { $0 } },
                             progress: { fraction, _ in if fraction >= 0.5 { following.withLock { $0 = true } } })
        }
        #expect(!FileManager.default.fileExists(atPath: output))
    }
}

@Test func aSliceCannotBeWrittenOverItsSource() throws {
    try withBam(records) { bam in
        let before = try Data(contentsOf: URL(fileURLWithPath: bam))
        #expect(throws: ReadOnly.Refused.self) {
            try Slicer.slice(sourcePath: bam, regions: [Locus(contig: "chr1", start: 0, end: 60)],
                             outputPath: bam)
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: bam)) == before)
    }
}

@Test func aLargeRegionIsReadInPiecesWithEachRecordKeptOnce() throws {
    // The pieces meet at 50,000, which "across" lies over.
    try withBam([sam("across", 0, 49_996), sam("after", 0, 55_001)], contigLength: 60_000) { bam in
        let output = (bam as NSString).deletingLastPathComponent + "/slice.bam"
        let region = Locus(contig: "chr1", start: 0, end: 60_000)
        #expect(Slicer.pieces(of: region).map(\.regionString) == ["chr1:1-50000", "chr1:50001-60000"])
        _ = try Slicer.slice(sourcePath: bam, regions: [region], outputPath: output)
        #expect(try namesAndFlags(output) == ["across/0@49995", "after/0@55000"])
    }
}

@Test func recordsAtOnePlaceAreWrittenByNameThenFlag() throws {
    // However the readers happened to finish, the same slice is the same file.
    try withBam([sam("b", 0, 31), sam("a", 256, 31), sam("a", 0, 31)]) { bam in
        let output = (bam as NSString).deletingLastPathComponent + "/slice.bam"
        _ = try Slicer.slice(sourcePath: bam, regions: [Locus(contig: "chr1", start: 0, end: 60)],
                             outputPath: output)
        #expect(try namesAndFlags(output) == ["a/0@30", "a/256@30", "b/0@30"])
    }
}

@Test func placesCloseTogetherAreReadInOneQuery() {
    let places = [Slicer.Place(tid: 0, position: 100), Slicer.Place(tid: 0, position: 4_000),
                  Slicer.Place(tid: 0, position: 50_000), Slicer.Place(tid: 1, position: 10)]
    #expect(Slicer.merged(places).map { $0.places.count } == [2, 1, 1])
}

/// Every record as SAM text, tags and all, in file order.
private func samLines(_ bam: String) throws -> [String] {
    let reader = try BamReader(path: bam)
    var lines: [String] = []
    var line = kstring_t()
    defer { free(line.s) }
    _ = try reader.forEachRecord { record in
        if sam_format1(reader.headerPointer, record, &line) >= 0, let text = line.s {
            lines.append(String(cString: text))
        }
        return true
    }
    return lines
}

@Test func aSliceKeepsEveryRecordAsItWasTagsAndAll() throws {
    // Every record here is reachable from the region, so the slice must hold
    // the whole file, and hold it unchanged.
    let tagged = [
        sam("pair", 97, 11, mate: 501,
            tags: "SA:Z:chr1,701,+,10M,60,0;\tNM:i:1\tMD:Z:5A4\tUB:Z:ACGTACGT\tXS:i:12\tRG:Z:lane1"),
        sam("inside", 0, 31, tags: "NM:i:0\tAS:i:10\tXA:Z:chr1,+301,10M,1;"),
        sam("pair", 145, 501, mate: 11, tags: "NM:i:0\tHI:i:1\tNH:i:1"),
        sam("pair", 2113, 701, tags: "SA:Z:chr1,11,+,10M,60,0;\tNM:i:2\tBX:Z:AAAC-1"),
    ]
    try withBam(tagged) { bam in
        let output = (bam as NSString).deletingLastPathComponent + "/slice.bam"
        _ = try Slicer.slice(sourcePath: bam, regions: [Locus(contig: "chr1", start: 0, end: 60)],
                             outputPath: output)
        #expect(try samLines(output) == samLines(bam))
    }
}

@Test func regionsAreOneToALineOrSplitBySemicolons() {
    #expect(Slicer.entries(in: " chr1:1-10; chr1:20-30\nchr1\t40\t50\r\n\n;")
            == ["chr1:1-10", "chr1:20-30", "chr1\t40\t50"])
}
