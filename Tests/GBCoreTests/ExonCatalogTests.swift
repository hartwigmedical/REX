import Foundation
import Testing
#if canImport(os)
import os
#endif
@testable import GBCore

// Genes G0 to G199, each one transcript of 2 to 6 exons in a span of its own,
// so an exon read from the wrong gene lands outside the gene it was asked for.
private func catalogue() throws -> (ExonCatalog, [String: (start: Int, end: Int, exons: Int)]) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var rows = ["GeneId,CanonicalTranscriptId,Strand,TransId,TransName,BioType,TransStart,TransEnd,ExonRank,"
                + "ExonStart,ExonEnd,ExonPhase,ExonEndPhase,CodingStart,CodingEnd,RefSeqId"]
    var genes: [String: (start: Int, end: Int, exons: Int)] = [:]
    for gene in 0..<200 {
        let id = "G\(gene)"
        let start = gene * 10_000 + 1
        let exons = 2 + gene % 5
        let end = start + exons * 1_000 - 1
        genes[id] = (start, end, exons)
        for rank in 1...exons {
            let exonStart = start + (rank - 1) * 1_000
            rows.append("\(id),\(gene),1,\(gene),T\(gene),protein_coding,\(start),\(end),\(rank),"
                        + "\(exonStart),\(exonStart + 99),0,0,\(start),\(end),")
        }
    }
    try (rows.joined(separator: "\n") + "\n")
        .write(to: directory.appendingPathComponent("ensembl_trans_exon_data.csv"), atomically: true, encoding: .utf8)
    return (try ExonCatalog(directory: directory.path), genes)
}

@Test func lookupsMadeAtOnceEachReadTheirOwnGene() throws {
    let (exons, genes) = try catalogue()
    let ids = genes.keys.sorted()
    let wrong = OSAllocatedUnfairLock(initialState: 0)
    DispatchQueue.concurrentPerform(iterations: 16) { worker in
        for lookup in 0..<400 {
            let id = ids[(worker * 7 + lookup * 13) % ids.count]
            guard let gene = genes[id] else { continue }
            let found = exons.canonicalTranscript(forGene: id)?.exons ?? []
            if found.count != gene.exons || found.contains(where: { $0.start < gene.start || $0.end > gene.end }) {
                wrong.withLock { $0 += 1 }
            }
        }
    }
    #expect(wrong.withLock { $0 } == 0)
}

// G has a canonical T1, a MANE Select T2 apart from it and a Plus Clinical T3;
// H only a canonical.
private func maneCatalogue(statuses: String?) throws -> ExonCatalog {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let rows = ["GeneId,CanonicalTranscriptId,Strand,TransId,TransName,BioType,TransStart,TransEnd,ExonRank,"
                + "ExonStart,ExonEnd,ExonPhase,ExonEndPhase,CodingStart,CodingEnd,RefSeqId",
                "G,1,1,1,ENST1,protein_coding,100,900,1,100,900,0,0,100,900,",
                "G,1,1,2,ENST2,protein_coding,200,800,1,200,800,0,0,200,800,",
                "G,1,1,3,ENST3,protein_coding,300,700,1,300,700,0,0,300,700,",
                "H,4,1,4,ENST4,protein_coding,1000,1900,1,1000,1900,0,0,1000,1900,"]
    try (rows.joined(separator: "\n") + "\n")
        .write(to: directory.appendingPathComponent("ensembl_trans_exon_data.csv"), atomically: true, encoding: .utf8)
    if let statuses {
        try statuses.write(to: directory.appendingPathComponent("mane.tsv"), atomically: true, encoding: .utf8)
    }
    return try ExonCatalog(directory: directory.path)
}

@Test func aGeneShowsItsManeSelectThenItsPlusClinical() throws {
    let exons = try maneCatalogue(statuses: "transcript\tstatus\nENST2\tMANE Select\nENST3\tMANE Plus Clinical\n")
    let shown = exons.shownTranscripts(forGene: "G")
    #expect(shown.map(\.name) == ["ENST2", "ENST3"])
    #expect(shown.map(\.mane) == [.select, .plusClinical])
    #expect(exons.shownTranscripts(forGene: "H").map(\.name) == ["ENST4"])
}

@Test func withoutManeAGeneShowsItsCanonical() throws {
    let exons = try maneCatalogue(statuses: nil)
    #expect(exons.shownTranscripts(forGene: "G").map(\.name) == ["ENST1"])
    #expect(exons.shownTranscripts(forGene: "G").first?.mane == nil)
}
