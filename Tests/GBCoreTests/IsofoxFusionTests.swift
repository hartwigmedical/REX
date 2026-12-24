import Foundation
import Testing
@testable import GBCore

@Test func everyCandidateReadsWithItsGenesCountsAndARead() throws {
    let header = ["FusionId", "KnownFusionType", "ChrUp", "PosUp", "OrientUp", "GeneIdUp", "GeneNameUp", "StrandUp",
                  "JuncTypeUp", "TranscriptUp", "ExonUp", "CoverageUp", "MaxAnchorLengthUp", "TransDataUp",
                  "ChrDown", "PosDown", "OrientDown", "GeneIdDown", "GeneNameDown", "StrandDown", "JuncTypeDown",
                  "TranscriptDown", "ExonDown", "CoverageDown", "MaxAnchorLengthDown", "TransDataDown",
                  "SVType", "RnaKnownFusionType", "TotalFragments", "SplitFrags", "RealignedFrags",
                  "DiscordantFrags", "RelatedSplicedIds", "CohortCount", "ValidGenes", "Filter", "ReadType",
                  "InitReadId"]
    let row = ["7", "KNOWN_PAIR", "chr2", "42264932", "1", "G1", "GENEA", "1", "KNOWN", "T1", "6", "310", "44", "",
               "chr2", "29223398", "-1", "G2", "GENEB", "-1", "CANONICAL", "T2", "20", "120", "61", "",
               "INV", "KNOWN_PAIR", "17", "12", "3", "2", "", "0", "true", "PASS", "", "READ:1:2"]
    let fusions = try IsofoxFusion.parse(header.joined(separator: "\t") + "\n" + row.joined(separator: "\t") + "\n")
    #expect(fusions.count == 1)
    let fusion = try #require(fusions.first)
    #expect(fusion.id == "7")
    #expect(fusion.up == IsofoxFusion.Breakend(gene: "GENEA", chromosome: "chr2", position: 42_264_932, orientation: 1,
                                               junctionType: "KNOWN", coverage: 310, maxAnchor: 44))
    #expect(fusion.down.gene == "GENEB" && fusion.down.orientation == -1 && fusion.down.maxAnchor == 61)
    #expect(fusion.down.junctionType == "CANONICAL")
    #expect((fusion.split, fusion.realigned, fusion.discordant, fusion.total) == (12, 3, 2, 17))
    #expect(fusion.isPassing && fusion.readId == "READ:1:2")
    #expect(fusion.svType == "INV" && fusion.knownType == "KNOWN_PAIR")
}

@Test func thePassingFileReadsItsGenesFromTheFusionName() throws {
    let header = "Name\tKnownType\tChromosomeUp\tChromosomeDown\tPositionUp\tPositionDown\tOrientationUp\t"
        + "OrientationDown\tJunctionTypeUp\tJunctionTypeDown\tTranscriptUp\tTranscriptDown\tExonUp\tExonDown\t"
        + "SvType\tSplitFrags\tRealignedFrags\tDiscordantFrags\tDepthUp\tDepthDown\tMaxAnchorLengthUp\t"
        + "MaxAnchorLengthDown\tCohortFrequency"
    let row = "GENEA_GENEB\tKNOWN_PAIR\tchr21\tchr21\t41508081\t38445621\t1\t-1\tKNOWN\tUNKNOWN\tT1\tT2\t2\t4\t"
        + "DEL\t30\t4\t9\t800\t650\t70\t58\t0"
    let fusion = try #require(try IsofoxFusion.parse(header + "\n" + row).first)
    #expect(fusion.up.gene == "GENEA" && fusion.down.gene == "GENEB")
    #expect(fusion.up.junctionType == "KNOWN" && fusion.down.junctionType == "UNKNOWN")
    #expect(fusion.up.coverage == 800 && fusion.total == 43)
    #expect(fusion.isPassing && fusion.readId == nil)
    #expect(fusion.svType == "DEL")
}

@Test func aJunctionLiesAfterAnUpBreakendAndBeforeADownOne() {
    func breakend(_ orientation: Int) -> IsofoxFusion.Breakend {
        IsofoxFusion.Breakend(gene: "", chromosome: "chr1", position: 100, orientation: orientation,
                              junctionType: "", coverage: 0, maxAnchor: 0)
    }
    // 1-based 100 is 0-based 99: after it is the edge before 0-based 100.
    #expect(breakend(1).edge == 100)
    #expect(breakend(-1).edge == 99)
}

@Test func aFileWithoutBreakendsIsRefused() {
    #expect(throws: IsofoxFusion.Problem.self) { try IsofoxFusion.parse("GeneId\tTPM\nG1\t4\n") }
}

@Test func aFusionIsFoundByGeneChromosomeOrPlace() {
    func end(_ gene: String, _ chromosome: String, _ position: Int) -> IsofoxFusion.Breakend {
        IsofoxFusion.Breakend(gene: gene, chromosome: chromosome, position: position, orientation: 1,
                              junctionType: "", coverage: 0, maxAnchor: 0)
    }
    let fusion = IsofoxFusion(id: "1", up: end("GENEA", "chr2", 42_264_932), down: end("GENEB", "chr7", 29_223_398),
                              split: 0, realigned: 0, discordant: 0, total: 0, filter: "PASS", knownType: "",
                              svType: "", readId: nil)
    #expect(fusion.matches("") && fusion.matches("geneb") && !fusion.matches("GENEC"))
    #expect(fusion.matches("chr2") && fusion.matches("7") && !fusion.matches("chr3") && !fusion.matches("X"))
    #expect(fusion.matches("chr7:29,223,000") && !fusion.matches("chr7:29,225,000"))
    #expect(fusion.matches("2:42,000,000-43,000,000") && !fusion.matches("chr2:43000000-44000000"))
}

@Test func aFusionSearchHalfTypedShowsEverything() {
    let fusion = IsofoxFusion.fabricated(number: 1, up: ("TMPRSS2", "chr21", 41_498_118, -1),
                                         down: ("ERG", "chr21", 38_445_621, 1))
    #expect(fusion.matches(":") && fusion.matches(",") && fusion.matches(" , "))
    #expect(!fusion.matches("chr21:\(Int.max)"))
}

@Test func aFileReadThroughHtslibReadsAsFromDisk() throws {
    // The route a gs:// or signed https:// file takes, tried on one here,
    // longer than one read's worth.
    let rows = (0..<3_000).map { "GENEA_GENEB\tchr21\tchr21\t\(41_508_081 + $0)\t38445621\t1\t-1" }
    let text = "Name\tChromosomeUp\tChromosomeDown\tPositionUp\tPositionDown\tOrientationUp\tOrientationDown\n"
        + rows.joined(separator: "\n") + "\n"
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pass_fusions.tsv").path
    try text.write(toFile: path, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: path) }
    #expect(try TextFile.contents(of: path) == text)
    #expect(try IsofoxFusion.parse(TextFile.contents(of: path)) == IsofoxFusion.load(path))
}

@Test func aFileHtslibCannotOpenSaysSo() {
    #expect(throws: HtsError.self) { try TextFile.contents(of: "/nowhere/sample.isf.fusions.tsv") }
}

@Test func aFusionMadeUpByHandIsTypedByItsEnds() {
    let deletion = IsofoxFusion.fabricated(number: 1, up: ("GENEA", "chr2", 1_000, 1), down: ("GENEB", "chr2", 5_000, -1))
    #expect(deletion.isFabricated && !deletion.isPassing && deletion.svType == "DEL" && deletion.total == 0)
    #expect(deletion.up.edge == 1_000 && deletion.down.edge == 4_999)
    #expect(IsofoxFusion.fabricated(number: 2, up: ("", "chr2", 5_000, 1), down: ("", "chr2", 1_000, 1)).svType == "INV")
    #expect(IsofoxFusion.fabricated(number: 3, up: ("", "chr2", 1_000, -1), down: ("", "chr2", 5_000, 1)).svType == "DUP")
    #expect(IsofoxFusion.fabricated(number: 4, up: ("", "chr2", 1_000, 1), down: ("", "chr9", 5_000, -1)).svType == "BND")
}
