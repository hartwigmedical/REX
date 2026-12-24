import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GBCore
@testable import REXApp

/// What takes a while to work out lands only where it is still wanted: the
/// view, or the BAMs open, may have moved on.
@MainActor
@Suite(.serialized)
struct LateResultsTests {
    private let bases = String(repeating: "A", count: 50)

    /// A BAM closed while the indexes were read came back, and an older
    /// reading could land over a newer.
    @Test func indexCoverageIsOfTheBamsStillOpen() async throws {
        try await withFolder { folder in
            let model = BrowserModel(preferences: Preferences())
            for name in ["a", "b"] {
                let bam = try madeUpBam(name, ["r\t0\tchr1\t1000\t60\t50M\t*\t0\t0\t\(bases)\t*"], in: folder)
                await model.open(path: bam, at: "chr1:900-1,300")?.value
                try await settled(model)
            }
            let kept = model.sources[1].id
            model.surveyContigCoverage()
            model.close(sourceId: model.sources[0].id)
            try await waitUntil { !model.coverageWorking }
            #expect(model.contigCoverage.map(\.id) == [kept])
        }
    }

    /// A gene with many exons, still being measured when the view had gone to
    /// another, was shown as that one's exons.
    @Test func theExonCardIsOfTheGeneInView() async throws {
        try await withFolder { folder in
            let deep = (17_000..<29_000).map { "s\($0)\t0\tchr1\t\($0)\t60\t50M\t*\t0\t0\t\(bases)\t*" }
            let short = (0..<10).map { "t\($0)\t0\tchr1\t150000\t60\t50M\t*\t0\t0\t\(bases)\t*" }
            let bam = try madeUpBam("a", deep + short, in: folder)
            let model = BrowserModel(preferences: Preferences())
            model.setEnsemblDirectory(try genes(in: folder))
            await model.open(path: bam, at: "chr1:149,900-150,300")?.value
            try await settled(model)

            _ = NSApplication.shared
            // Never ordered in, so nothing of it is on the screen.
            let holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 1_600), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            holder.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: CoveragePanel(model: model).frame(width: 420, height: 1_600))
            holder.contentView = host
            @MainActor func words(_ view: NSView) -> [String] {
                (view as? NSTextView).map { [$0.string] } ?? view.subviews.flatMap(words)
            }
            /// How many exons the card lists, or none while it measures.
            @MainActor func exons() -> Int? {
                host.layoutSubtreeIfNeeded()
                return words(host).first { $0.contains("Exon 1") }.map { $0.split(separator: "\n").count }
            }
            @MainActor func gene() -> String? { model.genesInView.first?.gene.name }

            try await waitUntil { gene() == "SHORTGENE" && exons() == 1 }
            #expect(exons() == 1)
            model.goToAnything("chr1:20,000-20,400")
            try await waitUntil { gene() == "LONGGENE" && exons() == nil }
            model.goToAnything("chr1:149,900-150,300")
            var listed = Set<Int>()
            let end = Date().addingTimeInterval(3)
            while Date() < end {
                if gene() == "SHORTGENE", let exons = exons() { listed.insert(exons) }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(listed == [1], "its own exon, never the other gene's 400")
        }
    }

    /// Two genes, one of 400 exons and one of a single one.
    private func genes(in folder: URL) throws -> String {
        let directory = folder.appendingPathComponent("genes")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try ("GeneId,GeneName,Chromosome,Strand,GeneStart,GeneEnd,KaryotypeBand,Synonyms\n"
             + "G1,LONGGENE,1,1,17000,29000,p1,\nG2,SHORTGENE,1,1,150000,150049,p2,\n")
            .write(to: directory.appendingPathComponent("ensembl_gene_data.csv"), atomically: true, encoding: .utf8)
        let exons = (1...400).map { rank in
            "G1,1,1,1,LONGTRANS,protein_coding,17000,29000,\(rank),\(17_000 + (rank - 1) * 30),\(17_001 + (rank - 1) * 30),-1,-1,NULL,NULL"
        } + ["G2,2,1,2,SHORTTRANS,protein_coding,150000,150049,1,150000,150049,-1,-1,NULL,NULL"]
        try ("GeneId,CanonicalTranscriptId,Strand,TransId,TransName,BioType,TransStart,TransEnd,ExonRank,ExonStart,ExonEnd,"
             + "ExonPhase,ExonEndPhase,CodingStart,CodingEnd\n" + exons.joined(separator: "\n") + "\n")
            .write(to: directory.appendingPathComponent("ensembl_trans_exon_data.csv"), atomically: true, encoding: .utf8)
        return directory.path
    }
}
