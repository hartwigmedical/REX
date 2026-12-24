import Foundation
import Testing
@testable import GBCore

// At 101: a read at MAPQ 60, one at MAPQ 10, and a duplicate at MAPQ 60.
private let reads = [
    "high\t0\tchr1\t101\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    "low\t0\tchr1\t101\t10\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
    "copy\t1024\tchr1\t101\t60\t10M\t*\t0\t0\tAAAAAAAAAA\t*",
]

@Test func anExportLeavesOutWhatItsSamtoolsLineLeavesOut() throws {
    try withBam(reads) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        let region = [Locus(contig: "chr1", start: 0, end: 1000)]

        var above20 = ReadRules.Filter()
        above20.minimumMappingQuality = 20
        let filtered = Exporter.Selection(regions: region, filter: above20)
        let written = try Exporter.exportBam(sourcePath: bam, index: nil, selection: filtered,
                                             outputPrefix: folder + "/filtered")
        #expect(written.recordsWritten == 1)
        // A fixed path: the fixture's has a UUID in it, which can hold an -F.
        let command = try Exporter.samtoolsCommand(sourcePath: "in.bam", selection: filtered,
                                                   outputPath: "out.bam", namesFile: nil)
        #expect(command.contains("-q 20") && command.contains("-F 0x400"))

        var none = ReadRules.Filter()
        none.hideDuplicates = false
        let everything = Exporter.Selection(regions: region, filter: none)
        let all = try Exporter.exportBam(sourcePath: bam, index: nil, selection: everything,
                                         outputPrefix: folder + "/everything")
        #expect(all.recordsWritten == 3)
        let plain = try Exporter.samtoolsCommand(sourcePath: "in.bam", selection: everything,
                                                 outputPath: "out.bam", namesFile: nil)
        #expect(!plain.contains("-q") && !plain.contains("-F"))
    }
}

@Test func aRecordPickedAloneIsExportedWithoutItsMate() throws {
    let pair = [
        "p\t99\tchr1\t101\t60\t10M\t=\t201\t110\tAAAAAAAAAA\t*",
        "p\t147\tchr1\t201\t60\t10M\t=\t101\t-110\tAAAAAAAAAA\t*",
    ]
    try withBam(pair) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        let name: Set<UInt64> = [NameHash.of("p")]
        let region = [Locus(contig: "chr1", start: 0, end: 1000)]
        let both = try Exporter.exportBam(sourcePath: bam, index: nil,
                                          selection: Exporter.Selection(names: name, regions: region),
                                          outputPrefix: folder + "/both")
        #expect(both.recordsWritten == 2)
        let first = AlignmentWindow.RecordKey(nameHash: NameHash.of("p"), position: 100, flag: 99)
        let alone = try Exporter.exportBam(sourcePath: bam, index: nil,
                                           selection: Exporter.Selection(names: name, regions: region, records: [first]),
                                           outputPrefix: folder + "/alone")
        #expect(alone.recordsWritten == 1)
    }
}

/// A read picked before a pan is looked for where it was seen, as well as in
/// view, and a record both reach is written once.
@Test func aSelectedReadOutOfViewIsFoundWhereItWasSeenAndWrittenOnce() throws {
    let pair = [
        "p\t99\tchr1\t101\t60\t10M\t=\t201\t110\tAAAAAAAAAA\t*",
        "p\t147\tchr1\t201\t60\t10M\t=\t101\t-110\tAAAAAAAAAA\t*",
    ]
    try withBam(pair) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        let name: Set<UInt64> = [NameHash.of("p")]
        let seen = Locus(contig: "chr1", start: 100, end: 101)
        let elsewhere = try Exporter.exportBam(sourcePath: bam, index: nil,
                                               selection: Exporter.Selection(names: name, regions: [
                                                   Locus(contig: "chr1", start: 500, end: 900), seen]),
                                               outputPrefix: folder + "/elsewhere")
        #expect(elsewhere.recordsWritten == 1)
        let both = try Exporter.exportBam(sourcePath: bam, index: nil,
                                          selection: Exporter.Selection(names: name, regions: [
                                              Locus(contig: "chr1", start: 0, end: 1000), seen]),
                                          outputPrefix: folder + "/both")
        #expect(both.recordsWritten == 2)
    }
}

@Test func anExportSaysHowFarThroughItIs() throws {
    // Once at the end of each region swept, at the least, so a bar moves
    // even where the reads are too few to be counted out along the way.
    try withBam(reads) { bam in
        var heard: [Double] = []
        _ = try Exporter.gather(reader: BamReader(path: bam), index: nil,
                                selection: Exporter.Selection(regions: [Locus(contig: "chr1", start: 0, end: 500),
                                                                       Locus(contig: "chr1", start: 500, end: 1000)]),
                                progress: { heard.append($0) }) { _ in }
        #expect(heard == [0.5, 1.0])
    }
}

@Test func aTableCarriesPairEndLengthSequenceQualitiesAndUltimaTags() throws {
    try withBam(["u\t65\tchr1\t101\t60\t4M\t=\t301\t0\tACGT\t+5IA\ttp:B:c,0,-1,1,0\tt0:Z:5555"]) { bam in
        let folder = (bam as NSString).deletingLastPathComponent
        let output = folder + "/table.tsv"
        _ = try Exporter.exportTable(sourcePath: bam, sourceLabel: "test", index: nil,
                                     selection: Exporter.Selection(regions: [Locus(contig: "chr1", start: 0, end: 1000)]),
                                     columns: [.readName, .pairEnd, .readLength, .sequence, .qualities],
                                     tags: ["tp", "t0"], outputPath: output)
        let lines = try String(contentsOfFile: output, encoding: .utf8).split(separator: "\n")
        #expect(lines.last == "u\tR1\t4\tACGT\t+5IA\tc,0,-1,1,0\t5555")
    }
}
