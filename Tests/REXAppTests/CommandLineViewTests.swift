import Foundation
import Testing
import GBCore
@testable import REXApp

private func parse(_ words: [String]) throws -> ViewRequest {
    try CommandLineView.parse(words, in: "/data/run", exists: { $0.hasPrefix("/data/") })
}

@Test func aViewOpensItsFilesFromWhereItWasRunAtItsLocus() throws {
    let request = try parse(["reads.bam", "chr17:7,668,000-7,688,000", "/data/other/calls.vcf.gz",
                             "gs://bucket/reads.cram"])
    #expect(request.files == ["/data/run/reads.bam", "/data/other/calls.vcf.gz", "gs://bucket/reads.cram"])
    #expect(request.locus == "chr17:7,668,000-7,688,000")
    #expect(request.line == nil)
}

@Test func sortingByBaseAtAPositionPinsALineThere() throws {
    let request = try parse(["reads.bam", "chr17:7,675,088", "--sort", "base", "--colour-by", "mapq", "--mapq", "20"])
    #expect(request.sortKey == .base)
    #expect(request.line == "chr17:7675088")
    // mapq was a colour until Shade by took it: the strand colours, shaded.
    #expect(request.colourBy == "strand" && request.shadeBy == "mapq")
    #expect(request.minimumMappingQuality == 20)
    // A line given as a position alone goes on the locus's contig.
    #expect(try parse(["reads.bam", "chr2:100-200", "--line", "150"]).line == "chr2:150")
    #expect(throws: CommandLineView.Failure.self) { try parse(["reads.bam", "TP53", "--line", "150"]) }
}

@Test func aRuleAndATagSortAreReadAsTheFilterPanelHasThem() throws {
    let request = try parse(["reads.bam", "--rule", "mapq < 20 | orange", "--sort", "tag:HP", "--group", "clips",
                             "--duplicates", "--pairs", "--shade-mapq", "off"])
    #expect(request.tagRules?.map(\.whenExpression) == ["mapq < 20"])
    #expect(request.tagRules?.map(\.colourExpression) == ["orange"])
    #expect(request.sortKey == .tag && request.sortTag == "HP")
    #expect(request.groupBy == .clips)
    #expect(request.showsDuplicates == true)
    #expect(request.viewAsPairs == true)
    // --shade-mapq is Shade by for older scripts, leaving the colour be, and
    // a --shade-by given too is the one that counts.
    #expect(request.shadeBy == "none" && request.colourBy == nil)
    #expect(try parse(["reads.bam", "--shade-mapq", "on"]).shadeBy == "mapq")
    let both = try parse(["reads.bam", "--shade-mapq", "on", "--colour-by", "insert"])
    #expect(both.colourBy == "insert" && both.shadeBy == "mapq")
    #expect(try parse(["reads.bam", "--shade-by", "mapq-low", "--shade-mapq", "on"]).shadeBy == "mapq-low")
    #expect(try parse(["reads.bam", "--colour-by", "mapq", "--shade-by", "none"]).shadeBy == "none")
    #expect(throws: CommandLineView.Failure.self) { try parse(["reads.bam", "--shade-by", "faint"]) }
}

/// Only what is named: an option not given leaves the tabs as set in REX.
@Test func aViewNamesOnlyTheOptionsGiven() throws {
    let request = try parse(["reads.bam", "chr1:100-200"])
    #expect(request.sortKey == nil && request.sortTag == nil && request.groupBy == nil)
    #expect(request.minimumMappingQuality == nil && request.showsDuplicates == nil && request.tagRules == nil)
    #expect(request.colourBy == nil && request.shadeBy == nil && request.viewAsPairs == nil)
}

@Test func igvShsArgumentsWorkAsTheyAre() throws {
    let request = try parse(["-g", "hg38", "-l", "chr17:7675038-7675138", "-i", "reads.bam.bai", "reads.bam"])
    #expect(request.files == ["/data/run/reads.bam"])
    #expect(request.indexes == ["/data/run/reads.bam": "/data/run/reads.bam.bai"])
    #expect(request.locus == "chr17:7675038-7675138")
    #expect(request.build == 38 && request.reference == nil)
    // Files and indexes named with commas pair up in turn, and a region keeps its own commas.
    let listed = try parse(["gs://bucket/a.bam,gs://bucket/b.cram", "chr1:1,000-2,000",
                            "--index", "gs://bucket/a.bam.bai,gs://bucket/b.cram.crai", "-g", "GRCh37"])
    #expect(listed.files == ["gs://bucket/a.bam", "gs://bucket/b.cram"])
    #expect(listed.indexes == ["gs://bucket/a.bam": "gs://bucket/a.bam.bai", "gs://bucket/b.cram": "gs://bucket/b.cram.crai"])
    #expect(listed.locus == "chr1:1,000-2,000")
    #expect(listed.build == 37)
    #expect(try parse(["a,b.bam"]).files == ["/data/run/a,b.bam"])
    // Named apart, or fewer than the files: the rest are found beside their files.
    #expect(try parse(["a.bam", "b.bam", "-i", "a.bam.bai", "-i", "b.bam.bai"]).indexes["/data/run/b.bam"] == "/data/run/b.bam.bai")
    #expect(try parse(["a.bam", "b.bam", "-i", "a.bam.bai"]).indexes == ["/data/run/a.bam": "/data/run/a.bam.bai"])
    // A FASTA with its .fai is the reference.
    #expect(try parse(["reads.bam", "--genome", "ref/GRCh38.fasta"]).reference == "/data/run/ref/GRCh38.fasta")
    #expect(throws: CommandLineView.Failure.self) {
        try CommandLineView.parse(["reads.bam", "-g", "ref.fa"], in: "/data/run",
                                  exists: { $0.hasPrefix("/data/") && !$0.hasSuffix(".fai") })
    }
}

@Test func whatCannotBeOpenedIsSaidBeforeREXIsAsked() {
    for words in [["chr1:1-100"], ["missing.bam"], ["reads.bam", "--sort", "colour"], ["reads.bam", "--mapq", "high"],
                  ["reads.bam", "--rule", "mapq < | orange"], ["reads.bam", "--rule", "mapq < 2 | mapq"],
                  ["reads.bam", "--zoom"], ["reads.bam", "TP53", "KRAS"], ["reads.bam", "TP53", "-l", "KRAS"],
                  ["reads.bam", "-l", "TP53 KRAS"], ["reads.bam", "-g", "mm10"], ["reads.bam", "-g", "/elsewhere/ref.fa"],
                  ["reads.bam", "-g", "gs://bucket/ref.fa"], ["reads.bam", "-i", "a.bam.bai,b.bam.bai"],
                  ["reads.bam", "-i", "/elsewhere/reads.bam.bai"], ["reads.bam", "-i"]] {
        #expect(throws: CommandLineView.Failure.self) { try parse(words.map { $0 == "missing.bam" ? "/elsewhere/x.bam" : $0 }) }
    }
}
